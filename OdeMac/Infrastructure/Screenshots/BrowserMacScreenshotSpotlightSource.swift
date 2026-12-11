import Foundation

@MainActor
protocol BrowserMacScreenshotLiveSource: AnyObject {
    var isRunning: Bool { get }
    func start(searchScopes: [Any], onUpdate: @escaping @MainActor ([BrowserRecentScreenshot]) -> Void)
    func stop()
}

/// Discovers macOS `kMDItemIsScreenCapture == 1` screenshots through Spotlight
/// only while started, stopping cleanly when the surface closes or hides.
@MainActor
final class BrowserMacScreenshotSpotlightSource: BrowserMacScreenshotLiveSource {
    // MARK: - Variables

    private(set) var isRunning = false
    private var query: NSMetadataQuery?
    private var observers: [NSObjectProtocol] = []
    private var onUpdate: (@MainActor ([BrowserRecentScreenshot]) -> Void)?

    // MARK: - Actions - Lifecycle

    func start(searchScopes: [Any], onUpdate: @escaping @MainActor ([BrowserRecentScreenshot]) -> Void) {
        stop()
        isRunning = true
        self.onUpdate = onUpdate

        let query = NSMetadataQuery()
        query.predicate = NSPredicate(format: "%K == 1", BrowserMacScreenshotDiscovery.screenCaptureMetadataKey)
        query.searchScopes = searchScopes
        query.sortDescriptors = [
            NSSortDescriptor(key: BrowserMacScreenshotDiscovery.metadataContentCreationDateKey, ascending: false)
        ]
        query.notificationBatchingInterval = 0.25

        let center = NotificationCenter.default
        observers = [
            Notification.Name.NSMetadataQueryDidFinishGathering,
            Notification.Name.NSMetadataQueryDidUpdate,
        ].map { name in
            center.addObserver(forName: name, object: query, queue: nil) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.collectResults()
                }
            }
        }
        self.query = query
        if !query.start() {
            stop()
        }
    }

    func stop() {
        isRunning = false
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
        observers.removeAll()
        query?.stop()
        query = nil
        onUpdate = nil
    }

    // MARK: - Actions - Collection

    private func collectResults() {
        guard isRunning, let query else { return }
        query.disableUpdates()
        defer { if isRunning { query.enableUpdates() } }

        let total = query.resultCount
        var candidates: [BrowserMacScreenshotCandidate] = []
        candidates.reserveCapacity(min(total, BrowserMacScreenshotDiscovery.maxResults))

        for index in 0..<total {
            guard candidates.count < BrowserMacScreenshotDiscovery.maxResults else { break }
            guard let item = query.result(at: index) as? NSMetadataItem,
                let path = item.value(forAttribute: NSMetadataItemPathKey) as? String
            else { continue }
            let url = URL(fileURLWithPath: path)
            guard !url.pathComponents.contains(".Trash"),
                !url.lastPathComponent.hasPrefix(".")
            else { continue }

            let capturedAt =
                (item.value(forAttribute: BrowserMacScreenshotDiscovery.metadataContentCreationDateKey) as? Date)
                ?? (item.value(forAttribute: NSMetadataItemFSCreationDateKey) as? Date)
                ?? (item.value(forAttribute: NSMetadataItemFSContentChangeDateKey) as? Date)
                ?? .distantPast
            let fileSize = (item.value(forAttribute: NSMetadataItemFSSizeKey) as? NSNumber)?.int64Value
            candidates.append(
                BrowserMacScreenshotCandidate(
                    url: url,
                    capturedAt: capturedAt,
                    fileSize: fileSize,
                    isScreenCapture: true
                )
            )
        }

        let normalized = BrowserMacScreenshotDiscovery.normalize(candidates)
        onUpdate?(normalized)
    }
}
