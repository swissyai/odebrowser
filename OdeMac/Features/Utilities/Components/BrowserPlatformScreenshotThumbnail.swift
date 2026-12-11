import AppKit
@preconcurrency import QuickLookThumbnailing
import SwiftUI

/// Shows a Quick Look thumbnail for a screenshot file on macOS, falling back
/// to a file-kind symbol while loading or when generation fails.
struct BrowserPlatformScreenshotThumbnail: View {
    // MARK: - Variables

    let fileURL: URL
    let filename: String

    @Environment(\.displayScale) private var displayScale
    @State private var thumbnail: NSImage?

    var body: some View {
        Group {
            if let thumbnail {
                Image(nsImage: thumbnail)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: BrowserDownloadFileKind(filename: filename).symbol)
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(SpaceRoleStyle.secondaryText)
            }
        }
        .frame(
            width: BrowserDownloadRowPresentation.iconSide,
            height: BrowserDownloadRowPresentation.iconSide
        )
        .clipShape(.rect(cornerRadius: OdeCornerScale.inset, style: .continuous))
        .accessibilityHidden(true)
        .task(id: fileURL) {
            thumbnail = await loadThumbnail()
        }
    }

    // MARK: - Actions - Thumbnails

    private func loadThumbnail() async -> NSImage? {
        let side = BrowserDownloadRowPresentation.iconSide
        let request = QLThumbnailGenerator.Request(
            fileAt: fileURL,
            size: CGSize(width: side, height: side),
            scale: max(displayScale, 1),
            representationTypes: .thumbnail
        )
        return await withTaskCancellationHandler {
            let representation = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request)
            guard !Task.isCancelled else { return nil }
            return representation?.nsImage
        } onCancel: {
            QLThumbnailGenerator.shared.cancel(request)
        }
    }
}
