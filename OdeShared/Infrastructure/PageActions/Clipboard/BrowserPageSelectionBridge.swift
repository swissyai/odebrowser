import Foundation

/// Observes main-frame text selection changes and extracts the current
/// highlighted quote with surrounding context for `#:~:text=` link sharing.
@MainActor
enum BrowserPageSelectionBridge {
    // MARK: - Types

    struct Snapshot: Equatable, Sendable {
        let hasSelection: Bool
        let selection: BrowserTextFragmentSelection?
    }

    // MARK: - Static Variables

    static let messageHandlerName = "odePageSelection"

    static let script = BrowserContentScript(
        source: source,
        handlerName: messageHandlerName,
        mainFrameOnly: true
    )

    static let source = #"""
        (() => {
          "use strict";
          if (globalThis.__odePageSelectionBridge) return;
          globalThis.__odePageSelectionBridge = true;

          const extract = () => {
            const selection = globalThis.getSelection?.();
            if (!selection || selection.rangeCount === 0 || selection.isCollapsed) {
              return null;
            }
            let raw = selection.toString();
            const trimmed = raw.trim();
            if (!trimmed || trimmed.length > 4096) return null;

            let precedingText = null;
            let followingText = null;
            try {
              const range = selection.getRangeAt(0);
              const root = document.body || document.documentElement;
              if (root) {
                const beforeRange = document.createRange();
                beforeRange.setStart(root, 0);
                beforeRange.setEnd(range.startContainer, range.startOffset);
                const beforeAll = beforeRange.toString();
                precedingText = beforeAll.slice(Math.max(0, beforeAll.length - 256));

                const afterRange = document.createRange();
                afterRange.setStart(range.endContainer, range.endOffset);
                afterRange.setEnd(root, root.childNodes.length);
                const afterAll = afterRange.toString();
                followingText = afterAll.slice(0, 256);
              }
            } catch (_) {}

            let expandedText = raw;
            if (precedingText && /^[\p{L}\p{N}]/u.test(expandedText)) {
              const lead = precedingText.match(/[\p{L}\p{N}]+$/u);
              if (lead) {
                expandedText = lead[0] + expandedText;
                precedingText = precedingText.slice(0, precedingText.length - lead[0].length);
              }
            }
            if (followingText && /[\p{L}\p{N}]$/u.test(expandedText)) {
              const trail = followingText.match(/^[\p{L}\p{N}]+/u);
              if (trail) {
                expandedText = expandedText + trail[0];
                followingText = followingText.slice(trail[0].length);
              }
            }

            let prefix = null;
            let suffix = null;
            try {
              const bodyText = (document.body?.innerText || "").replace(/\s+/g, " ").trim().toLowerCase();
              const normalized = expandedText.replace(/\s+/g, " ").trim().toLowerCase();
              if (bodyText && normalized) {
                const firstIdx = bodyText.indexOf(normalized);
                if (firstIdx !== -1 && bodyText.indexOf(normalized, firstIdx + normalized.length) !== -1) {
                  const preWords = (precedingText || "").replace(/\s+/g, " ").trim().split(" ").filter(Boolean);
                  const postWords = (followingText || "").replace(/\s+/g, " ").trim().split(" ").filter(Boolean);
                  for (let count = 1; count <= Math.min(5, preWords.length); count++) {
                    const candidate = preWords.slice(-count).join(" ");
                    const probe = candidate.toLowerCase() + " " + normalized;
                    prefix = candidate;
                    const idx = bodyText.indexOf(probe);
                    if (idx !== -1 && bodyText.indexOf(probe, idx + probe.length) === -1) {
                      break;
                    }
                  }
                  const prefixLead = prefix ? (prefix.toLowerCase() + " ") : "";
                  const currentProbe = prefixLead + normalized;
                  const currentIdx = bodyText.indexOf(currentProbe);
                  if (currentIdx !== -1 && bodyText.indexOf(currentProbe, currentIdx + currentProbe.length) !== -1) {
                    for (let count = 1; count <= Math.min(5, postWords.length); count++) {
                      const candidate = postWords.slice(0, count).join(" ");
                      const probe = currentProbe + " " + candidate.toLowerCase();
                      suffix = candidate;
                      const idx = bodyText.indexOf(probe);
                      if (idx !== -1 && bodyText.indexOf(probe, idx + probe.length) === -1) {
                        break;
                      }
                    }
                  }
                }
              }
            } catch (_) {}

            return {
              text: expandedText,
              prefix,
              suffix,
              precedingText,
              followingText
            };
          };

          globalThis.__odeExtractSelection = extract;

          let lastState = "";
          let timer = null;
          const post = () => {
            timer = null;
            const info = extract();
            const hasSelection = info !== null;
            const signature = hasSelection ? "1:" + info.text : "0";
            if (signature === lastState) return;
            lastState = signature;
            try {
              globalThis.webkit.messageHandlers.odePageSelection.postMessage({
                hasSelection,
                text: info?.text ?? null,
                prefix: info?.prefix ?? null,
                suffix: info?.suffix ?? null,
                precedingText: info?.precedingText ?? null,
                followingText: info?.followingText ?? null
              });
            } catch (_) {}
          };

          document.addEventListener("selectionchange", () => {
            if (timer !== null) clearTimeout(timer);
            timer = setTimeout(post, 120);
          }, { capture: true, passive: true });
          globalThis.addEventListener("pagehide", () => {
            if (timer !== null) {
              clearTimeout(timer);
              timer = null;
            }
            if (lastState !== "0") {
              lastState = "0";
              try {
                globalThis.webkit.messageHandlers.odePageSelection.postMessage({ hasSelection: false });
              } catch (_) {}
            }
          }, { capture: true, passive: true });
        })();
        """#

    /// Evaluates the current main-frame DOM selection on demand, even if the
    /// listener debounce hasn't fired yet.
    static let extractSelectionScript = #"""
        if (typeof globalThis.__odeExtractSelection === "function") {
          return globalThis.__odeExtractSelection();
        }
        const selection = globalThis.getSelection?.();
        if (!selection || selection.rangeCount === 0 || selection.isCollapsed) {
          return null;
        }
        const raw = selection.toString();
        const trimmed = raw.trim();
        if (!trimmed || trimmed.length > 4096) return null;
        return { text: raw, prefix: null, suffix: null, precedingText: null, followingText: null };
        """#

    // MARK: - Actions - Decoding

    static func decode(_ body: Any?) -> Snapshot {
        guard let dictionary = body as? [String: Any] else {
            return Snapshot(hasSelection: false, selection: nil)
        }
        let hasSelection = (dictionary["hasSelection"] as? Bool) ?? (dictionary["text"] is String)
        guard hasSelection, let selection = decodeSelection(dictionary) else {
            return Snapshot(hasSelection: false, selection: nil)
        }
        return Snapshot(hasSelection: true, selection: selection)
    }

    static func decodeSelection(_ body: Any?) -> BrowserTextFragmentSelection? {
        guard let dictionary = body as? [String: Any],
            let text = dictionary["text"] as? String,
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        return BrowserTextFragmentSelection(
            text: text,
            prefix: dictionary["prefix"] as? String,
            suffix: dictionary["suffix"] as? String,
            precedingText: dictionary["precedingText"] as? String,
            followingText: dictionary["followingText"] as? String
        )
    }
}
