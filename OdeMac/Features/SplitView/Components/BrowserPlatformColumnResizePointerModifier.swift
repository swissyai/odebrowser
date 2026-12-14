import SwiftUI

/// macOS owns real horizontal and vertical split-resize pointers, so each
/// divider says which axis it moves before anyone grabs it.
struct BrowserPlatformColumnResizePointerModifier: ViewModifier {
    var axis: Axis = .horizontal

    func body(content: Content) -> some View {
        content.pointerStyle(axis == .horizontal ? .columnResize : .rowResize)
    }
}
