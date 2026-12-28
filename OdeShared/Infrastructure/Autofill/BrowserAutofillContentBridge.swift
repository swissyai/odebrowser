import Foundation

/// The address and payment card autofill content bridge every engine's pages
/// run in an isolated world. Never reads or reports field values; posts only
/// redacted focus metadata and fills only the targeted form in its own frame.
@MainActor
enum BrowserAutofillContentBridge {
    // MARK: - Static Variables

    static let messageHandlerName = "crestAutofill"

    #if DEBUG
        private static let testingMethods = #"""
                ,
                focusForTesting(selector) {
                  const element = document.querySelector(selector);
                  if (!element) return false;
                  return reportFocus(element, true);
                }
            """#
    #else
        private static let testingMethods = ""
    #endif

    // MARK: - Actions - Source

    static func source(addressesEnabled: Bool, paymentCardsEnabled: Bool) -> String {
        scriptTemplate
            .replacingOccurrences(of: "__CREST_AUTOFILL_ADDRESSES__", with: addressesEnabled ? "true" : "false")
            .replacingOccurrences(of: "__CREST_AUTOFILL_CARDS__", with: paymentCardsEnabled ? "true" : "false")
            .replacingOccurrences(of: "__CREST_AUTOFILL_TESTING_METHODS__", with: testingMethods)
    }

    private static let scriptTemplate = #"""
        (() => {
          "use strict";
          if (globalThis.__crestAutofillBridge) return;

          const handler = webkit.messageHandlers.crestAutofill;
          const rootsByID = new Map();
          const idsByRoot = new WeakMap();
          let addressesEnabled = __CREST_AUTOFILL_ADDRESSES__;
          let paymentCardsEnabled = __CREST_AUTOFILL_CARDS__;
          let nextID = 1;
          let trackedField = null;
          let trackedFieldRect = null;
          let listeningGeometry = false;

          const addressTokens = new Set([
            "name", "given-name", "family-name", "street-address",
            "address-line1", "address-line2", "address-level2",
            "address-level1", "postal-code", "country", "country-name",
            "tel", "email"
          ]);

          const cardTokens = new Set([
            "cc-name", "cc-number", "cc-exp", "cc-exp-month", "cc-exp-year", "cc-csc"
          ]);

          const post = (body) => {
            try { handler.postMessage({ version: 1, ...body }); } catch (_) {}
          };

          const isFillableControl = (element) => {
            if (element instanceof HTMLInputElement) {
              const type = (element.type || "text").toLowerCase();
              if (["hidden", "password", "submit", "button", "reset", "file", "checkbox", "radio", "image"].includes(type)) {
                return false;
              }
              return !element.disabled && !element.readOnly;
            }
            if (element instanceof HTMLSelectElement || element instanceof HTMLTextAreaElement) {
              return !element.disabled && !element.readOnly;
            }
            return false;
          };

          const isVisible = (element) => {
            if (!isFillableControl(element)) return false;
            const style = getComputedStyle(element);
            if (style.display === "none" || style.visibility === "hidden" || Number(style.opacity) === 0) return false;
            const rect = element.getBoundingClientRect();
            return rect.width > 0 && rect.height > 0;
          };

          const rectOf = (element) => {
            const rect = element.getBoundingClientRect();
            if (!(rect.width > 0) || !(rect.height > 0)) return null;
            const values = [rect.left, rect.top, rect.width, rect.height];
            if (!values.every(Number.isFinite)) return null;
            return { x: rect.left, y: rect.top, width: rect.width, height: rect.height };
          };

          const rectsDiffer = (left, right) => !left || !right
            || Math.abs(left.x - right.x) >= 0.5
            || Math.abs(left.y - right.y) >= 0.5
            || Math.abs(left.width - right.width) >= 0.5
            || Math.abs(left.height - right.height) >= 0.5;

          const autocompleteTokens = (element) => {
            const raw = (element.getAttribute("autocomplete") || "").toLowerCase().trim();
            if (!raw || raw === "off" || raw === "on") return [];
            return raw.split(/\s+/);
          };

          const hintString = (element) => {
            const parts = [
              element.getAttribute("name"),
              element.getAttribute("id"),
              element.getAttribute("placeholder"),
              element.getAttribute("aria-label")
            ];
            return parts.filter(Boolean).join(" ").toLowerCase();
          };

          const classifyCardToken = (element, tokens) => {
            for (const token of tokens) {
              if (cardTokens.has(token)) return token;
            }
            const hints = hintString(element);
            if (!hints) return null;
            if (/(?:card[\s_-]*number|cardnumber|cc[\s_-]*num(?:ber)?|ccnum|\bpan\b)/.test(hints)) return "cc-number";
            if (/(?:\bcvc\b|\bcvv\b|\bcsc\b|security[\s_-]*code|card[\s_-]*code)/.test(hints)) return "cc-csc";
            if (/(?:exp[\s_-]*month|expmonth|card[\s_-]*month)/.test(hints)) return "cc-exp-month";
            if (/(?:exp[\s_-]*year|expyear|card[\s_-]*year)/.test(hints)) return "cc-exp-year";
            if (/(?:exp[\s_-]*date|expdate|expiry|expiration|mm\s*\/\s*yy)/.test(hints)) return "cc-exp";
            if (/(?:cardholder|name[\s_-]*on[\s_-]*card|cc[\s_-]*name)/.test(hints)) return "cc-name";
            return null;
          };

          const classifyAddressToken = (element, tokens) => {
            for (const token of tokens) {
              if (addressTokens.has(token)) return token;
            }
            return null;
          };

          const classifyControl = (element) => {
            if (!isVisible(element)) return null;
            const tokens = autocompleteTokens(element);
            const cardToken = classifyCardToken(element, tokens);
            if (cardToken) return { kind: "payment_card", token: cardToken };
            const addressToken = classifyAddressToken(element, tokens);
            if (addressToken) return { kind: "address", token: addressToken };
            return null;
          };

          const rootFor = (element) => {
            if (element.form) return element.form;
            const semantic = element.closest("form, [role='form']");
            if (semantic) return semantic;
            const treeRoot = element.getRootNode();
            return treeRoot instanceof ShadowRoot ? treeRoot : (document.body || document.documentElement);
          };

          const idFor = (root) => {
            let id = idsByRoot.get(root);
            if (!id) {
              id = `autofill-form-${nextID++}`;
              idsByRoot.set(root, id);
              rootsByID.set(id, new WeakRef(root));
            }
            return id;
          };

          const controlsIn = (root) =>
            Array.from(root.querySelectorAll("input, select, textarea")).filter(isVisible);

          const isKindEnabled = (kind) =>
            kind === "payment_card" ? paymentCardsEnabled : (kind === "address" ? addressesEnabled : false);

          const syncGeometryListeners = () => {
            const needed = trackedField !== null;
            if (needed === listeningGeometry) return;
            listeningGeometry = needed;
            if (needed) {
              addEventListener("scroll", reportFieldGeometry, { capture: true, passive: true });
              addEventListener("resize", reportFieldGeometry, { passive: true });
            } else {
              removeEventListener("scroll", reportFieldGeometry, true);
              removeEventListener("resize", reportFieldGeometry);
            }
          };

          const reportFieldGeometry = () => {
            if (!trackedField) return;
            const control = trackedField.control.deref();
            if (!control || !control.isConnected || !isVisible(control)) {
              trackedField = null;
              trackedFieldRect = null;
              syncGeometryListeners();
              return;
            }
            const rect = rectOf(control);
            if (!rect || !rectsDiffer(rect, trackedFieldRect)) return;
            trackedFieldRect = rect;
            post({
              event: "fieldGeometry",
              trusted: false,
              formID: trackedField.formID,
              fieldRect: rect
            });
          };

          const reportFocus = (control, trusted) => {
            if (!trusted) return false;
            const classified = classifyControl(control);
            if (!classified || !isKindEnabled(classified.kind)) return false;
            const root = rootFor(control);
            if (!root) return false;
            const formID = idFor(root);
            const rect = rectOf(control);
            trackedField = rect ? { control: new WeakRef(control), formID } : null;
            trackedFieldRect = rect;
            syncGeometryListeners();
            post({
              event: "focus",
              trusted: true,
              kind: classified.kind,
              formID,
              fieldRect: rect || undefined
            });
            return true;
          };

          const setNativeValue = (control, value) => {
            if (!value) return false;
            if (control instanceof HTMLSelectElement) {
              return selectOption(control, value);
            }
            const proto = control instanceof HTMLTextAreaElement
              ? HTMLTextAreaElement.prototype
              : HTMLInputElement.prototype;
            const setter = Object.getOwnPropertyDescriptor(proto, "value")?.set;
            if (setter) setter.call(control, value); else control.value = value;
            control.dispatchEvent(new InputEvent("input", { bubbles: true, inputType: "insertReplacementText", data: null }));
            control.dispatchEvent(new Event("change", { bubbles: true }));
            return true;
          };

          const selectOption = (select, rawValue) => {
            const target = String(rawValue).trim().toLowerCase();
            if (!target) return false;
            const numericTarget = /^\d+$/.test(target) ? String(Number(target)) : null;
            const options = Array.from(select.options);
            const match = options.find((opt) => {
              const val = (opt.value || "").trim().toLowerCase();
              const text = (opt.text || "").trim().toLowerCase();
              if (val === target || text === target) return true;
              if (numericTarget) {
                const valNum = /^\d+$/.test(val) ? String(Number(val)) : null;
                if (valNum === numericTarget) return true;
                if (numericTarget.length === 4 && val === numericTarget.slice(-2)) return true;
                if (numericTarget.length === 2 && val.length === 4 && val.endsWith(numericTarget)) return true;
              }
              return false;
            }) || options.find((opt) => (opt.text || "").trim().toLowerCase().includes(target));
            if (!match) return false;
            select.value = match.value;
            select.dispatchEvent(new Event("input", { bubbles: true }));
            select.dispatchEvent(new Event("change", { bubbles: true }));
            return true;
          };

          const formatCombinedExpiry = (control, month2, year2, year4) => {
            const maxLen = control instanceof HTMLInputElement ? control.maxLength : -1;
            const placeholder = (control.getAttribute("placeholder") || "").toLowerCase();
            if (placeholder.includes("yyyy") || maxLen === 7) {
              return `${month2}/${year4}`;
            }
            if (maxLen === 4) {
              return `${month2}${year2}`;
            }
            return `${month2}/${year2}`;
          };

          const formatYearValue = (control, year2, year4) => {
            if (control instanceof HTMLSelectElement) {
              return selectOption(control, year4) ? null : year2;
            }
            const maxLen = control instanceof HTMLInputElement ? control.maxLength : -1;
            const placeholder = (control.getAttribute("placeholder") || "").toLowerCase();
            if (maxLen === 2 || (placeholder.includes("yy") && !placeholder.includes("yyyy"))) {
              return year2;
            }
            return year4;
          };

          const controlFromEvent = (event) => {
            const path = typeof event.composedPath === "function" ? event.composedPath() : [];
            return path.find((node) =>
              node instanceof HTMLInputElement || node instanceof HTMLSelectElement || node instanceof HTMLTextAreaElement
            ) || (
              event.target instanceof HTMLInputElement || event.target instanceof HTMLSelectElement || event.target instanceof HTMLTextAreaElement
                ? event.target
                : null
            );
          };

          globalThis.__crestAutofillBridge = Object.freeze({
            config() {
              return { addresses: addressesEnabled, paymentCards: paymentCardsEnabled };
            },
            setConfig(next) {
              if (!next || typeof next !== "object") return false;
              addressesEnabled = next.addresses === true;
              paymentCardsEnabled = next.paymentCards === true;
              if (!addressesEnabled && !paymentCardsEnabled) {
                trackedField = null;
                trackedFieldRect = null;
                syncGeometryListeners();
              }
              return true;
            },
            fillAddress(formID, payload) {
              if (!addressesEnabled || !payload || typeof payload !== "object") return false;
              const root = rootsByID.get(formID)?.deref();
              if (!root || !root.isConnected) {
                rootsByID.delete(formID);
                return false;
              }
              let filledAny = false;
              for (const control of controlsIn(root)) {
                const classified = classifyControl(control);
                if (!classified || classified.kind !== "address") continue;
                const value = payload[classified.token];
                if (typeof value === "string" && value.length > 0 && setNativeValue(control, value)) {
                  filledAny = true;
                }
              }
              return filledAny;
            },
            fillPaymentCard(formID, payload) {
              if (!paymentCardsEnabled || !payload || typeof payload !== "object") return false;
              const root = rootsByID.get(formID)?.deref();
              if (!root || !root.isConnected) {
                rootsByID.delete(formID);
                return false;
              }
              let filledAny = false;
              for (const control of controlsIn(root)) {
                const classified = classifyControl(control);
                if (!classified || classified.kind !== "payment_card") continue;
                const token = classified.token;
                if (token === "cc-name" && payload.cardholderName) {
                  if (setNativeValue(control, payload.cardholderName)) filledAny = true;
                } else if (token === "cc-number" && payload.cardNumber) {
                  if (setNativeValue(control, payload.cardNumber)) filledAny = true;
                } else if (token === "cc-csc" && payload.securityCode) {
                  if (setNativeValue(control, payload.securityCode)) filledAny = true;
                } else if (token === "cc-exp-month" && payload.expirationMonth) {
                  if (setNativeValue(control, payload.expirationMonth)) filledAny = true;
                } else if (token === "cc-exp-year" && payload.expirationYear4 && payload.expirationYear2) {
                  const yearVal = formatYearValue(control, payload.expirationYear2, payload.expirationYear4);
                  if (yearVal === null) {
                    filledAny = true;
                  } else if (setNativeValue(control, yearVal)) {
                    filledAny = true;
                  }
                } else if (token === "cc-exp" && payload.expirationMonth && payload.expirationYear2 && payload.expirationYear4) {
                  const combined = formatCombinedExpiry(control, payload.expirationMonth, payload.expirationYear2, payload.expirationYear4);
                  if (setNativeValue(control, combined)) filledAny = true;
                }
              }
              return filledAny;
            }
            __CREST_AUTOFILL_TESTING_METHODS__
          });

          document.addEventListener("focusin", (event) => {
            if (!event.isTrusted) return;
            if (!addressesEnabled && !paymentCardsEnabled) return;
            const control = controlFromEvent(event);
            if (!control) return;
            reportFocus(control, true);
          }, true);

          document.addEventListener("focusout", (event) => {
            if (!trackedField || trackedField.control.deref() !== event.target) return;
            if (event.relatedTarget instanceof Element) {
              trackedField = null;
              trackedFieldRect = null;
              syncGeometryListeners();
            }
          }, true);
        })();
        """#
}
