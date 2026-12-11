import SwiftUI

/// What the windowed shell adds to a file row: an existing file drags straight
/// out into Finder or another app, and the Space bar shows it in Quick Look
/// while the pointer rests on its row.
struct BrowserPlatformFileRowInteractions: ViewModifier {
    // MARK: - Variables

    let fileURL: URL?

    // MARK: - Actions - Body

    func body(content: Content) -> some View {
        if let fileURL {
            content
                .onDrag {
                    BrowserDownloadFileTransfer.dragItem(for: fileURL)
                } preview: {
                    BrowserDownloadDragPreview(fileURL: fileURL)
                }
                .onContinuousHover { phase in
                    switch phase {
                    case .active: BrowserMacDownloadQuickLook.shared.pointerMoved(over: fileURL)
                    case .ended: BrowserMacDownloadQuickLook.shared.pointerLeft(fileURL)
                    }
                }
                .onDisappear {
                    BrowserMacDownloadQuickLook.shared.pointerLeft(fileURL)
                }
        } else {
            content
        }
    }
}
