import Foundation
import Observation

/// Watches the automatic export folder while Ode is active.
@MainActor
protocol BrowserExportFolderWatching: AnyObject {
    func start()
    func stop()
}

/// The open-format copy of the workspace Ode keeps in a folder the person
/// chose, so their Spaces, tabs, bookmarks and history never depend on Ode
/// to be read: the core writes each export into a dated folder there and
/// keeps the newest seven (`WriteExportFolder`), and this decides when.
///
/// A check runs every quarter hour. It writes once a day whatever changed,
/// and sooner when something a person would miss changed, such as a Space,
/// a pinned or saved tab or a folder, but never twice within an hour. The
/// person can also export at once. Nothing is written while any Space is
/// locked, since its tabs and history would be in the files.
///
/// When `syncsFromFolder` is turned on, Ode also watches the chosen folder
/// while active and merges newer exports written from another Mac after taking
/// an automatic dated local backup.
@Observable
@MainActor
final class BrowserAutomaticExport {
    // MARK: - Types

    typealias FolderWatcherFactory =
        @MainActor (URL, @escaping @MainActor () -> Void) -> (any BrowserExportFolderWatching)?

    /// What a check writes.
    enum Due: Equatable {
        /// Nothing yet.
        case none
        /// An export, when something a person would miss changed.
        case ifChanged
        /// An export, whatever changed.
        case always
    }

    private enum Key {
        static let isEnabled = "automaticExport.isEnabled"
        static let folder = "automaticExport.folder"
        static let lastExportedAt = "automaticExport.lastExportedAt"
        static let lastExportPath = "automaticExport.lastExportPath"
        static let fingerprint = "automaticExport.fingerprint"
        static let syncsFromFolder = "automaticExport.syncsFromFolder"
        static let lastSyncedAt = "automaticExport.lastSyncedAt"
        static let lastSyncedExportName = "automaticExport.lastSyncedExportName"
        static let lastSyncedDigest = "automaticExport.lastSyncedDigest"
        static let lastSyncSummary = "automaticExport.lastSyncSummary"
    }

    // MARK: - Static Variables

    /// How often a check runs.
    nonisolated static let checkInterval: Duration = .seconds(15 * 60)
    /// Default debounce between filesystem events and merging.
    nonisolated static let defaultSyncDebounce: Duration = .milliseconds(750)
    /// The shortest time between two exports a change asks for.
    nonisolated static let changeInterval: TimeInterval = 60 * 60
    /// The longest time between two exports.
    nonisolated static let dailyInterval: TimeInterval = 24 * 60 * 60

    /// Where exports go until the person chooses a folder: `Ode Export` in
    /// their Documents folder, or a development build's own folder beside it,
    /// so its exports never take the place of the released app's.
    static var documentsFolder: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(ProductIdentity.exportDirectoryName, isDirectory: true)
    }

    /// Where Ode saves automatic pre-merge backups when folder sync is enabled.
    static var defaultBackupFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(ProductIdentity.storageDirectoryName, isDirectory: true)
            .appendingPathComponent("FolderSyncBackups", isDirectory: true)
    }

    // MARK: - Variables

    let browser: BrowserStore
    let spaceAccess: BrowserSpaceAccessController
    /// The folder exports go to while the person has chosen none.
    let defaultFolder: URL
    /// Where automatic local backups go before folder sync merges incoming changes.
    let backupFolder: URL

    private(set) var isEnabled: Bool
    private(set) var folder: URL
    private(set) var lastExportedAt: Date?
    /// The dated folder of the newest export, where it can be shown.
    private(set) var lastExportURL: URL?
    private(set) var isWriting = false
    /// Why the latest export was not written, until one is.
    private(set) var failure: String?

    private(set) var syncsFromFolder: Bool
    private(set) var lastSyncedAt: Date?
    private(set) var lastSyncedExportName: String?
    private(set) var lastSyncedDigest: String?
    private(set) var lastSyncSummary: String?
    private(set) var isSyncing = false
    private(set) var syncFailure: String?

    /// The workspace's Spaces that ask for authentication and are locked,
    /// which keep an export from being written.
    var lockedSpaces: [SpaceModel] {
        (browser.workspaceModel?.spaces.models ?? []).filter(spaceAccess.isLocked)
    }

    private let defaults: UserDefaults?
    private let now: () -> Date
    private let syncDebounce: Duration
    private let makeWatcher: FolderWatcherFactory
    private let postNotice: @MainActor (BrowserNotice) -> Void
    private var fingerprint: String?
    private var checks: Task<Void, Never>?
    private var watcher: (any BrowserExportFolderWatching)?
    private var pendingSyncTask: Task<Void, Never>?
    private var isStarted = false

    // MARK: - Initializers

    /// Reads the person's choices from `defaults`; with none, nothing is
    /// remembered past this launch.
    init(
        browser: BrowserStore,
        spaceAccess: BrowserSpaceAccessController,
        defaults: UserDefaults?,
        defaultFolder: URL = BrowserAutomaticExport.documentsFolder,
        backupFolder: URL = BrowserAutomaticExport.defaultBackupFolder,
        syncDebounce: Duration = BrowserAutomaticExport.defaultSyncDebounce,
        watcherFactory: @escaping FolderWatcherFactory = BrowserPlatformAutomaticExport.makeFolderWatcher,
        postNotice: @escaping @MainActor (BrowserNotice) -> Void = { BrowserNoticeCenter.shared.post($0) },
        now: @escaping () -> Date = Date.init
    ) {
        self.browser = browser
        self.spaceAccess = spaceAccess
        self.defaults = defaults
        self.defaultFolder = defaultFolder
        self.backupFolder = backupFolder
        self.syncDebounce = syncDebounce
        self.makeWatcher = watcherFactory
        self.postNotice = postNotice
        self.now = now
        isEnabled = defaults?.object(forKey: Key.isEnabled) as? Bool ?? true
        folder =
            defaults?.string(forKey: Key.folder).map { URL(fileURLWithPath: $0, isDirectory: true) } ?? defaultFolder
        lastExportedAt = defaults?.object(forKey: Key.lastExportedAt) as? Date
        lastExportURL = defaults?.string(forKey: Key.lastExportPath).map { URL(fileURLWithPath: $0, isDirectory: true) }
        fingerprint = defaults?.string(forKey: Key.fingerprint)
        syncsFromFolder = defaults?.object(forKey: Key.syncsFromFolder) as? Bool ?? false
        lastSyncedAt = defaults?.object(forKey: Key.lastSyncedAt) as? Date
        lastSyncedExportName = defaults?.string(forKey: Key.lastSyncedExportName)
        lastSyncedDigest = defaults?.string(forKey: Key.lastSyncedDigest)
        lastSyncSummary = defaults?.string(forKey: Key.lastSyncSummary)
    }

    isolated deinit {
        checks?.cancel()
        pendingSyncTask?.cancel()
        watcher?.stop()
    }

    // MARK: - Actions - Scheduling

    /// What a check at `now` writes, given when the newest export was
    /// written. A clock set back counts as a day passed.
    nonisolated static func due(at now: Date, lastExportedAt: Date?) -> Due {
        guard let lastExportedAt else { return .always }
        let elapsed = now.timeIntervalSince(lastExportedAt)
        if elapsed >= dailyInterval || elapsed < 0 { return .always }
        return elapsed >= changeInterval ? .ifChanged : .none
    }

    /// Checks every `checkInterval` until `stop`, the first time one
    /// interval after it starts, so a launch is never slowed by an export.
    func start() {
        isStarted = true
        if checks == nil {
            checks = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: Self.checkInterval)
                    guard !Task.isCancelled, let self else { return }
                    await self.check()
                }
            }
        }
        refreshWatcher()
    }

    func stop() {
        isStarted = false
        checks?.cancel()
        checks = nil
        pendingSyncTask?.cancel()
        pendingSyncTask = nil
        watcher?.stop()
        watcher = nil
    }

    /// Writes an export when one is due and every Space is open.
    func check() async {
        guard isEnabled else { return }
        switch Self.due(at: now(), lastExportedAt: lastExportedAt) {
        case .none: return
        case .ifChanged: await write(unlessFingerprint: fingerprint)
        case .always: await write(unlessFingerprint: nil)
        }
    }

    // MARK: - Actions - Choices

    func setEnabled(_ enabled: Bool) {
        isEnabled = enabled
        defaults?.set(enabled, forKey: Key.isEnabled)
    }

    func setSyncsFromFolder(_ enabled: Bool) {
        guard syncsFromFolder != enabled else { return }
        syncsFromFolder = enabled
        defaults?.set(enabled, forKey: Key.syncsFromFolder)
        if !enabled {
            syncFailure = nil
        }
        refreshWatcher()
    }

    /// Sends later exports to `url`. The exports already written stay where
    /// they are.
    func setFolder(_ url: URL) {
        folder = url
        failure = nil
        syncFailure = nil
        defaults?.set(url.path, forKey: Key.folder)
        if syncsFromFolder {
            rebuildWatcher()
            scheduleSync()
        }
    }

    /// Writes an export now, whatever changed.
    func exportNow() async {
        await write(unlessFingerprint: nil)
    }

    /// Checks the export folder now and merges any incoming changes after making a
    /// local backup.
    func syncNow() async {
        await syncFromFolder(announceWhenUpToDate: true)
    }

    // MARK: - Actions - Folder Sync

    func syncFromFolder(announceWhenUpToDate: Bool = false) async {
        guard !isSyncing, !isWriting, lockedSpaces.isEmpty else { return }
        isSyncing = true
        defer { isSyncing = false }

        let core = browser.core
        let inspect = InspectExportFolder(
            workspaceID: browser.family.workspaceID,
            folder: folder.path,
            lastAppliedExportName: lastSyncedExportName,
            localBaselineAt: lastExportedAt
        )
        do {
            let diff = try await Task.detached(priority: .utility) { try core.query(inspect) }.value
            if !diff.hasChanges || (diff.contentDigest != nil && diff.contentDigest == lastSyncedDigest) {
                if let name = diff.exportNameOrFallback { recordSyncedExport(name: name, digest: diff.contentDigest) }
                syncFailure = nil
                if announceWhenUpToDate {
                    postNotice(
                        BrowserNotice(
                            message: String(localized: "Export folder is already up to date."),
                            systemImage: "checkmark.circle"))
                }
                return
            }
            guard !isWriting, lockedSpaces.isEmpty, let exportPath = diff.exportPath else { return }
            try browser.core.send(
                MergeExportFolder(
                    workspaceID: browser.family.workspaceID,
                    exportPath: exportPath,
                    backupFolder: backupFolder.path,
                    localBaselineAt: lastExportedAt))
            let syncedAt = now()
            let summary = Self.summary(for: diff)
            lastSyncedAt = syncedAt
            lastSyncSummary = summary
            defaults?.set(syncedAt, forKey: Key.lastSyncedAt)
            defaults?.set(summary, forKey: Key.lastSyncSummary)
            if let name = diff.exportNameOrFallback {
                recordSyncedExport(name: name, digest: diff.contentDigest)
            }
            syncFailure = nil
            postNotice(BrowserNotice(message: summary, systemImage: "arrow.triangle.2.circlepath"))
        } catch {
            let description = error.personFacingDescription
            syncFailure = description
            postNotice(.failure(description))
        }
    }

    private func refreshWatcher() {
        guard isStarted, syncsFromFolder else {
            pendingSyncTask?.cancel()
            pendingSyncTask = nil
            watcher?.stop()
            watcher = nil
            return
        }
        rebuildWatcher()
    }

    private func rebuildWatcher() {
        pendingSyncTask?.cancel()
        pendingSyncTask = nil
        watcher?.stop()
        watcher = nil
        guard isStarted, syncsFromFolder else { return }
        let created = makeWatcher(folder) { [weak self] in
            self?.scheduleSync()
        }
        watcher = created
        created?.start()
    }

    private func scheduleSync() {
        guard isStarted, syncsFromFolder else { return }
        pendingSyncTask?.cancel()
        pendingSyncTask = Task { [weak self, debounce = syncDebounce] in
            do {
                try await Task.sleep(for: debounce)
            } catch {
                return
            }
            guard let self, !Task.isCancelled, self.syncsFromFolder else { return }
            await self.syncFromFolder(announceWhenUpToDate: false)
        }
    }

    private func recordSyncedExport(name: String, digest: String?) {
        lastSyncedExportName = name
        defaults?.set(name, forKey: Key.lastSyncedExportName)
        if let digest {
            lastSyncedDigest = digest
            defaults?.set(digest, forKey: Key.lastSyncedDigest)
        }
    }

    private static func summary(for diff: ExportFolderDiff) -> String {
        var parts: [String] = []
        if diff.spacesAdded > 0 {
            parts.append(
                diff.spacesAdded == 1 ? String(localized: "1 Space") : String(localized: "\(diff.spacesAdded) Spaces"))
        }
        if diff.foldersAdded > 0 {
            parts.append(
                diff.foldersAdded == 1
                    ? String(localized: "1 folder") : String(localized: "\(diff.foldersAdded) folders"))
        }
        let tabCount = diff.tabsAdded + diff.tabsUpdated
        if tabCount > 0 {
            parts.append(tabCount == 1 ? String(localized: "1 tab") : String(localized: "\(tabCount) tabs"))
        }
        let boostCount = diff.boostsAdded + diff.boostsUpdated
        if boostCount > 0 {
            parts.append(boostCount == 1 ? String(localized: "1 Boost") : String(localized: "\(boostCount) Boosts"))
        }
        var message =
            parts.isEmpty
            ? String(localized: "Merged changes from export folder.")
            : String(localized: "Merged \(parts.joined(separator: ", ")) from export folder.")
        if diff.unapprovedScriptsSkipped > 0 {
            message += " " + String(localized: "Custom scripts remained unapproved.")
        }
        return message
    }

    // MARK: - Actions - Writing

    /// Asks the core for an export into `folder` away from the main thread,
    /// none when nothing a person would miss changed since `fingerprint`.
    private func write(unlessFingerprint: String?) async {
        guard !isWriting, lockedSpaces.isEmpty else { return }
        isWriting = true
        defer { isWriting = false }
        let core = browser.core
        let query = WriteExportFolder(
            workspaceID: browser.family.workspaceID, folder: folder.path, unlessFingerprint: unlessFingerprint)
        do {
            let written = try await Task.detached(priority: .utility) { try core.query(query) }.value
            fingerprint = written.fingerprint
            defaults?.set(written.fingerprint, forKey: Key.fingerprint)
            failure = nil
            guard let path = written.path else { return }
            let writtenAt = now()
            let writtenURL = URL(fileURLWithPath: path, isDirectory: true)
            lastExportedAt = writtenAt
            lastExportURL = writtenURL
            lastSyncedExportName = writtenURL.lastPathComponent
            defaults?.set(writtenAt, forKey: Key.lastExportedAt)
            defaults?.set(path, forKey: Key.lastExportPath)
            defaults?.set(writtenURL.lastPathComponent, forKey: Key.lastSyncedExportName)
        } catch {
            failure = error.personFacingDescription
        }
    }
}

extension ExportFolderDiff {
    fileprivate var exportNameOrFallback: String? {
        exportName ?? exportPath.map { URL(fileURLWithPath: $0).lastPathComponent }
    }
}
