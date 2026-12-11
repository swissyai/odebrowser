import SwiftUI

/// What the windowed shell adds to a download's row: delegates to the shared
/// file row interactions when the finished file still stands on disk.
struct BrowserPlatformDownloadRowInteractions: ViewModifier {
    // MARK: - Variables

    let download: DownloadState

    // MARK: - Actions - Body

    func body(content: Content) -> some View {
        content.modifier(BrowserPlatformFileRowInteractions(fileURL: download.savedFileURL()))
    }
}
