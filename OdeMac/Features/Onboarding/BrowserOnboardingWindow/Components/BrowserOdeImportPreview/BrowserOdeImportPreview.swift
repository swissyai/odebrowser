import SwiftUI

struct BrowserOdeImportPreview: View {
    let space: SpaceModel?
    /// The images the Space's tabs would wear.
    let favicons: FaviconAssets
    let sourceName: String
    var isSpaceIncluded = true
    var matchedTabIDs: Set<UUID> = []
    /// The extensions the import installs in the Space, and their icons.
    var extensions: [ImportExtension] = []
    var extensionIcons: [String: NSImage] = [:]

    var body: some View {
        if !isSpaceIncluded {
            BrowserImportSidebarFrame(
                branding: .neutral
            ) {
                ContentUnavailableView(
                    "Space Skipped",
                    systemImage: "rectangle.stack.badge.minus",
                    description: Text("Check this Space to include it in the import.")
                )
            }
            .accessibilityLabel("Space skipped")
        } else if let space {
            BrowserImportSidebarFrame(branding: space.settings.look) {
                BrowserOdeImportContent(
                    space: space,
                    favicons: favicons,
                    matchedTabIDs: matchedTabIDs,
                    extensions: extensions,
                    extensionIcons: extensionIcons
                )
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Ode \(space.settings.name) sidebar after import")
        } else {
            BrowserImportSidebarFrame(
                branding: .neutral
            ) {
                ContentUnavailableView(
                    "Preview Unavailable",
                    systemImage: "rectangle.stack.badge.minus",
                    description: Text("Ode could not build this \(sourceName) Space preview.")
                )
            }
        }
    }
}
