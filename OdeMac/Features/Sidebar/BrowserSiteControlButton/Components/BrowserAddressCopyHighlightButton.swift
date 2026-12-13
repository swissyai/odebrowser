import SwiftUI

/// Address-bar button shown while text is selected on an HTTP/HTTPS page to copy
/// a clean `#:~:text=` link to the highlight.
struct BrowserAddressCopyHighlightButton: View {
    // MARK: - Variables

    let page: BrowserPage

    var body: some View {
        Button {
            Task { _ = await page.copyLinkToHighlight() }
        } label: {
            Image(systemName: "highlighter")
                .font(
                    .system(
                        size: BrowserTabTrailingControlMetrics.pointer.glyphSize,
                        weight: .medium
                    )
                )
                .frame(
                    width: BrowserSiteControlMetrics.triggerSize.width,
                    height: BrowserSiteControlMetrics.triggerSize.height
                )
                .contentShape(.rect)
        }
        .buttonStyle(
            OdeChromeButtonStyle(
                controlSize: BrowserSiteControlMetrics.triggerSize
            )
        )
        .foregroundStyle(.secondary)
        .accessibilityLabel("Copy Link to Highlight")
        .accessibilityIdentifier("browser-address-copy-highlight")
        .help("Copy Link to Highlight")
    }
}
