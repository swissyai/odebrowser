import AppKit
import SwiftUI

extension EnvironmentValues {
    /// Whether the sidebar containing the utility list is currently visible on screen.
    @Entry var browserSidebarIsVisible = true
}

/// Reports whether the hosting `NSWindow` is visible, unminiaturized, unhidden,
/// and unoccluded so background or hidden windows pause live work.
struct BrowserMacWindowVisibilityObserver: NSViewRepresentable {
    // MARK: - Types

    @MainActor
    final class ObserverView: NSView {
        // MARK: - Variables

        var onVisibilityChange: @MainActor (Bool) -> Void
        private var observers: [NSObjectProtocol] = []
        private var lastReportedVisibility: Bool?

        // MARK: - Initializers

        init(onVisibilityChange: @escaping @MainActor (Bool) -> Void) {
            self.onVisibilityChange = onVisibilityChange
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        // MARK: - Actions - Lifecycle

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            attachObservers()
            refresh()
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            nil
        }

        func stopObserving() {
            for observer in observers {
                NotificationCenter.default.removeObserver(observer)
            }
            observers.removeAll()
        }

        func refresh() {
            let isVisible = currentVisibility
            guard lastReportedVisibility != isVisible else { return }
            lastReportedVisibility = isVisible
            onVisibilityChange(isVisible)
        }

        private var currentVisibility: Bool {
            guard let window, window.isVisible, !window.isMiniaturized, !NSApp.isHidden else {
                return false
            }
            if BrowserLaunchEnvironment.current.isXCTestRuntime {
                return true
            }
            return window.occlusionState.contains(.visible)
        }

        private func attachObservers() {
            stopObserving()
            guard let window else { return }
            let center = NotificationCenter.default
            let notify: @Sendable (Notification) -> Void = { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.refresh()
                }
            }
            let windowNames: [Notification.Name] = [
                NSWindow.didChangeOcclusionStateNotification,
                NSWindow.didMiniaturizeNotification,
                NSWindow.didDeminiaturizeNotification,
                NSWindow.willCloseNotification,
            ]
            let windowObservers = windowNames.map {
                center.addObserver(forName: $0, object: window, queue: nil, using: notify)
            }
            let appObservers = [
                NSApplication.didHideNotification,
                NSApplication.didUnhideNotification,
            ].map {
                center.addObserver(forName: $0, object: NSApp, queue: nil, using: notify)
            }
            observers = windowObservers + appObservers
        }
    }

    // MARK: - Variables

    let onVisibilityChange: @MainActor (Bool) -> Void

    // MARK: - Actions - Representable

    func makeNSView(context: Context) -> ObserverView {
        ObserverView(onVisibilityChange: onVisibilityChange)
    }

    func updateNSView(_ nsView: ObserverView, context: Context) {
        nsView.onVisibilityChange = onVisibilityChange
        nsView.refresh()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: ObserverView, context: Context) -> CGSize? {
        .zero
    }

    static func dismantleNSView(_ nsView: ObserverView, coordinator: ()) {
        nsView.stopObserving()
    }
}
