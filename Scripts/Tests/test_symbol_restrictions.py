#!/usr/bin/env python3
"""No restricted system symbol is used outside the meaning Apple permits.

macOS lists, in CoreGlyphs' symbol_restrictions.strings, every SF Symbol that
may only refer to one Apple product, app or feature, such as `video`
(FaceTime) or `exclamationmark.icloud` (iCloud). Every string literal in the
app's Swift and C# sources that names one of them must appear below with the
permitted meaning it refers to, or with the reason it is not a symbol at all.
The Space icon concepts suggest no restricted symbol.
"""

from __future__ import annotations

import json
import pathlib
import plistlib
import re
import unittest


REPOSITORY_ROOT = pathlib.Path(__file__).resolve().parents[2]
RESTRICTIONS = pathlib.Path(
    "/System/Library/CoreServices/CoreGlyphs.bundle/Contents/Resources/symbol_restrictions.strings")
SOURCE_ROOTS = ("OdeShared", "OdeMac", "OdeMobile", "OdeCore/src")
# Generated contracts repeat the C# contract records, which are checked; the
# icon catalog lists restricted names in order to keep them out.
SKIPPED = {
    "OdeShared/Infrastructure/Core/Generated/CoreContracts.generated.swift",
    "OdeShared/Features/Sidebar/Components/BrowserIconCustomization/Search/BrowserIconCatalog.swift",
}
CONCEPTS = REPOSITORY_ROOT / "OdeShared" / "Resources" / "SpaceIconConcepts.json"
LITERAL = re.compile(r'"([a-z0-9][a-z0-9.]*)"')

TRANSLATION = "Apple's Translation framework translates the page or the Command Bar text"
ICLOUD = "iCloud sync or iCloud Keychain"
PASSKEYS = "passkeys"
NOT_A_SYMBOL = "not a symbol"

ALLOWED: dict[tuple[str, str], str] = {
    ("OdeShared/Features/PageTranslation/BrowserTranslationControls.swift", "translate"): TRANSLATION,
    ("OdeMac/App/Shell/BrowserMacApplicationAction.swift", "translate"): TRANSLATION,
    ("OdeCore/src/OdeCore/Contracts/Shortcuts/ShortcutCommand.cs", "translate"): TRANSLATION,
    ("OdeCore/src/OdeCore/Contracts/Palette/PaletteCard.cs", "translate"): TRANSLATION,
    ("OdeMobile/Features/Chrome/Components/MobilePageActions/Components/MobilePageActionsContent.swift",
     "translate"): TRANSLATION,
    ("OdeCore/src/OdeCore/Contracts/Sync/Control/CloudSyncPhase.cs", "icloud.slash"): ICLOUD,
    ("OdeCore/src/OdeCore/Contracts/Sync/Control/CloudSyncPhase.cs", "icloud.and.arrow.up"): ICLOUD,
    ("OdeCore/src/OdeCore/Contracts/Sync/Control/CloudSyncPhase.cs", "checkmark.icloud.fill"): ICLOUD,
    ("OdeCore/src/OdeCore/Contracts/Sync/Control/CloudSyncPhase.cs", "exclamationmark.icloud.fill"): ICLOUD,
    ("OdeCore/src/OdeCore/Contracts/Sync/Control/CloudSyncPhase.cs", "xmark.icloud.fill"): ICLOUD,
    ("OdeCore/src/OdeCore/Contracts/Session/ArchiveReason.cs", "icloud.and.arrow.down.fill"):
        "tabs that iCloud sync brought from another device",
    ("OdeCore/src/OdeCore/Contracts/Session/ArchiveFilterGroup.cs", "icloud.and.arrow.down.fill"):
        "tabs that iCloud sync brought from another device",
    ("OdeShared/Features/Settings/BrowserSyncSettingsView.swift", "exclamationmark.icloud"): ICLOUD,
    ("OdeShared/Features/Credentials/BrowserCredentialChrome/Components/BrowserCredentialSavePrompt/Components/"
     "BrowserCredentialSaveDestination.swift", "icloud"): ICLOUD,
    ("OdeShared/Features/Settings/BrowserPasswordSettingsPane/Components/BrowserPasswordDescriptorRow.swift",
     "icloud"): ICLOUD,
    ("OdeMobile/Features/Onboarding/MobileBrowserOnboardingView/Components/Pages/MobileOnboardingMacImportPage.swift",
     "icloud.fill"): "bringing the Mac's setup over through iCloud",
    ("OdeMobile/Features/Onboarding/MobileBrowserOnboardingView/Components/Pages/MobileOnboardingMacImportPage.swift",
     "iphone"): "the iPhone the setup arrives on",
    ("OdeCore/src/OdeCore/Contracts/Passkeys/PasskeyAccessStatus.cs", "person.badge.key"): PASSKEYS,
    ("OdeCore/src/OdeCore/Contracts/Passkeys/PasskeyAccessStatus.cs", "person.badge.key.fill"): PASSKEYS,
    ("OdeMac/Features/Settings/Models/BrowserSystemPermission.swift", "person.badge.key.fill"): PASSKEYS,
    ("OdeShared/Features/Credentials/BrowserPasskeyAccessView/BrowserPasskeyAccessView.swift",
     "touchid"): "Touch ID for local passkeys",
    ("OdeShared/Features/Autofill/BrowserAutofillChrome.swift",
     "touchid"): "Touch ID for payment card autofill",
    ("OdeShared/Features/Settings/BrowserPasswordSettingsPane/Components/BrowserAutofillSettingsSections.swift",
     "touchid"): "Touch ID for payment card autofill",
    ("OdeShared/Features/Settings/BrowserPasswordSettingsPane/Components/BrowserPaymentCardEditorSheet.swift",
     "touchid"): "Touch ID for payment card autofill",
    ("OdeMac/Infrastructure/DataPortability/BrowserExportFolderWatcher.swift", "icloud"): NOT_A_SYMBOL,
    ("OdeCore/src/OdeCore/Contracts/Portability/ImportSource.cs", "safari"): "importing from Safari",
    ("OdeShared/Infrastructure/Core/Seeds/Fixtures/SessionPreviewSeed.swift", "swift"):
        "the Swift.org and SwiftUI tabs of the sample session",
    ("OdeCore/src/OdeCore/Application/Device/KeptDownloadDocument.cs", "message"): NOT_A_SYMBOL,
    ("OdeCore/src/OdeCore/Application/Portability/ChromiumExtensions.cs", "message"): NOT_A_SYMBOL,
    ("OdeCore/src/OdeCore/Application/Portability/InstalledBrowser.cs", "safari"): NOT_A_SYMBOL,
    ("OdeCore/src/OdeCore/Application/Portability/ZenSessions.cs", "video"): "Zen's own icon name, mapped to another symbol",
    ("OdeCore/src/OdeCore/Contracts/Credentials/Files/CredentialFileFormat.cs", "safari"): NOT_A_SYMBOL,
    ("OdeCore/src/OdeCore/Contracts/Downloads/DownloadTextField.cs", "message"): NOT_A_SYMBOL,
    ("OdeCore/src/OdeCore/Contracts/Search/BuiltInSearchProvider.cs", "translate"): NOT_A_SYMBOL,
    ("OdeMac/Infrastructure/WebKit/BrowserLinkContextContentBridge.swift", "video"): NOT_A_SYMBOL,
    ("OdeCore/src/OdeCore/Domain/Palette/Finders/MediaFinder.cs", "video"): NOT_A_SYMBOL,
    ("OdeCore/src/OdeCore/Domain/Palette/LocalArtifactKind.cs", "video"): NOT_A_SYMBOL,
    ("OdeShared/Application/MediaSessions/BrowserMediaSessionStore.swift", "video"): NOT_A_SYMBOL,
    ("OdeShared/Infrastructure/WebKit/MediaSessions/MediaSessionContentBridge.swift", "video"): NOT_A_SYMBOL,
    ("OdeMac/Infrastructure/WebKit/BrowserPage+HostedWebNotifications.swift", "message"): NOT_A_SYMBOL,
    ("OdeShared/Infrastructure/WebKit/Geolocation/GeolocationCoordinator.swift", "message"): NOT_A_SYMBOL,
    ("OdeShared/Features/Chrome/Components/BrowserCommandPalette/BrowserCommandPalette.swift", "swift"):
        NOT_A_SYMBOL,
    ("OdeShared/Features/Chrome/Components/BrowserCommandPalette/Components/BrowserCommandPaletteIntentRow.swift",
     "swift"): NOT_A_SYMBOL,
    ("OdeShared/Features/Chrome/Components/BrowserCommandPalette/Components/BrowserCommandPaletteResultRow.swift",
     "swift"): NOT_A_SYMBOL,
    ("OdeShared/Features/Chrome/Components/BrowserCommandPalette/Components/BrowserCommandPaletteRowIcon.swift",
     "swift"): NOT_A_SYMBOL,
    ("OdeShared/Features/Chrome/Components/BrowserCommandPalette/Components/BrowserCommandPaletteRowTrailing.swift",
     "swift"): NOT_A_SYMBOL,
    ("OdeShared/Features/Chrome/Components/BrowserCommandPalette/Components/BrowserCommandPaletteSearchField.swift",
     "swift"): NOT_A_SYMBOL,
    ("OdeShared/Features/Chrome/Components/BrowserCommandPalette/Support/BrowserCommandPalettePreviewFixture.swift",
     "swift"): NOT_A_SYMBOL,
}


def restricted_names() -> set[str]:
    with RESTRICTIONS.open("rb") as stream:
        return set(plistlib.load(stream))


def restricted_literals(restricted: set[str]) -> set[tuple[str, str]]:
    """Each (source path, restricted name) a string literal spells."""
    found = set()
    for root in SOURCE_ROOTS:
        for path in (REPOSITORY_ROOT / root).rglob("*"):
            if path.suffix not in (".swift", ".cs") or not path.is_file():
                continue
            relative = str(path.relative_to(REPOSITORY_ROOT))
            if relative in SKIPPED or {"bin", "obj"}.intersection(path.parts):
                continue
            for name in LITERAL.findall(path.read_text(errors="ignore")):
                if name in restricted:
                    found.add((relative, name))
    return found


@unittest.skipUnless(RESTRICTIONS.exists(), "needs the macOS symbol restriction list")
class SymbolRestrictionTests(unittest.TestCase):
    def setUp(self) -> None:
        self.restricted = restricted_names()

    def test_every_restricted_symbol_is_used_only_for_its_permitted_meaning(self) -> None:
        found = restricted_literals(self.restricted)
        unexplained = sorted(found - ALLOWED.keys())
        self.assertEqual(
            unexplained, [],
            "Restricted symbols outside their permitted meaning; use an unrestricted symbol, "
            "or record the permitted meaning here")
        self.assertEqual(sorted(ALLOWED.keys() - found), [], "Entries no source uses any more")

    def test_space_icon_concepts_suggest_no_restricted_symbol(self) -> None:
        concepts = json.loads(CONCEPTS.read_text())["concepts"]
        offending = [(concept["id"], symbol) for concept in concepts for symbol in concept["symbols"]
                     if symbol in self.restricted]
        self.assertEqual(offending, [])


if __name__ == "__main__":
    unittest.main()
