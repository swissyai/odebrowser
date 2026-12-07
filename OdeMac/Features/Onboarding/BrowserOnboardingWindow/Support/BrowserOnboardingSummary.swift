import Foundation
import SwiftUI

enum BrowserImportPreviewControls {
    static let sourceFooterLeadingSymbol: String? = nil
    static let usesAnchoredImportFooter = true
}

enum BrowserOnboardingLegacyDraftCleanup {
    static let importDraftKey = "crest.onboarding.import-draft"
    static let manualSetupDraftKey = "crest.onboarding.manual-setup-draft"

    static func clear(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: importDraftKey)
        defaults.removeObject(forKey: manualSetupDraftKey)
    }
}

enum BrowserOnboardingSummary {
    static func tabCount(_ count: Int) -> LocalizedStringResource {
        LocalizedStringResource("\(max(count, 0)) tabs", comment: "Tab count shown while reviewing a browser import.")
    }

    /// How many of a Space's pinned tabs move to a saved folder.
    static func overflowCount(_ count: Int) -> LocalizedStringResource {
        LocalizedStringResource(
            "\(max(count, 0)) pinned tabs move to a saved folder",
            comment: "Shown under the tab count while reviewing a browser import.")
    }

    static func passwordCount(_ count: Int) -> LocalizedStringResource {
        let count = max(count, 0)
        return LocalizedStringResource(
            "\(count) passwords",
            comment: "Password count shown while reviewing a browser import."
        )
    }

    static func extensionCount(included: Int, total: Int) -> LocalizedStringResource {
        let total = max(total, 0)
        let included = min(max(included, 0), total)
        return LocalizedStringResource(
            "\(included) of \(total) extensions",
            comment: "Extension count shown while reviewing a browser import. The first count is how many are on."
        )
    }

    /// ImportLeftOut entries are notices, not necessarily individual omitted
    /// items. Their reasons may carry quantities such as invalid addresses.
    static func noticeCount(_ count: Int) -> LocalizedStringResource {
        LocalizedStringResource(
            "\(max(count, 0)) import notices",
            comment: "Number of import notices, not the number of data items omitted. Details explain each notice."
        )
    }

    /// What setup did, as the core summed it up, sentence by sentence: what
    /// it brought or made, then how many passwords its imports couldn't save.
    static func completed(_ summary: SetupSummary) -> [LocalizedStringResource] {
        let did =
            summary.isImport
            ? completedImport(
                tabCount: summary.tabCount, passwordCount: summary.passwordCount, spaceCount: summary.spaceCount)
            : completedManualSetup(newSpaceCount: summary.spaceCount, addedTabCount: summary.tabCount)
        let unsaved = max(summary.unsavedPasswordCount, 0)
        guard unsaved > 0 else { return [did] }
        return [
            did,
            LocalizedStringResource(
                "\(unsaved) passwords couldn’t be saved.",
                comment: "Follows the setup completion summary when an import couldn’t save some passwords."),
        ]
    }

    private static func completedManualSetup(
        newSpaceCount: Int,
        addedTabCount: Int
    ) -> LocalizedStringResource {
        let spaces = max(newSpaceCount, 0)
        let tabs = max(addedTabCount, 0)
        if spaces == 0 {
            return LocalizedStringResource(
                "Updated your Spaces and added \(tabs) tabs.",
                comment: "Completion summary after updating existing Spaces."
            )
        }
        return LocalizedStringResource(
            "Created \(spaces) Spaces and added \(tabs) tabs.",
            comment:
                "Completion summary after manual setup. The first count is new Spaces; the second is added tabs."
        )
    }

    private static func completedImport(
        tabCount: Int,
        passwordCount: Int,
        spaceCount: Int
    ) -> LocalizedStringResource {
        let tabs = max(tabCount, 0)
        let passwords = max(passwordCount, 0)
        let spaces = max(spaceCount, 0)
        if tabs == 0, spaces > 0 {
            return completedEmptyImport(spaceCount: spaces, passwordCount: passwords)
        }
        if passwords == 0 {
            return LocalizedStringResource(
                "Imported \(tabs) reviewed tabs from \(spaces) source Spaces.",
                comment:
                    "Browser-import completion summary. The first count is imported tabs; the second is reviewed source Spaces."
            )
        }
        return LocalizedStringResource(
            "Imported \(tabs) reviewed tabs and \(passwords) passwords from \(spaces) source Spaces.",
            comment:
                "Browser-import completion summary. Counts are imported tabs, imported passwords, then reviewed source Spaces."
        )
    }

    private static func completedEmptyImport(
        spaceCount: Int,
        passwordCount: Int
    ) -> LocalizedStringResource {
        switch (spaceCount == 1, passwordCount == 0) {
        case (true, true):
            LocalizedStringResource(
                "Imported 1 empty Space.",
                comment: "Browser-import completion summary when one empty Space was imported."
            )
        case (false, true):
            LocalizedStringResource(
                "Imported \(spaceCount) empty Spaces.",
                comment: "Browser-import completion summary when multiple empty Spaces were imported."
            )
        case (true, false):
            LocalizedStringResource(
                "Imported 1 empty Space and \(passwordCount) passwords.",
                comment: "Browser-import completion summary when one empty Space and passwords were imported."
            )
        case (false, false):
            LocalizedStringResource(
                "Imported \(spaceCount) empty Spaces and \(passwordCount) passwords.",
                comment: "Browser-import completion summary when empty Spaces and passwords were imported."
            )
        }
    }
}
