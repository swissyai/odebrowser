import Foundation
import Observation

/// One page's Boosts: what its Space keeps, the one the person edits, and the
/// Boost script in the page's documents, through whichever engine shows it.
/// A page whose engine runs no Boost script has none to offer.
@MainActor
@Observable
final class BrowserBoostSession {
    // MARK: - Static Variables

    /// How long an edit waits for the next before the Space keeps it.
    static let saveDelay: Duration = .milliseconds(400)
    /// Ode blue, which outlines the element the pointer would hide.
    static let outlineColor = "#3050f0"

    // MARK: - Variables

    /// The Boosts the page's Space keeps.
    private(set) var boosts: SpaceBoosts?
    /// The Space whose Boosts this session applies and approves against.
    private(set) var spaceID: UUID?
    /// The Boost the person is editing, which the page shows in place of the
    /// one its site keeps until the Space keeps it too.
    private(set) var draft: SiteBoost?
    /// The person is editing the site's Boost.
    private(set) var isEditing = false
    /// The person is picking elements in the page to hide.
    private(set) var isHiding = false
    /// Whether the explicit custom JavaScript inspection sheet is open.
    var isShowingScriptApproval = false
    /// The unapproved script revision whose top banner the person dismissed.
    private(set) var dismissedBannerScriptKey: BrowserBoostScriptApprovalStore.Key?
    /// The site of the page's main document, as its Boost script last said.
    private(set) var documentSite: String?
    /// The CSS Focus adds to each site's pages, after the Space's Boost.
    private(set) var focusStyles: [String: String] = [:]

    /// The address the page shows, whose site a Boost applies to.
    @ObservationIgnored var siteURL: @MainActor () -> URL? = { nil }
    /// Keeps a Boost in the page's Space.
    @ObservationIgnored var save: @MainActor (SiteBoost) -> Void = { _ in }
    /// Forgets the page's Space's Boost for a site.
    @ObservationIgnored var remove: @MainActor (String) -> Void = { _ in }

    @ObservationIgnored private let approvalStore: BrowserBoostScriptApprovalStore
    @ObservationIgnored private var document: (any BrowserBoostDocument)?
    @ObservationIgnored private var hasPreparedDocument = false
    @ObservationIgnored private var preparedStyles: [String: String] = [:]
    @ObservationIgnored private var preparedKeepsScript = false
    /// The CSS the page's main document wears now, as far as this session put it there.
    @ObservationIgnored private var appliedCSS = ""
    /// The approved script already injected into the current document.
    @ObservationIgnored private var executedScriptKey: BrowserBoostScriptApprovalStore.Key?
    @ObservationIgnored private var pendingScriptTask: Task<Void, Never>?
    @ObservationIgnored private var pendingSave: Task<Void, Never>?

    /// The site the page shows, or nil for a page without one.
    var site: String? { BrowserSite.of(siteURL()) }
    /// Whether the person can boost the page: its engine runs the Boost
    /// script and it shows a site.
    var isAvailable: Bool { document != nil && site != nil }
    /// The Boost the page's site keeps, on or off.
    var kept: SiteBoost? { site.flatMap { boosts?.boost(forSite: $0) } }
    /// The Boost the page shows: the one being edited, else the kept one.
    var shown: SiteBoost? {
        if let draft, draft.site == site { return draft }
        return kept
    }
    /// The approval key for the shown Boost's non-empty custom JavaScript.
    var currentScriptKey: BrowserBoostScriptApprovalStore.Key? {
        guard let spaceID, let shown, shown.hasCustomScript else { return nil }
        return BrowserBoostScriptApprovalStore.Key(spaceID: spaceID, site: shown.site, script: shown.customJs)
    }
    /// Whether the shown Boost's custom JavaScript is approved on this Mac.
    var isCurrentScriptApproved: Bool {
        guard let key = currentScriptKey else { return false }
        return approvalStore.isApproved(key)
    }
    /// Whether an enabled Boost for the current site holds unapproved JavaScript.
    var hasUnapprovedCustomScript: Bool {
        guard let shown, shown.isEnabled, shown.hasCustomScript else { return false }
        return !isCurrentScriptApproved
    }
    /// Whether the shown Boost holds non-empty unapproved JavaScript (enabled or not).
    var hasPendingScriptReview: Bool {
        guard let shown, shown.hasCustomScript else { return false }
        return !isCurrentScriptApproved
    }
    /// Whether the page should show the warning banner for blocked JavaScript.
    var showsUnapprovedScriptBanner: Bool {
        hasUnapprovedCustomScript && currentScriptKey != dismissedBannerScriptKey && !isShowingScriptApproval
    }

    // MARK: - Initializers

    init(approvalStore: BrowserBoostScriptApprovalStore = .shared) {
        self.approvalStore = approvalStore
    }

    // MARK: - Actions - Engine

    /// Runs the page's Boosts through `document`, the page's engine's, or
    /// none for an engine that runs no Boost script.
    func attach(_ document: (any BrowserBoostDocument)?) {
        cancelPendingScript()
        self.document?.close()
        self.document = document
        hasPreparedDocument = false
        preparedStyles = [:]
        preparedKeepsScript = false
        appliedCSS = ""
        executedScriptKey = nil
        refresh()
    }

    /// Lets go of the page's engine, keeping what the person edits.
    func detach() {
        cancelPendingScript()
        stopHiding()
        document?.close()
        document = nil
        hasPreparedDocument = false
    }

    // MARK: - Actions - Following the Space

    /// Follows the Boosts the page's Space keeps now.
    func follow(_ boosts: SpaceBoosts?) {
        guard boosts != self.boosts else { return }
        self.boosts = boosts
        refresh()
    }

    /// Follows the Boosts `spaceID` keeps now.
    func follow(_ boosts: SpaceBoosts?, in spaceID: UUID) {
        guard boosts != self.boosts || spaceID != self.spaceID else { return }
        if self.spaceID != spaceID {
            cancelPendingScript()
            executedScriptKey = nil
        }
        self.spaceID = spaceID
        self.boosts = boosts
        refresh()
    }

    /// Follows what Focus hides on each site now.
    func followFocus(_ styles: [String: String]) {
        guard styles != focusStyles else { return }
        focusStyles = styles
        refresh()
    }

    // MARK: - Actions - Editing

    /// Starts editing the page's site's Boost, or a new one that changes
    /// nothing yet.
    func beginEditing() {
        guard let site, document != nil else { return }
        if draft?.site != site { draft = boosts?.boost(forSite: site) ?? SiteBoost(blankFor: site) }
        isEditing = true
        refresh()
    }

    /// Stops editing, keeping what the person changed.
    func endEditing() {
        stopHiding()
        flush()
        isEditing = false
        draft = nil
        refresh()
    }

    /// Changes the Boost being edited, shows it on the page at once and has
    /// the Space keep it once the person pauses.
    func change(_ edit: (inout SiteBoost) -> Void) {
        guard var boost = draft else { return }
        edit(&boost)
        guard boost != draft else { return }
        draft = boost
        refresh()
        pendingSave?.cancel()
        pendingSave = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.saveDelay)
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    /// Turns the site's Boost on or off, now.
    func setEnabled(_ isEnabled: Bool) {
        if draft != nil {
            change { $0.isEnabled = isEnabled }
            flush()
        } else if var boost = kept {
            boost.isEnabled = isEnabled
            save(boost)
        }
    }

    /// Shows an element the person hid again.
    func showHidden(_ selector: String) {
        change { $0.hiddenSelectors.removeAll { $0 == selector } }
        flush()
    }

    /// Forgets the site's Boost and stops editing it.
    func removeBoost() {
        guard let site = draft?.site ?? site else { return }
        cancelPendingScript()
        stopHiding()
        pendingSave?.cancel()
        pendingSave = nil
        draft = nil
        isEditing = false
        isShowingScriptApproval = false
        executedScriptKey = nil
        if let spaceID { approvalStore.revoke(spaceID: spaceID, site: site) }
        remove(site)
        refresh()
    }

    /// Has the Space keep the Boost being edited now, unless it is a new one
    /// that changes nothing.
    private func flush() {
        pendingSave?.cancel()
        pendingSave = nil
        guard let draft, draft.changesPages || boosts?.boost(forSite: draft.site) != nil,
            draft != boosts?.boost(forSite: draft.site)
        else { return }
        save(draft)
    }

    // MARK: - Actions - Custom JavaScript

    /// Opens the inspection sheet for the current site's custom JavaScript.
    func presentScriptApproval() {
        guard shown?.hasCustomScript == true else { return }
        isShowingScriptApproval = true
    }

    /// Hides the warning banner for the current unapproved script revision.
    func dismissUnapprovedScriptBanner() {
        dismissedBannerScriptKey = currentScriptKey
    }

    /// Explicitly allows the inspected script hash on this Mac and runs it
    /// immediately if its Boost is enabled.
    func approveCurrentScript() {
        guard let spaceID, let boost = shown, boost.hasCustomScript else { return }
        approvalStore.approve(spaceID: spaceID, site: boost.site, script: boost.customJs)
        dismissedBannerScriptKey = nil
        isShowingScriptApproval = false
        if draft != nil { flush() }
        refresh()
    }

    /// Revokes local execution approval for the current site's script.
    func revokeCurrentScriptApproval() {
        guard let spaceID, let site = shown?.site ?? site else { return }
        cancelPendingScript()
        approvalStore.revoke(spaceID: spaceID, site: site)
        executedScriptKey = nil
        isShowingScriptApproval = false
        refresh()
    }

    // MARK: - Actions - Hiding elements

    /// Starts or stops picking elements in the page to hide.
    func setHiding(_ isHiding: Bool) {
        guard isHiding != self.isHiding, !isHiding || (isEditing && document != nil) else { return }
        self.isHiding = isHiding
        run(BrowserBoostContentBridge.zapBody, ["on": isHiding, "color": Self.outlineColor])
    }

    private func stopHiding() {
        setHiding(false)
    }

    // MARK: - Actions - Documents

    /// The page's main document of `site` is ready for its CSS.
    func documentReady(site: String) {
        if let previousSite = documentSite, previousSite != site {
            isShowingScriptApproval = false
        }
        if documentSite != site, isEditing, let draft, draft.site != site {
            flush()
            self.draft = boosts?.boost(forSite: site) ?? SiteBoost(blankFor: site)
        }
        documentSite = site
        cancelPendingScript()
        executedScriptKey = nil
        let css = styles[site] ?? ""
        if !css.isEmpty { run(BrowserBoostContentBridge.applyBody, ["site": site, "css": css]) }
        appliedCSS = css
        if isHiding { run(BrowserBoostContentBridge.zapBody, ["on": true, "color": Self.outlineColor]) }
        runApprovedCustomScriptIfNeeded(for: site)
    }

    /// The person hid the element `selector` names in the page's main
    /// document of `site`.
    func documentHid(_ selector: String, on site: String) {
        guard isHiding, draft?.site == site else { return }
        change { boost in
            if !boost.hiddenSelectors.contains(selector), boost.hiddenSelectors.count < SiteBoost.maximumHiddenSelectors
            {
                boost.hiddenSelectors.append(selector)
            }
        }
        flush()
    }

    /// The person stopped picking elements from inside the page.
    func documentStoppedHiding() {
        isHiding = false
    }

    // MARK: - Actions - Styles

    /// The CSS each site's pages wear: what the Space keeps, with the Boost
    /// being edited in place of its site's, then what Focus hides there.
    private var styles: [String: String] {
        var styles = boosts?.stylesheets ?? [:]
        if let draft {
            let css = draft.isEnabled ? draft.stylesheet : ""
            styles[draft.site] = css.isEmpty ? nil : css
        }
        for (site, css) in focusStyles {
            styles[site] = [styles[site], css].compactMap { $0 }.joined(separator: "\n")
        }
        return styles
    }

    /// Whether any enabled Boost in this Space holds approved custom JavaScript,
    /// so documents without CSS still keep the ready bridge installed.
    private var hasApprovedCustomScript: Bool {
        guard let spaceID else { return false }
        var activeBoosts = boosts?.sites ?? []
        if let draft {
            activeBoosts.removeAll { $0.site == draft.site }
            activeBoosts.append(draft)
        }
        return activeBoosts.contains { boost in
            boost.isEnabled && boost.hasCustomScript
                && approvalStore.isApproved(spaceID: spaceID, site: boost.site, script: boost.customJs)
        }
    }

    private func boostForRunning(on site: String) -> SiteBoost? {
        if let draft, draft.site == site { return draft }
        return boosts?.boost(forSite: site)
    }

    /// Prepares the page's later documents for the CSS each site wears, puts
    /// its site's CSS on the document it shows now, and runs approved custom
    /// JavaScript once per document load. Unapproved scripts never execute.
    private func refresh() {
        guard let document else { return }
        let styles = styles
        let keepsScript = isEditing || hasApprovedCustomScript
        if !hasPreparedDocument || styles != preparedStyles || keepsScript != preparedKeepsScript {
            document.prepare(styles: styles, keepsScript: keepsScript)
            hasPreparedDocument = true
            preparedStyles = styles
            preparedKeepsScript = keepsScript
        }
        guard let site else { return }
        let css = styles[site] ?? ""
        if css != appliedCSS {
            appliedCSS = css
            run(BrowserBoostContentBridge.applyBody, ["site": site, "css": css])
        }
        runApprovedCustomScriptIfNeeded(for: site)
    }

    private func runApprovedCustomScriptIfNeeded(for site: String) {
        guard let document, let spaceID, let boost = boostForRunning(on: site),
            boost.isEnabled, boost.hasCustomScript
        else {
            cancelPendingScript()
            executedScriptKey = nil
            return
        }
        let key = BrowserBoostScriptApprovalStore.Key(
            spaceID: spaceID, site: boost.site, script: boost.customJs)
        guard approvalStore.isApproved(key) else {
            cancelPendingScript()
            executedScriptKey = nil
            return
        }
        guard executedScriptKey != key else { return }
        cancelPendingScript()
        executedScriptKey = key
        let source = boost.customJs
        pendingScriptTask = Task { @MainActor [weak self] in
            guard !Task.isCancelled, let self,
                self.document != nil,
                self.site == site,
                self.executedScriptKey == key,
                self.approvalStore.isApproved(key),
                let active = self.boostForRunning(on: site),
                active.isEnabled, active.customJs == source
            else { return }
            await document.runCustomScript(source, forSite: site)
        }
    }

    private func cancelPendingScript() {
        pendingScriptTask?.cancel()
        pendingScriptTask = nil
    }

    private func run(_ body: String, _ arguments: [String: Any]) {
        guard let document else { return }
        Task { @MainActor in await document.run(body, arguments: arguments) }
    }

    /// Hears what a document's Boost script said.
    func receive(_ message: BrowserBoostPageMessage) {
        message.apply(to: self)
    }
}
