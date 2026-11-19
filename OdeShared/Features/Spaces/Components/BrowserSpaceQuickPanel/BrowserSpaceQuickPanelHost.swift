import SwiftUI

extension EnvironmentValues {
    /// What a Space's quick panel needs from the window it opens in; nil
    /// where Spaces have no panel, as in setup.
    @Entry var browserSpaceQuickPanel: BrowserSpaceQuickPanelHost? = nil
    /// Erases a removed Space's data on every engine; nil where Spaces cannot
    /// be removed.
    @Entry var browserSpaceDataDeleter: (any BrowserSpaceDataDeleting)? = nil
}

/// The window a Space's quick panel opens in: the store it edits the Space
/// through, what erases a removed Space's data, and the way into the Space's
/// full editor.
@MainActor
struct BrowserSpaceQuickPanelHost {
    let browser: BrowserStore
    let dataDeleter: (any BrowserSpaceDataDeleting)?
    let openEditor: (BrowserSpaceRuntimeAssignment) -> Void
}
