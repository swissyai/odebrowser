import Foundation

// MARK: - Types

/// How a Find and Replace pass acts on editable controls in the page.
struct BrowserFindReplaceMode: Hashable, Sendable {
    // MARK: - Static Variables

    static let next = BrowserFindReplaceMode(name: "next")
    static let all = BrowserFindReplaceMode(name: "all")

    static let allModes: [BrowserFindReplaceMode] = [next, all]

    // MARK: - Variables

    let name: String
}

/// The result of running Find and Replace in the page's editable controls.
struct BrowserFindReplaceOutcome: Equatable, Sendable {
    let replacedCount: Int
    let remainingEditableMatches: Int

    var isFailure: Bool { replacedCount == 0 }

    var statusLabel: String {
        replacedCount == 0
            ? String(localized: "No editable match")
            : String(localized: "\(replacedCount) replaced")
    }
}

/// Engine-neutral DOM script for finding and replacing text inside visible
/// `<input>`, `<textarea>`, and `[contenteditable]` elements.
enum BrowserFindAndReplaceScript {
    // MARK: - Static Variables

    static let source = #"""
        if (!query || typeof query !== "string") {
          return { replacedCount: 0, remainingEditableMatches: 0 };
        }
        const replaceText = typeof replacement === "string" ? replacement : "";
        const isAll = mode === "all";
        const isCaseSensitive = Boolean(caseSensitive);
        const textInputTypes = new Set(["", "text", "search", "url", "tel", "email"]);

        const isVisible = (el) => {
          if (!el || !el.isConnected) return false;
          if (el.hidden || el.disabled || el.readOnly) return false;
          if (el.getAttribute?.("aria-disabled") === "true") return false;
          if (el.closest?.("[hidden], [inert]")) return false;
          const style = globalThis.getComputedStyle?.(el);
          if (style && (style.display === "none" || style.visibility === "hidden")) return false;
          return el.getClientRects().length > 0;
        };

        const isEditableTarget = (el) => {
          if (el instanceof HTMLInputElement) {
            const type = (el.type || "").toLowerCase();
            return textInputTypes.has(type) && isVisible(el);
          }
          if (el instanceof HTMLTextAreaElement) {
            return isVisible(el);
          }
          if (el instanceof HTMLElement && el.isContentEditable) {
            if (el.parentElement && el.parentElement.isContentEditable) return false;
            return isVisible(el);
          }
          return false;
        };

        const collectTargets = (root, out) => {
          if (!root) return;
          if (root instanceof Element) {
            if (isEditableTarget(root)) {
              out.push(root);
              if (root instanceof HTMLElement && root.isContentEditable) return;
            }
            if (root.shadowRoot) {
              collectTargets(root.shadowRoot, out);
            }
          }
          const children = root.children || [];
          for (let i = 0; i < children.length; i++) {
            collectTargets(children[i], out);
          }
        };

        const findMatches = (text, needle) => {
          const haystack = isCaseSensitive ? text : text.toLowerCase();
          const target = isCaseSensitive ? needle : needle.toLowerCase();
          const matches = [];
          if (!target) return matches;
          let index = 0;
          while (index <= haystack.length - target.length) {
            const found = haystack.indexOf(target, index);
            if (found === -1) break;
            matches.push({ start: found, end: found + needle.length });
            index = found + Math.max(1, needle.length);
          }
          return matches;
        };

        const dispatchInputAndChange = (el, dispatchedInput) => {
          if (!dispatchedInput) {
            el.dispatchEvent(new InputEvent("input", {
              bubbles: true,
              composed: true,
              cancelable: false,
              inputType: "insertReplacementText",
              data: replaceText
            }));
          }
          el.dispatchEvent(new Event("change", { bubbles: true, composed: true }));
        };

        const setInputValue = (el, nextValue, caretPosition) => {
          const proto = el instanceof HTMLTextAreaElement
            ? HTMLTextAreaElement.prototype
            : HTMLInputElement.prototype;
          const descriptor = Object.getOwnPropertyDescriptor(proto, "value");
          if (descriptor && typeof descriptor.set === "function") {
            descriptor.set.call(el, nextValue);
          } else {
            el.value = nextValue;
          }
          try {
            el.setSelectionRange(caretPosition, caretPosition);
          } catch (_) {}
          dispatchInputAndChange(el, false);
        };

        const textSegments = (el) => {
          const segments = [];
          let fullText = "";
          const walker = document.createTreeWalker(el, NodeFilter.SHOW_TEXT, {
            acceptNode: (node) => {
              const parent = node.parentElement;
              if (parent && !parent.isContentEditable) return NodeFilter.FILTER_REJECT;
              return NodeFilter.FILTER_ACCEPT;
            }
          });
          let node = walker.nextNode();
          while (node) {
            const len = node.nodeValue ? node.nodeValue.length : 0;
            segments.push({ node, start: fullText.length, end: fullText.length + len });
            fullText += node.nodeValue || "";
            node = walker.nextNode();
          }
          return { segments, fullText };
        };

        const resolvePosition = (segments, offset) => {
          for (let i = 0; i < segments.length; i++) {
            const seg = segments[i];
            if (offset <= seg.end) {
              return { node: seg.node, offset: Math.max(0, offset - seg.start) };
            }
          }
          const last = segments[segments.length - 1];
          return last ? { node: last.node, offset: last.end - last.start } : null;
        };

        const replaceContentEditableSpan = (el, start, end) => {
          const { segments } = textSegments(el);
          const startPos = resolvePosition(segments, start);
          const endPos = resolvePosition(segments, end);
          if (!startPos || !endPos) return false;
          const range = document.createRange();
          range.setStart(startPos.node, startPos.offset);
          range.setEnd(endPos.node, endPos.offset);
          const textBefore = el.textContent || "";
          let usedExecCommand = false;
          if (document.hasFocus() && el.contains(document.activeElement)) {
            const selection = globalThis.getSelection?.();
            if (selection) {
              selection.removeAllRanges();
              selection.addRange(range);
              usedExecCommand = Boolean(document.execCommand?.("insertText", false, replaceText));
            }
          }
          const expectedLength = textBefore.length - (end - start) + replaceText.length;
          if (!usedExecCommand || (el.textContent || "").length !== expectedLength) {
            range.deleteContents();
            const inserted = document.createTextNode(replaceText);
            range.insertNode(inserted);
            const afterRange = document.createRange();
            afterRange.setStartAfter(inserted);
            afterRange.collapse(true);
            if (document.hasFocus() && el.contains(document.activeElement)) {
              const selection = globalThis.getSelection?.();
              selection?.removeAllRanges();
              selection?.addRange(afterRange);
            }
            dispatchInputAndChange(el, false);
          } else {
            dispatchInputAndChange(el, true);
          }
          return true;
        };

        const readTargetText = (el) => {
          if (el instanceof HTMLInputElement || el instanceof HTMLTextAreaElement) {
            return el.value || "";
          }
          return textSegments(el).fullText;
        };

        const replaceAllInTarget = (el) => {
          const current = readTargetText(el);
          const matches = findMatches(current, query);
          if (matches.length === 0) return 0;
          if (el instanceof HTMLInputElement || el instanceof HTMLTextAreaElement) {
            let result = "";
            let cursor = 0;
            for (const match of matches) {
              result += current.slice(cursor, match.start) + replaceText;
              cursor = match.end;
            }
            result += current.slice(cursor);
            const lastMatch = matches[matches.length - 1];
            const caret = lastMatch.start - (matches.length - 1) * (query.length - replaceText.length) + replaceText.length;
            setInputValue(el, result, Math.max(0, caret));
            return matches.length;
          }
          for (let i = matches.length - 1; i >= 0; i--) {
            replaceContentEditableSpan(el, matches[i].start, matches[i].end);
          }
          return matches.length;
        };

        const replaceSingleInTarget = (el, match) => {
          if (el instanceof HTMLInputElement || el instanceof HTMLTextAreaElement) {
            const current = el.value || "";
            const nextValue = current.slice(0, match.start) + replaceText + current.slice(match.end);
            setInputValue(el, nextValue, match.start + replaceText.length);
            return true;
          }
          return replaceContentEditableSpan(el, match.start, match.end);
        };

        const targets = [];
        collectTargets(document.body || document.documentElement, targets);
        if (targets.length === 0) {
          return { replacedCount: 0, remainingEditableMatches: 0 };
        }

        let replacedCount = 0;
        if (isAll) {
          for (const target of targets) {
            replacedCount += replaceAllInTarget(target);
          }
          globalThis.__odeFindReplaceCursor = null;
        } else {
          const cursor = globalThis.__odeFindReplaceCursor;
          let startIndex = 0;
          let minOffset = 0;
          if (cursor && cursor.element && targets.includes(cursor.element)) {
            startIndex = targets.indexOf(cursor.element);
            minOffset = cursor.offset || 0;
          } else if (document.activeElement && targets.includes(document.activeElement)) {
            startIndex = targets.indexOf(document.activeElement);
            minOffset = 0;
          }
          for (let step = 0; step < targets.length; step++) {
            const idx = (startIndex + step) % targets.length;
            const target = targets[idx];
            const text = readTargetText(target);
            const matches = findMatches(text, query);
            const threshold = step === 0 ? minOffset : 0;
            const candidate = matches.find((m) => m.start >= threshold);
            if (candidate && replaceSingleInTarget(target, candidate)) {
              replacedCount = 1;
              globalThis.__odeFindReplaceCursor = {
                element: target,
                offset: candidate.start + replaceText.length
              };
              break;
            }
          }
          if (replacedCount === 0 && minOffset > 0) {
            const target = targets[startIndex];
            const matches = findMatches(readTargetText(target), query);
            if (matches.length > 0 && replaceSingleInTarget(target, matches[0])) {
              replacedCount = 1;
              globalThis.__odeFindReplaceCursor = {
                element: target,
                offset: matches[0].start + replaceText.length
              };
            }
          }
        }

        let remainingEditableMatches = (() => {
          const activeCursor = !isAll && replacedCount > 0 ? globalThis.__odeFindReplaceCursor : null;
          if (activeCursor && activeCursor.element) {
            const cursorIdx = targets.indexOf(activeCursor.element);
            if (cursorIdx !== -1) {
              let count = 0;
              for (let i = cursorIdx; i < targets.length; i++) {
                const matches = findMatches(readTargetText(targets[i]), query);
                if (i === cursorIdx) {
                  count += matches.filter((m) => m.start >= activeCursor.offset).length;
                } else {
                  count += matches.length;
                }
              }
              return count;
            }
          }
          let count = 0;
          for (const target of targets) {
            count += findMatches(readTargetText(target), query).length;
          }
          return count;
        })();
        return { replacedCount, remainingEditableMatches };
        """#

    // MARK: - Actions - Decoding

    static func decodeOutcome(_ raw: Any?) -> BrowserFindReplaceOutcome {
        guard let dictionary = raw as? [String: Any] else {
            return BrowserFindReplaceOutcome(replacedCount: 0, remainingEditableMatches: 0)
        }
        let replaced = (dictionary["replacedCount"] as? NSNumber)?.intValue ?? 0
        let remaining = (dictionary["remainingEditableMatches"] as? NSNumber)?.intValue ?? 0
        return BrowserFindReplaceOutcome(replacedCount: max(0, replaced), remainingEditableMatches: max(0, remaining))
    }
}
