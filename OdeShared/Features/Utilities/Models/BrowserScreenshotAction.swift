import Foundation

/// An action a person can take on a recent screenshot row in the Library.
struct BrowserScreenshotAction: Hashable, Identifiable, Sendable {
    // MARK: - Types

    enum Kind: Sendable {
        case quickLook
        case copyFile
        case revealInFinder
        case open
    }

    // MARK: - Static Variables

    static let quickLook = BrowserScreenshotAction(
        kind: .quickLook,
        name: "quickLook",
        title: "Quick Look",
        symbol: "eye"
    )
    static let copyFile = BrowserScreenshotAction(
        kind: .copyFile,
        name: "copyFile",
        title: "Copy File",
        symbol: "doc.on.doc"
    )
    static let revealInFinder = BrowserScreenshotAction(
        kind: .revealInFinder,
        name: "revealInFinder",
        title: "Show in Finder",
        symbol: "magnifyingglass"
    )
    static let open = BrowserScreenshotAction(
        kind: .open,
        name: "open",
        title: "Open",
        symbol: "arrow.up.forward.square"
    )

    /// Every screenshot action, in the order menus offer them.
    static let all = [quickLook, copyFile, revealInFinder, open]

    // MARK: - Variables

    let kind: Kind
    let name: String
    let title: LocalizedStringResource
    let symbol: String

    var id: String { name }

    // MARK: - Initializers

    private init(
        kind: Kind,
        name: String,
        title: LocalizedStringResource,
        symbol: String
    ) {
        self.kind = kind
        self.name = name
        self.title = title
        self.symbol = symbol
    }

    // MARK: - Actions - Identity

    static func == (lhs: BrowserScreenshotAction, rhs: BrowserScreenshotAction) -> Bool {
        lhs.name == rhs.name
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(name)
    }
}
