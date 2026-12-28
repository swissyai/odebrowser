import Foundation

/// A transient message at the top of a browser window. It asks nothing of the
/// person: anything that needs a decision is a dialog, and everything else
/// that Ode reports — a copy, a zoom change, an action that could not run —
/// is one of these. It may offer one action that undoes what it reports, such
/// as moving a page back to the engine it left.
struct BrowserNotice: Equatable, Hashable {
    // MARK: - Static Variables

    static let urlCopied = BrowserNotice(
        message: String(localized: "URL Copied"),
        systemImage: "checkmark.circle.fill"
    )

    static let copied = BrowserNotice(
        message: String(localized: "Copied"),
        systemImage: "checkmark.circle.fill"
    )

    static let openedInBackgroundTab = BrowserNotice(
        message: String(localized: "Opened in Background Tab"),
        systemImage: "plus.square.on.square"
    )

    // MARK: - Variables

    let message: String
    let systemImage: String
    var action: BrowserNoticeAction?
    /// What VoiceOver reads when the words alone would leave out what they
    /// report, as a bare zoom percentage does; nil reads the message.
    var accessibilityLabel: String?

    /// Long enough to read: short confirmations leave quickly, sentences stay,
    /// and one that offers an action stays longest, so the person can take it.
    var duration: Duration {
        guard action == nil else { return BrowserRootMetrics.noticeLongestDuration }
        let reading = Duration.milliseconds(message.count * 60)
        return min(max(BrowserRootMetrics.noticeDuration, reading), BrowserRootMetrics.noticeLongestDuration)
    }

    // MARK: - Actions - Notices

    /// What the window says once `filename` has finished downloading.
    static func downloadFinished(_ filename: String) -> BrowserNotice {
        BrowserNotice(
            message: String(localized: "Downloaded \(filename)"),
            systemImage: "checkmark.circle.fill"
        )
    }

    /// The page's zoom, as `label` names it.
    static func pageZoom(_ label: String) -> BrowserNotice {
        BrowserNotice(
            message: label, systemImage: "textformat.size",
            accessibilityLabel: String(localized: "Page zoom \(label)"))
    }

    /// What the window says once clearing one site's `category` ended:
    /// cleared by every engine, or not.
    static func siteData(_ category: BrowsingDataCategory, cleared: Bool) -> BrowserNotice {
        let title = (cleared ? category.clearedTitle : category.failedTitle) ?? category.title
        return BrowserNotice(
            message: String(localized: title),
            systemImage: cleared ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
    }

    /// A page kept `shortcut`, and pressing it again runs `command`.
    static func pressAgain(_ shortcut: BrowserShortcut, for command: ShortcutCommand) -> BrowserNotice {
        BrowserNotice(
            message: String(localized: "Press \(shortcut.displayString) Again to \(command.title())"),
            systemImage: "keyboard",
            accessibilityLabel: String(localized: "Press \(shortcut.spokenDescription) again to \(command.title())"))
    }

    /// An action that could not run, with `reason` saying why.
    static func failure(_ reason: String) -> BrowserNotice {
        BrowserNotice(message: reason, systemImage: "exclamationmark.triangle.fill")
    }

    /// Confirmation after copying one link, noting when tracking parameters
    /// were removed.
    static func linkCopied(removedTrackers: Int) -> BrowserNotice {
        guard removedTrackers > 0 else { return .urlCopied }
        return BrowserNotice(
            message: String(localized: "Clean Link Copied"),
            systemImage: "checkmark.circle.fill"
        )
    }

    /// Confirmation after copying one or more tab links.
    static func linksCopied(count: Int, removedTrackers: Int) -> BrowserNotice {
        guard count > 1 else { return linkCopied(removedTrackers: removedTrackers) }
        return BrowserNotice(
            message: removedTrackers > 0
                ? String(localized: "Clean Links Copied")
                : String(localized: "Links Copied"),
            systemImage: "checkmark.circle.fill"
        )
    }

    /// Confirmation after copying a Markdown-formatted link.
    static func markdownLinkCopied(removedTrackers: Int) -> BrowserNotice {
        BrowserNotice(
            message: removedTrackers > 0
                ? String(localized: "Clean Markdown Link Copied")
                : String(localized: "Markdown Link Copied"),
            systemImage: "checkmark.circle.fill"
        )
    }

    /// Confirmation after copying a Text Fragment link to highlighted text.
    static func highlightLinkCopied(removedTrackers: Int) -> BrowserNotice {
        BrowserNotice(
            message: removedTrackers > 0
                ? String(localized: "Clean Link to Highlight Copied")
                : String(localized: "Link to Highlight Copied"),
            systemImage: "highlighter"
        )
    }

    /// Confirmation after archiving a set of unrelated open tabs, with an Undo action.
    static func archivedTabs(count: Int, undo: (@MainActor () -> Void)? = nil) -> BrowserNotice {
        BrowserNotice(
            message: count == 1
                ? String(localized: "Archived 1 Tab")
                : String(localized: "Archived \(count) Tabs"),
            systemImage: "archivebox",
            action: undo.map { BrowserNoticeAction(title: String(localized: "Undo"), perform: $0) }
        )
    }

    /// Confirmation after restoring a set of tabs from archive or history, with an Undo action.
    static func restoredTabs(count: Int, undo: (@MainActor () -> Void)? = nil) -> BrowserNotice {
        BrowserNotice(
            message: count == 1
                ? String(localized: "Restored 1 Tab")
                : String(localized: "Restored \(count) Tabs"),
            systemImage: "arrow.uturn.backward.circle",
            action: undo.map { BrowserNoticeAction(title: String(localized: "Undo"), perform: $0) }
        )
    }

    /// Confirmation after copying private `@extract` output from the active page
    /// or visible Split View panes.
    static func extracted(_ format: PaletteExtractFormat) -> BrowserNotice {
        let message: String
        if format == .markdownTable {
            message = String(localized: "Copied Markdown Table")
        } else if format == .json {
            message = String(localized: "Copied JSON")
        } else if format == .csv {
            message = String(localized: "Copied CSV")
        } else if format == .compareSplitPanes {
            message = String(localized: "Copied Split View Comparison")
        } else {
            message = String(localized: "Copied Brief")
        }
        return BrowserNotice(message: message, systemImage: format.symbol)
    }
}
