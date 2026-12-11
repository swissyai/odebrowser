import SwiftUI

struct BrowserUtilityFilterMenu: View {
    let surface: BrowserUtilitySurface
    @Binding var filter: BrowserUtilityListFilter
    var clearHistory: (() -> Void)?
    var clearDownloads: (() -> Void)?
    /// Whether any download has ended and can leave the list.
    var canClearDownloads = false
    var chooseScreenshotsFolder: (() -> Void)?
    var resetScreenshotsFolder: (() -> Void)?
    var hasCustomScreenshotsFolder = false

    var body: some View {
        Menu {
            Group {
                Picker("Filter", selection: $filter) {
                    ForEach(surface.filters) { option in
                        Label(option.title, systemImage: option.systemImage)
                            .tag(option)
                    }
                }

                if let clearHistory, surface.clearsHistory {
                    Divider()
                    Button(
                        "Clear History",
                        systemImage: "trash",
                        role: .destructive
                    ) {
                        clearHistory()
                    }
                }

                if let clearDownloads, surface.clearsDownloads {
                    Divider()
                    // Files stay on disk, so this needs no confirmation.
                    Button("Clear Download Records", systemImage: "xmark.circle") {
                        clearDownloads()
                    }
                    .disabled(!canClearDownloads)
                }

                if let chooseScreenshotsFolder, surface.choosesFolder {
                    Divider()
                    Button(
                        String(localized: "Choose Screenshots Folder…"),
                        systemImage: "folder",
                        action: chooseScreenshotsFolder
                    )
                    if hasCustomScreenshotsFolder, let resetScreenshotsFolder {
                        Button(
                            String(localized: "Use Default Folder"),
                            systemImage: "arrow.counterclockwise",
                            action: resetScreenshotsFolder
                        )
                    }
                }
            }
            .odeMenuActionLabelStyle()
        } label: {
            Image(systemName: "line.3.horizontal.decrease")
                .frame(
                    width: BrowserUtilitySwitcherLayout.buttonSize,
                    height: BrowserChromeLayout.addressHeight
                )
                .contentShape(.rect)
        }
        .odeMenuActionLabelStyle()
        .menuIndicator(.hidden)
        .modifier(BrowserPlatformUtilityFilterMenuStyle())
        .help(Text(surface.filterLabel))
        .accessibilityLabel(Text(surface.filterLabel))
        .accessibilityValue(Text(filter.normalized(for: surface).title))
        .accessibilityIdentifier("utility-filter-button")
    }
}

#if DEBUG
    #Preview("History filters") {
        @Previewable @State var filter: BrowserUtilityListFilter = .all
        BrowserUtilityFilterMenu(surface: .history, filter: $filter, clearHistory: {}).padding()
    }
#endif
