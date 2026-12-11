import SwiftUI
import UniformTypeIdentifiers

/// The automatic export's settings: whether it runs, the folder it writes
/// to, optional active folder sync across Macs, an export or check on demand,
/// and how the latest export and merge went.
struct BrowserAutomaticExportSection: View {
    // MARK: - Variables

    let automaticExport: BrowserAutomaticExport
    var presentsSystemPanels = true
    var headerTitle: LocalizedStringKey = "Automatic export"
    var includesSearchTarget = true
    @State private var isChoosingFolder = false

    private var isEnabled: Binding<Bool> {
        Binding(get: { automaticExport.isEnabled }, set: { automaticExport.setEnabled($0) })
    }

    private var syncsFromFolder: Binding<Bool> {
        Binding(get: { automaticExport.syncsFromFolder }, set: { automaticExport.setSyncsFromFolder($0) })
    }

    // MARK: - Actions - Content

    var body: some View {
        Section {
            autoExportToggle
            if BrowserPlatformAutomaticExport.supportsFolderSync {
                Toggle("Watch folder and merge changes", isOn: syncsFromFolder)
                    .accessibilityIdentifier("automatic-export-sync-from-folder")
            }
            LabeledContent("Folder") {
                HStack(spacing: 8) {
                    Text((automaticExport.folder.path as NSString).abbreviatingWithTildeInPath)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(.secondary)
                        .help(automaticExport.folder.path)
                    Button("Choose…") { isChoosingFolder = true }
                        .accessibilityIdentifier("automatic-export-choose-folder")
                }
            }
            HStack(spacing: 8) {
                Button("Export Now") {
                    Task { await automaticExport.exportNow() }
                }
                .disabled(
                    automaticExport.isWriting || automaticExport.isSyncing || !automaticExport.lockedSpaces.isEmpty
                )
                .accessibilityIdentifier("automatic-export-now")
                if let reveal = BrowserPlatformAutomaticExport.reveal, let url = automaticExport.lastExportURL {
                    Button("Show in Finder") { reveal(url) }
                        .accessibilityIdentifier("automatic-export-show")
                }
            }
            if BrowserPlatformAutomaticExport.supportsFolderSync {
                Button("Check Folder Now") {
                    Task { await automaticExport.syncNow() }
                }
                .disabled(
                    automaticExport.isWriting || automaticExport.isSyncing || !automaticExport.lockedSpaces.isEmpty
                )
                .accessibilityIdentifier("automatic-export-sync-now")
            }
            status
            if BrowserPlatformAutomaticExport.supportsFolderSync {
                syncStatus
            }
        } header: {
            Text(headerTitle)
        } footer: {
            Text(footerCopy)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("automatic-export-description")
        }
        .modifier(
            BrowserAutomaticExportFolderPanel(
                isPresented: $isChoosingFolder, presentsSystemPanels: presentsSystemPanels,
                choose: automaticExport.setFolder))
    }

    @ViewBuilder
    private var autoExportToggle: some View {
        if includesSearchTarget {
            Toggle("Export automatically", isOn: isEnabled)
                .accessibilityIdentifier("automatic-export-enabled")
                .settingsSearchTarget(.automaticExport)
        } else {
            Toggle("Export automatically", isOn: isEnabled)
                .accessibilityIdentifier("automatic-export-enabled")
        }
    }

    private var footerCopy: LocalizedStringKey {
        if BrowserPlatformAutomaticExport.supportsFolderSync {
            "Ode writes your Spaces, tabs, bookmarks, Boost styles, and history to your chosen folder every day, and within an hour of durable changes. Watching an iCloud Drive or shared folder merges newer changes from another Mac while Ode is active, keeps your open tabs, and saves a dated local backup first. Passwords, passkeys, cookies, website data, and custom scripts are never written or auto-trusted."
        } else {
            "Ode writes your Spaces, tabs, bookmarks and history to your chosen folder every day, and again within an hour of a change to your Spaces, pinned tabs or folders. Other apps can read the files: JSON, HTML bookmarks and JSON Lines. The last 7 exports are kept. Passwords and cookies are never written."
        }
    }

    @ViewBuilder
    private var status: some View {
        Group {
            if automaticExport.isWriting {
                ProgressView("Exporting…")
                    .controlSize(.small)
            } else if let failure = automaticExport.failure {
                Label(failure, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
            } else if !automaticExport.lockedSpaces.isEmpty {
                Text("Exports wait until every Space is unlocked.")
                    .foregroundStyle(.secondary)
            } else if let lastExportedAt = automaticExport.lastExportedAt {
                Text("Last exported \(lastExportedAt.formatted(date: .abbreviated, time: .shortened)).")
                    .foregroundStyle(.secondary)
            } else {
                Text("Not exported yet.")
                    .foregroundStyle(.secondary)
            }
        }
        .font(.footnote)
        .accessibilityIdentifier("automatic-export-status")
    }

    @ViewBuilder
    private var syncStatus: some View {
        Group {
            if automaticExport.isSyncing {
                ProgressView("Checking export folder…")
                    .controlSize(.small)
            } else if let syncFailure = automaticExport.syncFailure {
                Label(syncFailure, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
            } else if let lastSyncedAt = automaticExport.lastSyncedAt {
                let summary = automaticExport.lastSyncSummary.map { " \($0)" } ?? ""
                Text("Last merged \(lastSyncedAt.formatted(date: .abbreviated, time: .shortened)).\(summary)")
                    .foregroundStyle(.secondary)
            } else if automaticExport.syncsFromFolder {
                Text("Watching folder while Ode is active.")
                    .foregroundStyle(.secondary)
            }
        }
        .font(.footnote)
        .accessibilityIdentifier("automatic-export-sync-status")
    }
}

/// The folder panel, where the shell presents system panels.
private struct BrowserAutomaticExportFolderPanel: ViewModifier {
    // MARK: - Variables

    @Binding var isPresented: Bool
    let presentsSystemPanels: Bool
    let choose: @MainActor (URL) -> Void

    // MARK: - Actions - Content

    func body(content: Content) -> some View {
        if presentsSystemPanels {
            content.fileImporter(isPresented: $isPresented, allowedContentTypes: [.folder]) { result in
                if case .success(let url) = result { choose(url) }
            }
        } else {
            content
        }
    }
}
