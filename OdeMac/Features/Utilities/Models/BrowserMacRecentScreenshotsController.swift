import AppKit
import Foundation
import Observation

/// Coordinates active-only discovery, folder access recovery, and file actions
/// for the Library's Recent Screenshots surface on macOS.
@Observable
@MainActor
final class BrowserMacRecentScreenshotsController {
    // MARK: - Types

    typealias FolderScanner = @Sendable (URL) -> BrowserMacScreenshotFolderScanResult

    // MARK: - Variables

    private(set) var screenshots: [BrowserRecentScreenshot] = []
    private(set) var folderAccessDeniedURL: URL?
    private(set) var isDiscovering = false

    @ObservationIgnored private let preferences: BrowserMacScreenshotPreferences
    @ObservationIgnored private let spotlightSource: any BrowserMacScreenshotLiveSource
    @ObservationIgnored private let folderWatcher: any BrowserMacScreenshotFolderWatching
    @ObservationIgnored private let scanFolder: FolderScanner
    @ObservationIgnored private let fileExists: @MainActor (URL) -> Bool
    @ObservationIgnored private let openFile: @MainActor (URL) -> Void
    @ObservationIgnored private let revealFile: @MainActor (URL) -> Void
    @ObservationIgnored private let previewFile: @MainActor (URL) -> Void
    @ObservationIgnored private let copyFile: @MainActor (URL) -> Bool
    @ObservationIgnored private let postNotice: @MainActor (BrowserNotice) -> Void

    @ObservationIgnored private var spotlightResults: [BrowserRecentScreenshot] = []
    @ObservationIgnored private var folderResults: [BrowserRecentScreenshot] = []
    @ObservationIgnored private var folderScanTask: Task<Void, Never>?
    @ObservationIgnored private var watchedFolderURL: URL?
    @ObservationIgnored private var activeSecurityScopedFolder: URL?

    var hasCustomFolder: Bool {
        preferences.hasCustomFolder
    }

    var targetFolderName: String {
        preferences.folderDisplayName(for: folderAccessDeniedURL)
    }

    // MARK: - Initializers

    init(
        preferences: BrowserMacScreenshotPreferences = .shared,
        spotlightSource: any BrowserMacScreenshotLiveSource = BrowserMacScreenshotSpotlightSource(),
        folderWatcher: any BrowserMacScreenshotFolderWatching = BrowserMacScreenshotFolderWatcher(),
        scanFolder: @escaping FolderScanner = { BrowserMacScreenshotDiscovery.scanFolder($0) },
        fileExists: @escaping @MainActor (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) },
        openFile: @escaping @MainActor (URL) -> Void = { NSWorkspace.shared.open($0) },
        revealFile: @escaping @MainActor (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) },
        previewFile: @escaping @MainActor (URL) -> Void = { BrowserMacDownloadQuickLook.shared.toggle($0) },
        copyFile: @escaping @MainActor (URL) -> Bool = { BrowserDownloadFileTransfer.copy($0) },
        postNotice: @escaping @MainActor (BrowserNotice) -> Void = { BrowserNoticeCenter.shared.post($0) }
    ) {
        self.preferences = preferences
        self.spotlightSource = spotlightSource
        self.folderWatcher = folderWatcher
        self.scanFolder = scanFolder
        self.fileExists = fileExists
        self.openFile = openFile
        self.revealFile = revealFile
        self.previewFile = previewFile
        self.copyFile = copyFile
        self.postNotice = postNotice
    }

    // MARK: - Actions - Lifecycle

    func setActive(_ active: Bool) {
        if active {
            guard !isDiscovering else { return }
            startDiscovery()
        } else {
            stop()
        }
    }

    func stop() {
        isDiscovering = false
        folderScanTask?.cancel()
        folderScanTask = nil
        spotlightSource.stop()
        folderWatcher.stopWatching()
        watchedFolderURL = nil
        releaseSecurityScope()
    }

    func clearForLockedSpace() {
        stop()
        spotlightResults = []
        folderResults = []
        screenshots = []
        folderAccessDeniedURL = nil
    }

    private func startDiscovery() {
        isDiscovering = true
        let folderURL = preferences.resolvedFolderURL()
        acquireSecurityScope(for: folderURL)

        let scopes = searchScopes(including: folderURL)
        spotlightSource.start(searchScopes: scopes) { [weak self] results in
            guard let self, self.isDiscovering else { return }
            self.spotlightResults = results
            self.reconcileScreenshots()
        }

        if let folderURL {
            refreshFolder(at: folderURL)
        } else {
            folderResults = []
            folderAccessDeniedURL = nil
            reconcileScreenshots()
        }
    }

    private func refreshFolder(at folderURL: URL) {
        folderScanTask?.cancel()
        let scanner = scanFolder
        folderScanTask = Task { @MainActor [weak self] in
            let scanTask = Task.detached(priority: .userInitiated) {
                scanner(folderURL)
            }
            let result = await withTaskCancellationHandler {
                await scanTask.value
            } onCancel: {
                scanTask.cancel()
            }
            guard let self, !Task.isCancelled, self.isDiscovering else { return }
            self.applyFolderScanResult(result, for: folderURL)
        }
    }

    private func applyFolderScanResult(_ result: BrowserMacScreenshotFolderScanResult, for folderURL: URL) {
        switch result {
        case .loaded(let items):
            folderAccessDeniedURL = nil
            folderResults = items
            if watchedFolderURL != folderURL || !folderWatcher.isWatching {
                watchedFolderURL = folderURL
                folderWatcher.startWatching(folderURL) { [weak self] in
                    guard let self, self.isDiscovering else { return }
                    self.refreshFolder(at: folderURL)
                }
            }
        case .accessDenied(let deniedURL):
            folderWatcher.stopWatching()
            watchedFolderURL = nil
            folderResults = []
            folderAccessDeniedURL = deniedURL
        case .unavailable:
            folderWatcher.stopWatching()
            watchedFolderURL = nil
            folderResults = []
        }
        reconcileScreenshots()
    }

    private func reconcileScreenshots() {
        let merged = BrowserMacScreenshotDiscovery.merge(spotlight: spotlightResults, folder: folderResults)
        if merged != screenshots {
            screenshots = merged
        }
    }

    private func searchScopes(including folderURL: URL?) -> [Any] {
        var scopes: [Any] = [NSMetadataQueryUserHomeScope]
        guard let folderURL else { return scopes }
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL
        let candidate = folderURL.standardizedFileURL
        if candidate != home, !candidate.path.hasPrefix(home.path + "/") {
            scopes.append(folderURL)
        }
        return scopes
    }

    private func acquireSecurityScope(for url: URL?) {
        releaseSecurityScope()
        guard let url, url.startAccessingSecurityScopedResource() else { return }
        activeSecurityScopedFolder = url
    }

    private func releaseSecurityScope() {
        activeSecurityScopedFolder?.stopAccessingSecurityScopedResource()
        activeSecurityScopedFolder = nil
    }

    // MARK: - Actions - Folders

    func chooseFolder() async {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Choose Screenshots Folder")
        panel.prompt = String(localized: "Allow Access")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.directoryURL = folderAccessDeniedURL ?? preferences.resolvedFolderURL()

        let response = await withCheckedContinuation { continuation in
            panel.begin { continuation.resume(returning: $0) }
        }
        guard response == .OK, let url = panel.url else { return }

        do {
            try preferences.rememberFolder(url)
            folderAccessDeniedURL = nil
            if isDiscovering {
                stop()
                startDiscovery()
            }
        } catch {
            postNotice(.failure(String(localized: "Could not save folder access.")))
        }
    }

    func resetFolder() {
        preferences.clearCustomFolder()
        folderAccessDeniedURL = nil
        if isDiscovering {
            stop()
            startDiscovery()
        }
    }

    // MARK: - Actions - Files

    func perform(_ action: BrowserScreenshotAction, on screenshot: BrowserRecentScreenshot) {
        let url = screenshot.url
        guard fileExists(url) else {
            removeMissingScreenshot(at: url)
            postNotice(.failure(String(localized: "This screenshot was moved or deleted.")))
            return
        }

        switch action.kind {
        case .quickLook:
            previewFile(url)
        case .copyFile:
            if copyFile(url) {
                postNotice(.copied)
            } else {
                postNotice(.failure(String(localized: "Could not copy screenshot.")))
            }
        case .revealInFinder:
            revealFile(url)
        case .open:
            openFile(url)
        }
    }

    private func removeMissingScreenshot(at url: URL) {
        let target = url.standardizedFileURL
        spotlightResults.removeAll { $0.id == target }
        folderResults.removeAll { $0.id == target }
        reconcileScreenshots()
    }
}
