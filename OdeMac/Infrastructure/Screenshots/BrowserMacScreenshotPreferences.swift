import Foundation

/// Stores the optional user-approved screenshots folder and resolves the active
/// macOS screenshot location from system preferences (`com.apple.screencapture`
/// `location` or `~/Desktop`).
@MainActor
final class BrowserMacScreenshotPreferences {
    // MARK: - Types

    private struct VolatileRecord {
        var bookmark: Data?
        var displayName: String?
    }

    // MARK: - Static Variables

    static let shared = BrowserMacScreenshotPreferences()
    private static let systemScreencaptureSuite = "com.apple.screencapture"
    private static let systemLocationKey = "location"
    private static let directoryBookmarkKey = "browser.screenshots.directoryBookmark"
    private static let directoryNameKey = "browser.screenshots.directoryName"

    // MARK: - Variables

    private let defaults: UserDefaults?
    private let systemDefaults: UserDefaults?
    private let fileManager: FileManager
    private var volatileRecord = VolatileRecord()

    var hasCustomFolder: Bool {
        customFolderDisplayName != nil
    }

    var customFolderDisplayName: String? {
        guard let defaults else { return volatileRecord.displayName }
        return defaults.string(forKey: Self.directoryNameKey)
    }

    // MARK: - Initializers

    init(
        defaults: UserDefaults? = nil,
        systemDefaults: UserDefaults? = UserDefaults(suiteName: systemScreencaptureSuite),
        fileManager: FileManager = .default
    ) {
        if let defaults {
            self.defaults = defaults
        } else if BrowserLaunchEnvironment.current.requiresIsolation {
            self.defaults = nil
        } else {
            self.defaults = .standard
        }
        self.systemDefaults = systemDefaults
        self.fileManager = fileManager
    }

    // MARK: - Actions - Folders

    /// Reads macOS's configured screenshot folder from `com.apple.screencapture`,
    /// falling back to `~/Desktop`.
    static func systemConfiguredLocation(
        defaults: UserDefaults? = UserDefaults(suiteName: systemScreencaptureSuite),
        fileManager: FileManager = .default
    ) -> URL? {
        if let raw = defaults?.string(forKey: systemLocationKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !raw.isEmpty
        {
            let expanded = (raw as NSString).expandingTildeInPath
            return URL(fileURLWithPath: expanded, isDirectory: true)
        }
        return fileManager.urls(for: .desktopDirectory, in: .userDomainMask).first
    }

    func resolvedFolderURL() -> URL? {
        if let customFolder = customFolderURL() {
            return customFolder
        }
        return Self.systemConfiguredLocation(defaults: systemDefaults, fileManager: fileManager)
    }

    func folderDisplayName(for url: URL? = nil) -> String {
        if let customFolderDisplayName { return customFolderDisplayName }
        if let target = url ?? resolvedFolderURL() {
            return fileManager.displayName(atPath: target.path)
        }
        return String(localized: "Desktop")
    }

    func rememberFolder(_ url: URL) throws {
        let bookmark = try url.bookmarkData(
            options: .withSecurityScope,
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        let displayName = fileManager.displayName(atPath: url.path)
        guard let defaults else {
            volatileRecord.bookmark = bookmark
            volatileRecord.displayName = displayName
            return
        }
        defaults.set(bookmark, forKey: Self.directoryBookmarkKey)
        defaults.set(displayName, forKey: Self.directoryNameKey)
    }

    func clearCustomFolder() {
        guard let defaults else {
            volatileRecord = VolatileRecord()
            return
        }
        defaults.removeObject(forKey: Self.directoryBookmarkKey)
        defaults.removeObject(forKey: Self.directoryNameKey)
    }

    private func customFolderURL() -> URL? {
        let bookmark: Data?
        if let defaults {
            bookmark = defaults.data(forKey: Self.directoryBookmarkKey)
        } else {
            bookmark = volatileRecord.bookmark
        }
        guard let bookmark else { return nil }
        do {
            var isStale = false
            let url = try URL(
                resolvingBookmarkData: bookmark,
                options: [.withSecurityScope, .withoutUI],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            )
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
                return nil
            }
            if isStale {
                try? rememberFolder(url)
            }
            return url
        } catch {
            return nil
        }
    }
}
