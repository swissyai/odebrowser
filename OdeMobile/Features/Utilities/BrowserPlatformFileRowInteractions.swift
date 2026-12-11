import SwiftUI

/// The compact shell hands files over through the share sheet and Files, so
/// a file row adds no drag or hover preview interactions of its own.
struct BrowserPlatformFileRowInteractions: ViewModifier {
    // MARK: - Variables

    let fileURL: URL?

    // MARK: - Actions - Body

    func body(content: Content) -> some View {
        content
    }
}
