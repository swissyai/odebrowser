import SwiftUI

#if os(macOS)
    import AppKit

    extension View {
        /// Runs `action` when the view is right-clicked or Control-clicked,
        /// leaving every other click to the view beneath.
        func onSecondaryClick(_ action: @escaping () -> Void) -> some View {
            overlay(BrowserSecondaryClickArea(action: action))
        }
    }

    /// A transparent area that answers only a right click or a Control-click
    /// and lets every other event through to what lies beneath.
    private struct BrowserSecondaryClickArea: NSViewRepresentable {
        let action: () -> Void

        func makeNSView(context: Context) -> CatchingView {
            let view = CatchingView()
            view.action = action
            return view
        }

        func updateNSView(_ view: CatchingView, context: Context) {
            view.action = action
        }

        final class CatchingView: NSView {
            var action: (() -> Void)?

            override func hitTest(_ point: NSPoint) -> NSView? {
                guard let event = NSApp.currentEvent else { return nil }
                let isSecondary =
                    event.type == .rightMouseDown || event.type == .rightMouseUp
                    || (event.type == .leftMouseDown && event.modifierFlags.contains(.control))
                return isSecondary ? super.hitTest(point) : nil
            }

            override func rightMouseDown(with event: NSEvent) { action?() }

            override func mouseDown(with event: NSEvent) {
                guard event.modifierFlags.contains(.control) else { return super.mouseDown(with: event) }
                action?()
            }
        }
    }
#endif
