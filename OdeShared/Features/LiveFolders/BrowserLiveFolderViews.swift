import SwiftUI

/// Popover for subscribing a folder to a local-first RSS, Atom, or GitHub feed.
struct BrowserLiveFolderPopover: View {
    let folderID: UUID
    let folderTitle: String
    @Binding var isPresented: Bool

    @State private var draftInput = ""
    @State private var validationMessage: String?

    private var store: BrowserLiveFolderStore { BrowserLiveFolderStore.shared }
    private var existing: BrowserLiveFolderSubscription? { store.subscription(for: folderID) }
    private var isRefreshing: Bool { store.refreshingFolderIDs.contains(folderID) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "dot.radiowaves.left.and.right")
                    .foregroundStyle(.tint)
                Text("Live Feed for \(folderTitle)")
                    .font(.headline)
                    .lineLimit(1)
            }

            Text(
                "Subscribe this folder to an RSS, Atom, or GitHub feed (such as owner/repo). Feeds refresh locally when you open the folder — no cloud relay."
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

            TextField("https://example.com/feed.xml or owner/repo", text: $draftInput)
                .textFieldStyle(.roundedBorder)
                .onSubmit(saveAndRefresh)

            if let message = validationMessage ?? existing?.lastError {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                if existing != nil {
                    Button("Remove Feed", role: .destructive) {
                        store.unsubscribe(folderID: folderID)
                        isPresented = false
                    }
                    Button("Refresh") {
                        Task { await store.refresh(folderID: folderID, force: true) }
                    }
                    .disabled(isRefreshing)
                }
                Spacer(minLength: 8)
                Button("Save & Refresh", action: saveAndRefresh)
                    .buttonStyle(.borderedProminent)
                    .disabled(draftInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isRefreshing)
            }
        }
        .padding(16)
        .frame(width: 340)
        .onAppear {
            draftInput = existing?.feedURL.absoluteString ?? ""
            validationMessage = nil
        }
    }

    private func saveAndRefresh() {
        do {
            _ = try store.subscribe(folderID: folderID, rawInput: draftInput)
            validationMessage = nil
            isPresented = false
            Task { await store.refresh(folderID: folderID, force: true) }
        } catch {
            validationMessage = error.localizedDescription
        }
    }
}

/// Compact feed rows rendered inside an expanded Live Folder.
struct BrowserLiveFolderFeedRows: View {
    let folderID: UUID
    let subscription: BrowserLiveFolderSubscription
    let openURL: (URL) -> Void

    @Environment(\.sidebarRowContentIndent) private var indent
    private var store: BrowserLiveFolderStore { BrowserLiveFolderStore.shared }
    private var isRefreshing: Bool { store.refreshingFolderIDs.contains(folderID) }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            statusHeader
            if subscription.items.isEmpty {
                emptyRow
            } else {
                ForEach(subscription.items) { item in
                    feedItemRow(item)
                }
            }
        }
        .padding(.top, 2)
        .padding(.bottom, 4)
        .task(id: subscription.feedURL) {
            await store.refresh(folderID: folderID, force: false)
        }
    }

    private var statusHeader: some View {
        HStack(spacing: 6) {
            Image(systemName: "dot.radiowaves.left.and.right")
                .font(.caption2)
                .foregroundStyle(SpaceRoleStyle.secondaryText)
            Text(subscription.displayLabel)
                .font(.caption2.weight(.medium))
                .foregroundStyle(SpaceRoleStyle.secondaryText)
                .lineLimit(1)
            Spacer(minLength: 4)
            Button {
                Task { await store.refresh(folderID: folderID, force: true) }
            } label: {
                if isRefreshing {
                    ProgressView()
                        .controlSize(.mini)
                } else {
                    Image(systemName: "arrow.clockwise")
                        .font(.caption2)
                        .foregroundStyle(SpaceRoleStyle.secondaryText)
                }
            }
            .buttonStyle(.plain)
            .help("Refresh Live Feed")
            .accessibilityLabel("Refresh Live Feed")
            .disabled(isRefreshing)
        }
        .padding(.leading, BrowserSidebarMetrics.layerInset + indent + 10)
        .padding(.trailing, BrowserSidebarMetrics.layerInset + BrowserSidebarMetrics.containerPadding + 6)
        .padding(.vertical, 3)
    }

    private var emptyRow: some View {
        Text(
            subscription.lastError
                ?? (isRefreshing ? "Checking feed…" : "No feed items yet.")
        )
        .font(.caption)
        .foregroundStyle(SpaceRoleStyle.secondaryText)
        .lineLimit(2)
        .padding(.leading, BrowserSidebarMetrics.layerInset + indent + 10)
        .padding(.trailing, BrowserSidebarMetrics.layerInset + BrowserSidebarMetrics.containerPadding + 6)
        .padding(.vertical, 4)
    }

    private func feedItemRow(_ item: BrowserLiveFolderFeedItem) -> some View {
        Button {
            openURL(item.url)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "arrow.up.right.square")
                    .font(.caption)
                    .foregroundStyle(SpaceRoleStyle.secondaryText)
                    .frame(width: 16, alignment: .center)
                Text(item.title)
                    .font(.callout)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 4)
            }
            .padding(.leading, BrowserSidebarMetrics.layerInset + indent + 10)
            .padding(.trailing, BrowserSidebarMetrics.layerInset + BrowserSidebarMetrics.containerPadding + 6)
            .padding(.vertical, 4)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(item.url.absoluteString)
    }
}
