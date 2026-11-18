import Foundation
import XCTest

@testable import Ode

/// Every model path answers to the one switch in Settings.
@MainActor
final class BrowserIntelligenceSwitchTests: XCTestCase {
    func testIntelligenceIsOffUntilAPersonTurnsItOn() {
        keepPreferences()
        UserDefaults.standard.removeObject(forKey: BrowserIntelligencePreference.enabledKey)

        XCTAssertFalse(BrowserIntelligencePreference.isEnabled)
        XCTAssertNil(BrowserIntelligenceProviderResolver.configuredProvider())
    }

    func testNoFeatureReachesAModelWhileTheSwitchIsOff() async {
        keepPreferences()
        UserDefaults.standard.set(false, forKey: BrowserIntelligencePreference.enabledKey)

        for choice in BrowserIntelligencePreference.Choice.all {
            UserDefaults.standard.set(choice.name, forKey: BrowserIntelligencePreference.providerKey)
            XCTAssertNil(BrowserIntelligenceProviderResolver.configuredProvider(), choice.name)
        }
        UserDefaults.standard.set(true, forKey: BrowserIntelligencePreference.tidyTitlesOnPinKey)
        XCTAssertFalse(BrowserIntelligencePreference.tidyTitlesOnPin)
        let title = await BrowserTidyTitles.title(for: "(3) Inbox - Mail - Example", host: "mail.example")
        XCTAssertNil(title)
        let tabs = (0..<3).map {
            BrowserTidyToday.Tab(id: UUID(), title: "Page \($0)", address: URL(string: "https://site\($0).example/"))
        }
        let proposal = await BrowserTidyToday(tabs: tabs).propose()
        XCTAssertTrue(proposal.groups.isEmpty)
        XCTAssertNotNil(proposal.reason)
    }

    /// With ChatGPT chosen and tidy titles on, pinning, saving and tidying in
    /// an ordinary window ask the model; the same steps in a private window
    /// send it nothing, and Tidy offers none of its tabs.
    func testAPrivateWindowsTabsNeverReachAModel() async throws {
        keepPreferences()
        let defaults = UserDefaults.standard
        defaults.set(true, forKey: BrowserIntelligencePreference.enabledKey)
        defaults.set(true, forKey: BrowserIntelligencePreference.tidyTitlesOnPinKey)
        let chatGPT = BrowserIntelligencePreference.Choice.chatGPT.name
        defaults.set(chatGPT, forKey: BrowserIntelligencePreference.providerKey)
        let model = RecordingIntelligenceProvider()

        let privateStore = BrowserStore.privateBrowsing(core: .hostingPages())
        privateStore.intelligenceProvider = { model }
        XCTAssertFalse(privateStore.letsIntelligenceReadTabs)
        let space = try XCTUnwrap(privateStore.shownSpace)
        let assignment = BrowserSpaceRuntimeAssignment(spaceID: space.id, profileID: space.profileID)
        var privateTabs: [UUID] = []
        let titles = ["(2) Private story - News", "Private recipe - Kitchen", "Private trip - Maps"]
        for (index, title) in titles.enumerated() {
            let url = try XCTUnwrap(URL(string: "https://site\(index).example/page"))
            let tabID = try XCTUnwrap(privateStore.openNewTab(url: url))
            let page = try XCTUnwrap(privateStore.openReportingPage(for: tabID))
            privateStore.finishNavigation(of: page, to: url, titled: title)
            page.release(keepingState: true)
            privateTabs.append(tabID)
        }
        let context = try XCTUnwrap(privateStore.sidebarListContext(for: space.id))
        XCTAssertTrue(context.tabActions.tidyableTabs().isEmpty, "Tidy offers no private tab")
        privateStore.pinTab(privateTabs[0])
        privateStore.saveTab(privateTabs[1])
        privateStore.tidyTabTitle(privateTabs[0], matching: assignment)

        let store = BrowserStore(seed: .preview)
        store.intelligenceProvider = { model }
        XCTAssertTrue(store.letsIntelligenceReadTabs)
        let ordinary = try XCTUnwrap(store.shownSpace?.tabs.models.first { $0.placement == .current && $0.isWebPage })
        store.pinTab(ordinary.id)
        var polls = 0
        while await model.prompts.isEmpty, polls < 200 {
            try await Task.sleep(for: .milliseconds(10))
            polls += 1
        }
        let prompts = await model.prompts
        XCTAssertEqual(prompts.count, 1, "Only the ordinary window's pin asked the model")
        XCTAssertFalse(prompts.contains { $0.contains("Private") })
    }

    /// Puts the person's own intelligence settings back after the test.
    private func keepPreferences() {
        let switches = [BrowserIntelligencePreference.enabledKey, BrowserIntelligencePreference.tidyTitlesOnPinKey]
        let storedSwitches = switches.map { UserDefaults.standard.object(forKey: $0) as? Bool }
        let storedProvider = UserDefaults.standard.string(forKey: BrowserIntelligencePreference.providerKey)
        addTeardownBlock {
            let defaults = UserDefaults.standard
            for (key, value) in zip(switches, storedSwitches) {
                if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
            }
            if let storedProvider {
                defaults.set(storedProvider, forKey: BrowserIntelligencePreference.providerKey)
            } else {
                defaults.removeObject(forKey: BrowserIntelligencePreference.providerKey)
            }
        }
    }
}

/// A model that answers every prompt with a short title and keeps each
/// prompt it was sent.
private actor RecordingIntelligenceProvider: BrowserIntelligenceProvider {
    private(set) var prompts: [String] = []

    func availability() async -> BrowserIntelligenceAvailability {
        BrowserIntelligenceAvailability(isAvailable: true, summary: "Ready")
    }

    func complete(instructions: String, prompt: String) async throws -> String {
        prompts.append(prompt)
        return "Tidy Title"
    }
}
