import Foundation

extension SetupImportReview {
    /// What the review brings, in one line: the selected tabs or Spaces, then the
    /// passwords and the pinned tabs that move to a saved folder, where there
    /// are any.
    var summary: LocalizedStringResource {
        let includedSpaces = spaces.count { $0.included }
        guard includedSpaces > 0 else {
            return LocalizedStringResource(
                "No Spaces selected",
                comment: "Shown in the browser-import review when every Space is excluded."
            )
        }
        let includedEmptySpaces = spaces.count { $0.included && $0.source.tabs.isEmpty && $0.source.folders.isEmpty }
        let tabs = max(includedTabCount, 0)
        let passwords = max(includedPasswordCount, 0)
        let overflowTabs = max(overflowTabIDs.count, 0)
        if tabs == 0 {
            return emptySelectionSummary(
                includedSpaces: includedSpaces,
                allEmpty: includedEmptySpaces == includedSpaces,
                passwords: passwords
            )
        }
        if includedEmptySpaces > 0 {
            return tabAndEmptySummary(
                tabs: tabs,
                emptySpaces: includedEmptySpaces,
                passwords: passwords,
                overflowTabs: overflowTabs
            )
        }
        return tabSummary(tabs: tabs, passwords: passwords, overflowTabs: overflowTabs)
    }

    private func emptySelectionSummary(
        includedSpaces: Int,
        allEmpty: Bool,
        passwords: Int
    ) -> LocalizedStringResource {
        switch (allEmpty, includedSpaces == 1, passwords == 0) {
        case (true, true, true):
            LocalizedStringResource("1 empty Space selected", comment: "One empty Space selected for browser import.")
        case (true, false, true):
            LocalizedStringResource(
                "\(includedSpaces) empty Spaces selected",
                comment: "Empty Spaces selected for browser import."
            )
        case (false, true, true):
            LocalizedStringResource("1 Space selected", comment: "One Space with no selected tabs chosen for import.")
        case (false, false, true):
            LocalizedStringResource(
                "\(includedSpaces) Spaces selected",
                comment: "Spaces with no selected tabs chosen for import."
            )
        case (true, true, false):
            LocalizedStringResource(
                "1 empty Space selected · \(passwords) passwords",
                comment: "One empty Space and passwords selected for browser import."
            )
        case (true, false, false):
            LocalizedStringResource(
                "\(includedSpaces) empty Spaces selected · \(passwords) passwords",
                comment: "Empty Spaces and passwords selected for browser import."
            )
        case (false, true, false):
            LocalizedStringResource(
                "1 Space selected · \(passwords) passwords",
                comment: "One Space with no selected tabs and passwords chosen for import."
            )
        case (false, false, false):
            LocalizedStringResource(
                "\(includedSpaces) Spaces selected · \(passwords) passwords",
                comment: "Spaces with no selected tabs and passwords chosen for import."
            )
        }
    }

    private func tabAndEmptySummary(
        tabs: Int,
        emptySpaces: Int,
        passwords: Int,
        overflowTabs: Int
    ) -> LocalizedStringResource {
        if emptySpaces == 1 {
            return singleEmptyTabSummary(tabs: tabs, passwords: passwords, overflowTabs: overflowTabs)
        }
        return multipleEmptyTabSummary(
            tabs: tabs,
            emptySpaces: emptySpaces,
            passwords: passwords,
            overflowTabs: overflowTabs
        )
    }

    private func singleEmptyTabSummary(tabs: Int, passwords: Int, overflowTabs: Int) -> LocalizedStringResource {
        switch (passwords == 0, overflowTabs == 0) {
        case (true, true):
            LocalizedStringResource(
                "\(tabs) tabs selected · 1 empty Space",
                comment: "Selected tabs and one empty Space in the browser-import review."
            )
        case (false, true):
            LocalizedStringResource(
                "\(tabs) tabs selected · 1 empty Space · \(passwords) passwords",
                comment: "Selected tabs, one empty Space, and passwords in the browser-import review."
            )
        case (true, false):
            LocalizedStringResource(
                "\(tabs) tabs selected · 1 empty Space · \(overflowTabs) pinned tabs move to a saved folder",
                comment: "Selected tabs, one empty Space, and overflow pinned tabs in the browser-import review."
            )
        case (false, false):
            LocalizedStringResource(
                "\(tabs) tabs selected · 1 empty Space · \(passwords) passwords · \(overflowTabs) pinned tabs move to a saved folder",
                comment:
                    "Selected tabs, one empty Space, passwords, and overflow pinned tabs in the browser-import review."
            )
        }
    }

    private func multipleEmptyTabSummary(
        tabs: Int,
        emptySpaces: Int,
        passwords: Int,
        overflowTabs: Int
    ) -> LocalizedStringResource {
        switch (passwords == 0, overflowTabs == 0) {
        case (true, true):
            LocalizedStringResource(
                "\(tabs) tabs selected · \(emptySpaces) empty Spaces",
                comment: "Selected tabs and multiple empty Spaces in the browser-import review."
            )
        case (false, true):
            LocalizedStringResource(
                "\(tabs) tabs selected · \(emptySpaces) empty Spaces · \(passwords) passwords",
                comment: "Selected tabs, multiple empty Spaces, and passwords in the browser-import review."
            )
        case (true, false):
            LocalizedStringResource(
                "\(tabs) tabs selected · \(emptySpaces) empty Spaces · \(overflowTabs) pinned tabs move to a saved folder",
                comment: "Selected tabs, multiple empty Spaces, and overflow pinned tabs in the browser-import review."
            )
        case (false, false):
            LocalizedStringResource(
                "\(tabs) tabs selected · \(emptySpaces) empty Spaces · \(passwords) passwords · \(overflowTabs) pinned tabs move to a saved folder",
                comment:
                    "Selected tabs, multiple empty Spaces, passwords, and overflow pinned tabs in the browser-import review."
            )
        }
    }

    private func tabSummary(tabs: Int, passwords: Int, overflowTabs: Int) -> LocalizedStringResource {
        switch (passwords == 0, overflowTabs == 0) {
        case (true, true):
            LocalizedStringResource(
                "\(tabs) tabs selected",
                comment: "Selected tab count in the browser-import review."
            )
        case (false, true):
            LocalizedStringResource(
                "\(tabs) tabs selected · \(passwords) passwords",
                comment:
                    "Browser-import review summary. The first count is tabs; the second is passwords."
            )
        case (true, false):
            LocalizedStringResource(
                "\(tabs) tabs selected · \(overflowTabs) pinned tabs move to a saved folder",
                comment:
                    "Browser-import review summary. The first count is selected tabs; the second is pinned tabs that must become saved tabs."
            )
        case (false, false):
            LocalizedStringResource(
                "\(tabs) tabs selected · \(passwords) passwords · \(overflowTabs) pinned tabs move to a saved folder",
                comment:
                    "Browser-import review summary. Counts are selected tabs, passwords, then pinned tabs that must become saved tabs."
            )
        }
    }
}
