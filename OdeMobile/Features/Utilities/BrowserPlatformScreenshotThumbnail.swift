import SwiftUI

/// Fallback icon for screenshot rows on compact platforms.
struct BrowserPlatformScreenshotThumbnail: View {
    // MARK: - Variables

    let fileURL: URL
    let filename: String

    var body: some View {
        Image(systemName: BrowserDownloadFileKind(filename: filename).symbol)
            .font(.system(size: 19, weight: .medium))
            .foregroundStyle(SpaceRoleStyle.secondaryText)
            .frame(
                width: BrowserDownloadRowPresentation.iconSide,
                height: BrowserDownloadRowPresentation.iconSide
            )
            .accessibilityHidden(true)
    }
}
