import Foundation

/// The mobile shell has no Finder action or shared folder watcher to offer for
/// an automatic export.
@MainActor
enum BrowserPlatformAutomaticExport {
    // MARK: - Static Variables

    static let supportsFolderSync = false
    static let reveal: ((URL) -> Void)? = nil

    // MARK: - Actions - Folder Sync

    static func makeFolderWatcher(
        folder: URL,
        onChange: @escaping @MainActor () -> Void
    ) -> (any BrowserExportFolderWatching)? {
        nil
    }
}
