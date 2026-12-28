import SwiftUI

/// App-wide chrome choices. Presentation never changes browsing ownership.
///
/// The device's border and sidebar side live in ``BrowserDeviceAppearanceStore``
/// and reach a view by Observation; a window's environment carries its own
/// corner and the window's tab layout, density and sidebar style. A view reads only what it draws: one
/// that places the sidebar reads the store's side, one that only asks whether
/// pages have a frame reads ``BrowserDeviceAppearanceStore/isBorderless``, and
/// the page frames build this with ``device(_:windowCornerRadius:)``. A drag of
/// the border width so re-renders the frames alone, not the windows around
/// them.
struct BrowserChromeAppearance: Equatable {
    // MARK: - Static Variables

    /// A slim ring keeps the Space's color while leaving more room for pages.
    static let defaultBorderWidth: Double = 8
    static let borderWidthRange: ClosedRange<Double> = 0...10

    // MARK: - Variables

    var sidebarOnRight = false
    var borderWidth: Double = defaultBorderWidth
    /// The radius of the rounded corners of the window the page sits in. A
    /// full-screen window has none, and only the Mac measures its window.
    var windowCornerRadius: CGFloat?
    /// Whether the hosting window is in macOS full screen, where AppKit hides
    /// the titlebar window controls into the auto-hiding menu bar.
    var isWindowFullScreen = false
    /// Where the window lists its tabs. Only the Mac offers tabs on top.
    var tabLayout = BrowserTabLayout.defaultValue
    var density = BrowserLayoutDensity.defaultValue
    var sidebarStyle = BrowserSidebarStyle.defaultValue

    // MARK: - Initializers

    init(
        sidebarOnRight: Bool = false, borderWidth: Double = defaultBorderWidth, windowCornerRadius: CGFloat? = nil,
        isWindowFullScreen: Bool = false, tabLayout: BrowserTabLayout = .defaultValue,
        density: BrowserLayoutDensity = .defaultValue, sidebarStyle: BrowserSidebarStyle = .defaultValue
    ) {
        self.sidebarOnRight = sidebarOnRight
        self.borderWidth = borderWidth
        self.windowCornerRadius = windowCornerRadius
        self.isWindowFullScreen = isWindowFullScreen
        self.tabLayout = tabLayout
        self.density = density
        self.sidebarStyle = sidebarStyle
    }

    init(sidebarOnRight: Bool = false, borderless: Bool) {
        self.init(sidebarOnRight: sidebarOnRight, borderWidth: borderless ? 0 : Self.defaultBorderWidth)
    }

    /// The device's choices in a window whose corners have
    /// `windowCornerRadius`. Building it in a view's body tracks the border
    /// width and the sidebar side, as a page frame should.
    @MainActor
    static func device(
        _ store: BrowserDeviceAppearanceStore = .shared, windowCornerRadius: CGFloat?
    ) -> Self {
        Self(
            sidebarOnRight: store.sidebarOnRight, borderWidth: store.windowBorderWidth,
            windowCornerRadius: windowCornerRadius)
    }

    var frameWidth: CGFloat {
        CGFloat(
            borderWidth.isFinite ? min(max(borderWidth, 0), Self.borderWidthRange.upperBound) : Self.defaultBorderWidth)
    }
    var borderless: Bool { frameWidth == 0 }
    var pageCornerRadius: CGFloat { borderless ? 0 : framedPageCornerRadius }

    /// The corner radii of everything inside this window, from its corner.
    var cornerScale: OdeCornerScale { OdeCornerScale(window: windowCornerRadius) }

    /// The corner of a page inside the frame. It is concentric with the
    /// window's corner, so the frame keeps its width around the corner rather
    /// than pinching there; without a window corner to follow, the page keeps
    /// Ode's own radius.
    var framedPageCornerRadius: CGFloat {
        guard let windowCornerRadius else { return BrowserChromeLayout.pageCornerRadius }
        return max(0, windowCornerRadius - frameWidth)
    }

    /// The window's corner radius, read from the container corner insets of a
    /// view that reaches the bottom of the window. The bottom corners stand for
    /// the window: the top leading one also makes room for the window controls.
    static func windowCornerRadius(from insets: RectangleCornerInsets) -> CGFloat? {
        let radius = max(
            min(insets.bottomLeading.width, insets.bottomLeading.height),
            min(insets.bottomTrailing.width, insets.bottomTrailing.height)
        )
        return radius > 0 ? radius : nil
    }

    func sidebarEdge(in direction: LayoutDirection) -> HorizontalEdge {
        Self.sidebarEdge(onRight: sidebarOnRight, in: direction)
    }

    /// The edge a sidebar on the right, or on the left, takes in `direction`.
    static func sidebarEdge(onRight: Bool, in direction: LayoutDirection) -> HorizontalEdge {
        onRight == (direction == .leftToRight) ? .trailing : .leading
    }

    static func contentInsets(for rect: CGRect, in size: CGSize, direction: LayoutDirection) -> EdgeInsets {
        let left = max(0, rect.minX)
        let right = max(0, size.width - rect.maxX)
        return EdgeInsets(
            top: max(0, rect.minY),
            leading: direction == .leftToRight ? left : right,
            bottom: max(0, size.height - rect.maxY),
            trailing: direction == .leftToRight ? right : left
        )
    }

    /// The window's frame around a page: none on the side a docked sidebar
    /// meets it, nor on top where a bar of tabs on top meets it.
    func pageInsets(docked: Bool, belowTopBar: Bool = false, direction: LayoutDirection) -> EdgeInsets {
        guard !borderless else { return EdgeInsets() }
        let edge = sidebarEdge(in: direction)
        return EdgeInsets(
            top: belowTopBar ? 0 : frameWidth,
            leading: docked && edge == .leading ? 0 : frameWidth,
            bottom: frameWidth,
            trailing: docked && edge == .trailing ? 0 : frameWidth
        )
    }
}

@MainActor
enum BrowserChromeAppearancePreference {
    static let sidebarOnRightKey = "crest.appearance.sidebar-on-right"
    static let tabLayoutKey = BrowserTabLayout.key
    static let densityKey = BrowserLayoutDensity.key
    static let sidebarStyleKey = BrowserSidebarStyle.key

    /// The density as stored, for layout worked out outside a view.
    static var density: BrowserLayoutDensity {
        BrowserLayoutDensity.named(defaults.string(forKey: densityKey) ?? "")
    }
    static let borderWidthKey = "crest.appearance.window-border-width"
    static let borderlessKey = "crest.appearance.borderless"
    /// Set once the stored width has moved from the previous default to the
    /// current one.
    static let borderWidthDefaultKey = "ode.appearance.window-border-width-default"
    static let defaults = defaults(for: .current)

    static func defaults(for environment: BrowserLaunchEnvironment) -> UserDefaults {
        let defaults: UserDefaults
        if environment.requiresIsolation {
            let id = environment.persistentIsolationID ?? "ephemeral-\(UUID().uuidString)"
            defaults = UserDefaults(suiteName: BrowserLaunchEnvironment.isolatedDefaultsSuiteName(isolationID: id))!
        } else {
            defaults = .standard
        }
        migrateLegacyMobilePreference(in: defaults)
        migrateBorderWidth(in: defaults)
        return defaults
    }
}

extension BrowserChromeAppearancePreference {
    static func migrateBorderWidth(in defaults: UserDefaults) {
        if defaults.object(forKey: borderWidthKey) == nil {
            defaults.set(
                defaults.bool(forKey: borderlessKey) ? 0 : BrowserChromeAppearance.defaultBorderWidth,
                forKey: borderWidthKey
            )
        }
        // A stored width may be an explicit choice, even when it equals an
        // older default. Only an absent preference adopts the current default.
        defaults.set(BrowserChromeAppearance.defaultBorderWidth, forKey: borderWidthDefaultKey)
    }

    static func migrateLegacyMobilePreference(in defaults: UserDefaults) {
        let legacyKey = "crest.sidebar.collapsed.fullscreen.mobile"
        guard defaults.object(forKey: legacyKey) != nil else { return }
        if defaults.object(forKey: borderlessKey) == nil {
            defaults.set(defaults.bool(forKey: legacyKey), forKey: borderlessKey)
        }
        defaults.removeObject(forKey: legacyKey)
    }
}

extension EnvironmentValues {
    /// The window's tab layout, density and sidebar style, which the chrome
    /// reads as it draws.
    @Entry var browserChromeAppearance = BrowserChromeAppearance()
    /// The radius of the rounded corners of the window a view is in, which a
    /// framed page follows on Mac. A full-screen window has none, and only the
    /// Mac measures its window.
    @Entry var browserWindowCornerRadius: CGFloat? = nil
}
