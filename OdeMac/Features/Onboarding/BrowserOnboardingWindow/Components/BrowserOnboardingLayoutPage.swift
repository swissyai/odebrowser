import SwiftUI

/// The last page of setup: where tabs go, which Open Ode applies to the same
/// appearance controls as Settings before it finishes. The choice is kept in
/// `selection` while the person goes back and forth, and nothing is written
/// until Open Ode.
struct BrowserOnboardingLayoutPage: View {
    // MARK: - Variables

    @AppStorage(BrowserChromeAppearancePreference.tabLayoutKey, store: BrowserChromeAppearancePreference.defaults)
    private var storedLayout = BrowserTabLayout.defaultValue.name

    private let appearance: BrowserDeviceAppearanceStore

    let back: BrowserOnboardingBackAction
    let openOde: () -> Void
    /// Whether the page offers to keep the layout in use; a first run has none.
    let offersCurrentLayout: Bool
    @Binding var selection: BrowserOnboardingTabPlacement?

    init(
        back: BrowserOnboardingBackAction, openOde: @escaping () -> Void, offersCurrentLayout: Bool = true,
        selection: Binding<BrowserOnboardingTabPlacement?>,
        appearance: BrowserDeviceAppearanceStore = .shared,
        defaults: UserDefaults = BrowserChromeAppearancePreference.defaults
    ) {
        self.back = back
        self.openOde = openOde
        self.offersCurrentLayout = offersCurrentLayout
        _selection = selection
        self.appearance = appearance
        _storedLayout = AppStorage(
            wrappedValue: BrowserTabLayout.defaultValue.name,
            BrowserChromeAppearancePreference.tabLayoutKey, store: defaults)
    }

    func confirmSelection(_ selection: BrowserOnboardingTabPlacement) {
        storedLayout = selection.layout.name
        if !selection.layout.showsTopBar { appearance.sidebarOnRight = selection.onRight }
        openOde()
    }

    // MARK: - Actions - Presentation

    var body: some View {
        BrowserOnboardingLayoutContent(
            storedLayout: storedLayout, storedRight: appearance.sidebarOnRight,
            selection: $selection, addressPlacement: appearance.address.placement,
            offersCurrentLayout: offersCurrentLayout, back: back, keepCurrentLayout: openOde,
            confirmLayout: confirmSelection)
    }
}
