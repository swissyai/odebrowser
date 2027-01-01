import Foundation

/// Highlight link copying and editable-field Find and Replace actions routed
/// through whichever engine hosts the page.
extension BrowserPage {
    // MARK: - Variables

    var canCopyLinkToHighlight: Bool {
        guard let url = live.documentURL, let scheme = url.scheme?.lowercased() else { return false }
        return (scheme == "http" || scheme == "https") && url.host()?.isEmpty == false
    }

    // MARK: - Actions - Selection and highlights

    func receivePageSelectionMessage(_ body: Any, isMainFrame: Bool) {
        guard isMainFrame else { return }
        let snapshot = BrowserPageSelectionBridge.decode(body)
        hasTextSelection = snapshot.hasSelection
        lastSelectionSnapshot = snapshot.selection
    }

    func clearTextSelection() {
        hasTextSelection = false
        lastSelectionSnapshot = nil
    }

    /// Evaluates `body` in the page's main document across Chromium and WebKit.
    func evaluateMainFrameScript(
        _ body: String,
        arguments: [String: Any] = [:],
        inSelectionWorld: Bool = false
    ) async throws -> Any? {
        if let scripting = pageEngine.contentScripting {
            return try await scripting.callAsyncJavaScriptInMainFrame(body, arguments: arguments)
        }
        return try await evaluateWebKitMainFrameScript(
            body,
            arguments: arguments,
            inSelectionWorld: inSelectionWorld
        )
    }

    /// Extracts the current selection from the main document (falling back to
    /// `lastSelectionSnapshot` or `fallbackSelection`) and copies a clean
    /// `#:~:text=` link to the clipboard.
    @discardableResult
    func copyLinkToHighlight(fallbackSelection: String? = nil) async -> Bool {
        guard canCopyLinkToHighlight, let url = live.documentURL else {
            BrowserNoticeCenter.shared.post(.failure(String(localized: "Open a webpage to link to a highlight")))
            return false
        }
        let evaluated = try? await evaluateMainFrameScript(
            BrowserPageSelectionBridge.extractSelectionScript,
            inSelectionWorld: true
        )
        let selection =
            BrowserPageSelectionBridge.decodeSelection(evaluated)
            ?? lastSelectionSnapshot
            ?? fallbackSelection.flatMap { text -> BrowserTextFragmentSelection? in
                guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
                return BrowserTextFragmentSelection(text: text)
            }
        guard let selection else {
            BrowserNoticeCenter.shared.post(.failure(String(localized: "Select text on the page first")))
            return false
        }
        guard let outcome = BrowserPageLinkClipboard.copyHighlightLink(url: url, selection: selection) else {
            BrowserNoticeCenter.shared.post(.failure(String(localized: "Could not build a link for that selection")))
            return false
        }
        BrowserNoticeCenter.shared.post(.highlightLinkCopied(removedTrackers: outcome.removedParameterCount))
        return true
    }

    // MARK: - Actions - Semantic Recall Indexing

    /// Indexes visible page headings and lead description into the Space's
    /// encrypted on-device semantic index on finished HTTP(S) navigations.
    /// Strictly skips private browsing, practice sessions, locked Spaces, and
    /// form/input elements.
    func indexRichSnippetIfAllowed() {
        guard !isPrivateBrowsing, !corePage.isPractice,
            let url = live.documentURL,
            let normalizedURL = BrowserSemanticIndexStore.normalizedURLKey(url.absoluteString)
        else { return }
        guard !isSpaceLockedForSemanticIndexing() else { return }
        let expectedURL = url.absoluteString
        let pageTitle = live.title ?? ""
        let targetProfileID = profileID
        Task(priority: .utility) { @MainActor [weak self] in
            guard let self, !self.isPrivateBrowsing, self.live.documentURL?.absoluteString == expectedURL,
                !self.isSpaceLockedForSemanticIndexing()
            else { return }
            let raw = try? await self.evaluateMainFrameScript(BrowserPageExtraction.richSnippetScript)
            let snippet = BrowserPageExtraction.decodeRichSnippet(raw) ?? ""
            guard self.live.documentURL?.absoluteString == expectedURL,
                !self.isSpaceLockedForSemanticIndexing()
            else { return }
            await BrowserSemanticIndexStore.shared.indexPageSnippet(
                url: normalizedURL,
                title: self.live.title ?? pageTitle,
                snippet: snippet,
                for: targetProfileID,
                isPrivate: false,
                isLocked: false)
        }
    }

    private func isSpaceLockedForSemanticIndexing() -> Bool {
        let state = downloadCenter.core.state
        for workspace in state.workspaces.values {
            guard let space = workspace.spaces.model(spaceID) else { continue }
            guard space.settings.requiresAuthentication else { return false }
            let assignment = BrowserSpaceRuntimeAssignment(space: space)
            return state.spaceAccess[assignment]?.isUnlocked != true
        }
        return false
    }

    // MARK: - Actions - Find and Replace

    func presentFindAndReplace() {
        findSession.presentReplace(hasLoadedPage: live.url != nil)
    }

    func toggleFindReplace() {
        findSession.toggleReplace()
    }

    func setFindReplacement(_ text: String) {
        findSession.setReplacement(text)
    }

    func replaceNextInPage() {
        performFindAndReplace(mode: .next)
    }

    func replaceAllInPage() {
        performFindAndReplace(mode: .all)
    }

    private func performFindAndReplace(mode: BrowserFindReplaceMode) {
        let query = findQuery
        guard live.url != nil, !query.isEmpty else { return }
        let replacement = findReplacement
        let expectedURL = live.url
        Task { @MainActor [weak self] in
            guard let self, self.live.url == expectedURL else { return }
            let raw = try? await self.evaluateMainFrameScript(
                BrowserFindAndReplaceScript.source,
                arguments: [
                    "query": query,
                    "replacement": replacement,
                    "mode": mode.name,
                    "caseSensitive": false,
                ]
            )
            guard self.live.url == expectedURL, self.findQuery == query else { return }
            let outcome = BrowserFindAndReplaceScript.decodeOutcome(raw)
            if outcome.replacedCount > 0 {
                self.find(query, direction: .forward)
            }
            self.findSession.recordReplace(outcome)
        }
    }
}
