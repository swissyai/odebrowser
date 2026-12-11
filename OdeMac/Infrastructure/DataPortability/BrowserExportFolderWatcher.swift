import AppKit
import Foundation

/// Watches the automatic export folder only while Ode is active: uses both a
/// file presenter (to catch iCloud Drive deliveries and kick off placeholder
/// downloads) and a directory `DispatchSource` (for local writes), tearing down
/// both when Ode moves to the background so there are zero idle wake-ups.
@MainActor
final class BrowserExportFolderWatcher: BrowserExportFolderWatching {
    // MARK: - Types

    private final class Presenter: NSObject, NSFilePresenter, @unchecked Sendable {
        let presentedItemURL: URL?
        let presentedItemOperationQueue: OperationQueue
        private let onChange: @MainActor @Sendable () -> Void

        init(folderURL: URL, onChange: @escaping @MainActor @Sendable () -> Void) {
            presentedItemURL = folderURL
            let queue = OperationQueue()
            queue.name = "com.odebrowser.export-folder-presenter"
            queue.maxConcurrentOperationCount = 1
            presentedItemOperationQueue = queue
            self.onChange = onChange
            super.init()
        }

        func presentedSubitemDidAppear(at url: URL) {
            triggerICloudDownloadIfNeeded(at: url)
            notify()
        }

        func presentedSubitemDidChange(at url: URL) {
            triggerICloudDownloadIfNeeded(at: url)
            notify()
        }

        private func triggerICloudDownloadIfNeeded(at url: URL) {
            let name = url.lastPathComponent
            guard name.hasSuffix(".icloud") || url.pathExtension == "icloud" else { return }
            try? FileManager.default.startDownloadingUbiquitousItem(at: url)
        }

        private func notify() {
            let callback = onChange
            Task { @MainActor in callback() }
        }
    }

    // MARK: - Variables

    private let folder: URL
    private let onChange: @MainActor () -> Void
    private let isAppActive: @MainActor () -> Bool
    private var isStarted = false
    private var presenter: Presenter?
    private var source: DispatchSourceFileSystemObject?
    private var activeObserver: (any NSObjectProtocol)?
    private var resignObserver: (any NSObjectProtocol)?

    // MARK: - Initializers

    init(
        folder: URL,
        isAppActive: @escaping @MainActor () -> Bool = { NSApp?.isActive ?? false },
        onChange: @escaping @MainActor () -> Void
    ) {
        self.folder = folder
        self.isAppActive = isAppActive
        self.onChange = onChange
    }

    isolated deinit {
        stop()
    }

    // MARK: - Actions - Lifecycle

    func start() {
        guard !isStarted else { return }
        isStarted = true
        installApplicationObservers()
        if isAppActive() {
            attachMonitors()
            onChange()
        }
    }

    func stop() {
        guard isStarted else { return }
        isStarted = false
        removeApplicationObservers()
        detachMonitors()
    }

    // MARK: - Actions - Monitoring

    private func installApplicationObservers() {
        let center = NotificationCenter.default
        activeObserver = center.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isStarted else { return }
                self.attachMonitors()
                self.onChange()
            }
        }
        resignObserver = center.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.detachMonitors()
            }
        }
    }

    private func removeApplicationObservers() {
        let center = NotificationCenter.default
        if let activeObserver { center.removeObserver(activeObserver) }
        if let resignObserver { center.removeObserver(resignObserver) }
        activeObserver = nil
        resignObserver = nil
    }

    private func attachMonitors() {
        guard isStarted else { return }
        attachFilePresenterIfNeeded()
        attachDirectorySourceIfNeeded()
    }

    private func detachMonitors() {
        if let presenter {
            NSFileCoordinator.removeFilePresenter(presenter)
            self.presenter = nil
        }
        source?.cancel()
        source = nil
    }

    private func attachFilePresenterIfNeeded() {
        guard presenter == nil else { return }
        let coordinatorPresenter = Presenter(folderURL: folder) { [weak self] in
            guard let self, self.isStarted, self.isAppActive() else { return }
            self.onChange()
        }
        NSFileCoordinator.addFilePresenter(coordinatorPresenter)
        presenter = coordinatorPresenter
    }

    private func attachDirectorySourceIfNeeded() {
        guard source == nil, FileManager.default.fileExists(atPath: folder.path) else { return }
        let descriptor = open(folder.path, O_EVTONLY)
        guard descriptor >= 0 else { return }
        let watch = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor,
            eventMask: [.write, .extend, .rename],
            queue: .main
        )
        watch.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.isStarted, self.isAppActive() else { return }
                self.onChange()
            }
        }
        watch.setCancelHandler {
            close(descriptor)
        }
        watch.resume()
        source = watch
    }
}
