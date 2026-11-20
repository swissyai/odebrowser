import AppKit
import ImageIO
@preconcurrency import MediaPlayer

@MainActor
protocol BrowserSystemNowPlayingDriving: AnyObject {
    func setCommandHandler(
        _ handler: ((MediaSessionAction) -> Bool)?
    )
    func publish(_ session: BrowserMediaSessionSnapshot?)
}

/// Projects the shared page-session lifecycle into macOS Now Playing without
/// creating a second media-session store. Its single task is explicitly owned,
/// deduplicated, cancellable, and backed by the store's newest-only event stream.
@MainActor
final class BrowserSystemNowPlayingCoordinator {
    private let store: BrowserMediaSessionStore
    private let driver: any BrowserSystemNowPlayingDriving
    private var selectedSession: BrowserMediaSessionSnapshot?
    private var task: Task<Void, Never>?
    #if DEBUG
        private(set) var arbitrationCoreCallCountForTesting = 0
    #endif

    init(
        store: BrowserMediaSessionStore,
        driver: any BrowserSystemNowPlayingDriving =
            BrowserMediaPlayerNowPlayingDriver()
    ) {
        self.store = store
        self.driver = driver
    }

    func start() {
        guard task == nil else { return }
        driver.setCommandHandler { [weak self] action in
            self?.perform(action) == true
        }
        task = Task { @MainActor [weak self] in
            guard let self else { return }
            for await sessions in store.sessionEvents() {
                guard !Task.isCancelled else { break }
                publishSelection(from: sessions)
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        selectedSession = nil
        driver.setCommandHandler(nil)
        driver.publish(nil)
    }

    /// macOS represents one browser session at a time; which one is the core's
    /// `media.arbitrate` rule. Multiple page sessions stay authoritative in the
    /// shared store and sidebar. Without an answer the current owner keeps Now
    /// Playing while it is still playing or paused, and nothing takes over.
    private func publishSelection(
        from sessions: [BrowserMediaSessionSnapshot]
    ) {
        let next: BrowserMediaSessionSnapshot?
        let cached = store.cachedNowPlayingSession(in: sessions)
        if cached.matched {
            next = cached.session
        } else {
            #if DEBUG
                arbitrationCoreCallCountForTesting += 1
            #endif
            if let arbitration = MediaSessionOrder.arbitration(of: sessions) {
                next = arbitration.nowPlaying
            } else {
                next = selectedSession.flatMap { selected in
                    sessions.first { $0.id == selected.id && $0.playbackState != .none }
                }
            }
        }
        guard next != selectedSession else { return }
        selectedSession = next
        driver.publish(next)
    }

    private func perform(_ action: MediaSessionAction) -> Bool {
        guard let selectedSession,
            selectedSession.availableActions.contains(action)
        else { return false }
        let widgetID = BrowserSidebarWidgetID(
            kindID: .nowPlaying,
            instanceID: selectedSession.id.id
        )
        store.perform(.mediaSession(action), on: widgetID)
        return true
    }
}

/// Public MediaPlayer-framework adapter for macOS Control Center, media keys,
/// and accessories. Page artwork has already crossed the bounded page bridge;
/// it is downsampled once more at the framework boundary before publication.
@MainActor
final class BrowserMediaPlayerNowPlayingDriver: NSObject,
    BrowserSystemNowPlayingDriving
{
    /// The largest artwork the system's Now Playing surface is handed.
    private nonisolated static let maximumArtworkPixelSize = 1_024

    private let infoCenter: MPNowPlayingInfoCenter
    private let commandCenter: MPRemoteCommandCenter
    private let artworkBuilder: (Data) -> MPMediaItemArtwork?
    private var commandHandler: ((MediaSessionAction) -> Bool)?
    private var commandTargets: [(command: MPRemoteCommand, target: Any)] = []
    /// Whether the published session plays, which the play-pause key flips.
    private var isPlaying = false
    private var cachedArtworkData: Data?
    private var cachedArtwork: MPMediaItemArtwork?
    #if DEBUG
        private(set) var artworkDecodeCountForTesting = 0
    #endif

    init(
        infoCenter: MPNowPlayingInfoCenter = .default(),
        commandCenter: MPRemoteCommandCenter = .shared(),
        artworkBuilder: @escaping (Data) -> MPMediaItemArtwork? = {
            BrowserMediaPlayerNowPlayingDriver.artwork(from: $0)
        }
    ) {
        self.infoCenter = infoCenter
        self.commandCenter = commandCenter
        self.artworkBuilder = artworkBuilder
        super.init()
        install(commandCenter.playCommand, action: .play)
        install(commandCenter.pauseCommand, action: .pause)
        install(commandCenter.previousTrackCommand, action: .previousTrack)
        install(commandCenter.nextTrackCommand, action: .nextTrack)
        installTogglePlayPause()
        setEnabledActions([])
    }

    isolated deinit {
        for entry in commandTargets {
            entry.command.removeTarget(entry.target)
        }
    }

    func setCommandHandler(
        _ handler: ((MediaSessionAction) -> Bool)?
    ) {
        commandHandler = handler
    }

    func publish(_ session: BrowserMediaSessionSnapshot?) {
        isPlaying = session?.playbackState == .playing
        guard let session else {
            cachedArtworkData = nil
            cachedArtwork = nil
            infoCenter.nowPlayingInfo = nil
            infoCenter.playbackState = .stopped
            setEnabledActions([])
            return
        }

        var info: [String: Any] = [
            MPMediaItemPropertyTitle: session.displayTitle,
            MPNowPlayingInfoPropertyExternalContentIdentifier: session.id.id,
            MPNowPlayingInfoPropertyExcludeFromSuggestions: true,
            MPNowPlayingInfoPropertyPlaybackRate:
                session.playbackState == .playing ? (session.position?.rate ?? 1.0) : 0.0,
        ]
        if let position = session.position {
            info[MPMediaItemPropertyPlaybackDuration] = position.duration
            info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = position.elapsed(at: Date())
        }
        if let artist = session.artist { info[MPMediaItemPropertyArtist] = artist }
        if let album = session.album { info[MPMediaItemPropertyAlbumTitle] = album }
        if let artworkData = session.artworkData {
            if let cachedArtwork, cachedArtworkData == artworkData {
                info[MPMediaItemPropertyArtwork] = cachedArtwork
            } else {
                #if DEBUG
                    artworkDecodeCountForTesting += 1
                #endif
                if let artwork = artworkBuilder(artworkData) {
                    cachedArtworkData = artworkData
                    cachedArtwork = artwork
                    info[MPMediaItemPropertyArtwork] = artwork
                }
            }
        } else {
            cachedArtworkData = nil
            cachedArtwork = nil
        }
        infoCenter.nowPlayingInfo = info
        infoCenter.playbackState =
            session.playbackState == .playing ? .playing : .paused
        setEnabledActions(session.availableActions)
    }

    private func install(
        _ command: MPRemoteCommand,
        action: MediaSessionAction
    ) {
        let target = command.addTarget { [weak self] _ in
            guard self?.commandHandler?(action) == true else {
                return .commandFailed
            }
            return .success
        }
        commandTargets.append((command, target))
    }

    /// The keyboard's play-pause key and a headset's button send one toggle,
    /// which pauses what plays and plays what is paused.
    private func installTogglePlayPause() {
        let command = commandCenter.togglePlayPauseCommand
        let target = command.addTarget { [weak self] _ in
            guard let self, self.commandHandler?(self.isPlaying ? .pause : .play) == true else {
                return .commandFailed
            }
            return .success
        }
        commandTargets.append((command, target))
    }

    private func setEnabledActions(
        _ actions: Set<MediaSessionAction>
    ) {
        commandCenter.playCommand.isEnabled = actions.contains(.play)
        commandCenter.pauseCommand.isEnabled = actions.contains(.pause)
        commandCenter.previousTrackCommand.isEnabled = actions.contains(.previousTrack)
        commandCenter.nextTrackCommand.isEnabled = actions.contains(.nextTrack)
        commandCenter.togglePlayPauseCommand.isEnabled = actions.contains(.play) || actions.contains(.pause)
    }

    nonisolated static func artwork(from data: Data) -> MPMediaItemArtwork? {
        guard
            let source = CGImageSourceCreateWithData(
                data as CFData,
                [kCGImageSourceShouldCache: false] as CFDictionary
            ),
            let image = CGImageSourceCreateThumbnailAtIndex(
                source,
                0,
                [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize:
                        maximumArtworkPixelSize,
                    kCGImageSourceShouldCacheImmediately: true,
                ] as CFDictionary
            )
        else { return nil }
        let size = NSSize(width: image.width, height: image.height)
        return MPMediaItemArtwork(boundsSize: size) { requestedSize in
            // MediaPlayer supplies bounding dimensions for its current surface.
            // Return the largest natural-aspect image inside those bounds so
            // video stays wide, book art stays tall, and album art stays square.
            let bounds = CGSize(
                width: max(requestedSize.width, 1),
                height: max(requestedSize.height, 1)
            )
            let scale = min(
                bounds.width / CGFloat(image.width),
                bounds.height / CGFloat(image.height)
            )
            let renderedSize = NSSize(
                width: max((CGFloat(image.width) * scale).rounded(), 1),
                height: max((CGFloat(image.height) * scale).rounded(), 1)
            )
            return NSImage(cgImage: image, size: renderedSize)
        }
    }
}
