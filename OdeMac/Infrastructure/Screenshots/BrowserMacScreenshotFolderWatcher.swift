import Dispatch
import Foundation

@MainActor
protocol BrowserMacScreenshotFolderWatching: AnyObject {
    var isWatching: Bool { get }
    func startWatching(_ folderURL: URL, onChange: @escaping @MainActor () -> Void)
    func stopWatching()
}

/// Watches the active screenshots folder with a kernel file descriptor while the
/// Screenshots surface is visible, tearing down completely when inactive.
@MainActor
final class BrowserMacScreenshotFolderWatcher: BrowserMacScreenshotFolderWatching {
    // MARK: - Static Variables

    private static let debounceInterval = Duration.milliseconds(250)

    // MARK: - Variables

    private(set) var isWatching = false
    private var source: DispatchSourceFileSystemObject?
    private var debounceTask: Task<Void, Never>?
    private var onChange: (@MainActor () -> Void)?

    // MARK: - Actions - Lifecycle

    func startWatching(_ folderURL: URL, onChange: @escaping @MainActor () -> Void) {
        stopWatching()
        guard folderURL.isFileURL else { return }
        let fileDescriptor = open(folderURL.path, O_EVTONLY)
        guard fileDescriptor >= 0 else { return }

        let dispatchSource = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fileDescriptor,
            eventMask: [.write, .rename, .delete],
            queue: .main
        )
        self.onChange = onChange
        dispatchSource.setEventHandler { [weak self] in
            Task { @MainActor [weak self] in
                self?.scheduleChange()
            }
        }
        dispatchSource.setCancelHandler {
            close(fileDescriptor)
        }
        self.source = dispatchSource
        isWatching = true
        dispatchSource.resume()
    }

    func stopWatching() {
        isWatching = false
        debounceTask?.cancel()
        debounceTask = nil
        source?.cancel()
        source = nil
        onChange = nil
    }

    private func scheduleChange() {
        debounceTask?.cancel()
        debounceTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: Self.debounceInterval)
            } catch {
                return
            }
            guard let self, self.isWatching else { return }
            self.onChange?()
        }
    }
}
