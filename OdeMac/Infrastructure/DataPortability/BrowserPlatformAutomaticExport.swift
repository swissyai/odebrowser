import Foundation

/// The Mac shell reveals a finished export with the same Finder action as a
/// finished download, and watches the export folder for changes from other Macs
/// while Ode is active.
@MainActor
enum BrowserPlatformAutomaticExport {
    // MARK: - Static Variables

    static let supportsFolderSync = true
    static let reveal: ((URL) -> Void)? = { BrowserWorkspaceFileOpener().revealFile($0) }

    // MARK: - Actions - Folder Sync

    static func makeFolderWatcher(
        folder: URL,
        onChange: @escaping @MainActor () -> Void
    ) -> (any BrowserExportFolderWatching)? {
        BrowserExportFolderWatcher(folder: folder, onChange: onChange)
    }
}
