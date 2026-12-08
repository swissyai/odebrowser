import Foundation
import WebKit

@MainActor
enum BrowserMediaSessionContentBridge {
    static let messageHandlerName = "crestMediaSession"
    static let contentWorld = WKContentWorld.page

    static func install(
        in userContentController: WKUserContentController,
        receive: @escaping @MainActor (WKScriptMessage) -> Void
    ) -> BrowserScriptMessageProxy {
        let proxy = BrowserScriptMessageProxy(receive: receive)
        userContentController.add(
            proxy,
            contentWorld: contentWorld,
            name: messageHandlerName
        )
        userContentController.addUserScript(
            WKUserScript(
                source: source,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true,
                in: contentWorld
            )
        )
        return proxy
    }

    static let source = #"""
        (() => {
          "use strict";
          if (globalThis.__crestMediaSessionBridge) return;
          const session = globalThis.navigator?.mediaSession;
          const messageHandler = globalThis.webkit?.messageHandlers?.crestMediaSession;
          if (!session || !messageHandler) return;

          let documentIdentifier = globalThis.crypto?.randomUUID?.()
            || `${Date.now()}-${Math.random()}`;
          const actionHandlers = new Map();
          const knownElements = new Set();
          let sequence = 0;
          let didObservePlayback = false;
          const qualifiedElements = new Map();
          const interacted = new WeakSet();
          // Media the person started or controlled since it loaded, with a
          // click, tap or key on it or its player.
          const engaged = new WeakSet();
          const observedElements = new WeakSet();
          const observedRoots = new WeakSet();
          let pageActive = true;
          let scheduled = false;
          let explicitPlaybackQualified = false;
          // What the page names waits a moment for the player it belongs to. A
          // site names its media for a preview too, as YouTube does for a
          // thumbnail the pointer rests on, and then plays that video muted.
          const holdMilliseconds = 2000;
          const sounded = new WeakSet();
          const previews = new WeakSet();
          let holdTimer = null;
          let previewed = null;
          let shown = { title: null, artist: null, album: null };
          let shownArtworkGeneration = 0;
          let shownArtworkDataURL = null;
          let lastPostedArtwork = undefined;
          let lastPostedState = null;
          \#(BrowserMediaPlayerPolicyScript.source)
          let artworkGeneration = 0;
          let artworkSource = null;
          let artworkDataURL = null;
          let artworkAbortController = null;

          const cleanText = value => {
            if (typeof value !== "string") return null;
            const trimmed = value.trim();
            return trimmed && trimmed.length <= 512 ? trimmed : null;
          };

          const selectedArtworkSource = () => {
            const artwork = session.metadata?.artwork;
            if (!Array.isArray(artwork)) return null;
            let selected = null;
            let selectedArea = -1;
            for (const item of artwork) {
              const source = item?.src;
              if (typeof source === "string" && source.length <=
                  \#(BrowserMediaSessionPageEventDecoder.maximumArtworkSourceCharacters)) {
                const match = /^(\d+)x(\d+)$/i.exec(item?.sizes || "");
                const area = match ? Number(match[1]) * Number(match[2]) : 0;
                if (!selected || area > selectedArea) {
                  selected = source;
                  selectedArea = area;
                }
              }
            }
            return selected;
          };

          const encodedArtworkBlob = (canvas, type, quality) =>
            new Promise(resolve => canvas.toBlob(resolve, type, quality));

          const artworkDataURLFromBlob = blob => new Promise(resolve => {
            const fileReader = new FileReader();
            fileReader.onerror = () => resolve(null);
            fileReader.onload = () => resolve(fileReader.result);
            fileReader.readAsDataURL(blob);
          });

          const boundedOversizeArtwork = async (sourceBlob, generation) => {
            let bitmap;
            try {
              bitmap = await createImageBitmap(sourceBlob);
            } catch (_) {
              return null;
            }
            if (generation !== artworkGeneration) {
              bitmap.close?.();
              return null;
            }
            const scale = Math.min(
              1,
              \#(BrowserMediaSessionPageEventDecoder.maximumOversizeArtworkPixelSize)
                / Math.max(bitmap.width, bitmap.height)
            );
            const canvas = document.createElement("canvas");
            canvas.width = Math.max(1, Math.round(bitmap.width * scale));
            canvas.height = Math.max(1, Math.round(bitmap.height * scale));
            const context = canvas.getContext("2d", { alpha: true });
            if (!context) {
              bitmap.close?.();
              return null;
            }
            context.drawImage(bitmap, 0, 0, canvas.width, canvas.height);
            bitmap.close?.();
            let encoded = await encodedArtworkBlob(
              canvas,
              sourceBlob.type === "image/jpeg" ? "image/jpeg" : "image/png",
              0.92
            );
            if (encoded?.size > \#(BrowserMediaSessionPageEventDecoder.maximumArtworkBytes)) {
              encoded = await encodedArtworkBlob(canvas, "image/jpeg", 0.86);
            }
            return encoded?.size <= \#(BrowserMediaSessionPageEventDecoder.maximumArtworkBytes)
              ? encoded : null;
          };

          const readBoundedArtwork = async (response, generation) => {
            const type = response.headers.get("content-type")?.split(";", 1)[0]?.toLowerCase();
            if (!["image/png", "image/jpeg", "image/webp"].includes(type)) return;
            const declaredLength = Number(response.headers.get("content-length"));
            if (Number.isFinite(declaredLength)
                && declaredLength > \#(BrowserMediaSessionPageEventDecoder.maximumArtworkInputBytes)) return;
            const reader = response.body?.getReader();
            if (!reader) return;
            const chunks = [];
            let total = 0;
            while (true) {
              const part = await reader.read();
              if (part.done) break;
              total += part.value.byteLength;
              if (total > \#(BrowserMediaSessionPageEventDecoder.maximumArtworkInputBytes)) {
                await reader.cancel();
                return;
              }
              chunks.push(part.value);
            }
            if (generation !== artworkGeneration) return;
            const sourceBlob = new Blob(chunks, { type });
            // Ordinary artwork crosses the bridge byte-for-byte. Rasterize only
            // when the original cannot fit the bounded native payload.
            const retainedBlob = sourceBlob.size
              <= \#(BrowserMediaSessionPageEventDecoder.maximumArtworkBytes)
              ? sourceBlob
              : await boundedOversizeArtwork(sourceBlob, generation);
            if (!retainedBlob || generation !== artworkGeneration) return;
            const dataURL = await artworkDataURLFromBlob(retainedBlob);
            if (generation !== artworkGeneration
                || typeof dataURL !== "string"
                || dataURL.length >
                    \#(BrowserMediaSessionPageEventDecoder.maximumArtworkDataURLCharacters)
                || !/^data:image\/(?:png|jpeg|webp);base64,/i.test(dataURL)) return;
            artworkDataURL = dataURL;
            if (generation === shownArtworkGeneration) shownArtworkDataURL = dataURL;
            post({});
          };

          const refreshArtwork = () => {
            const source = selectedArtworkSource();
            if (source === artworkSource) return;
            artworkSource = source;
            artworkDataURL = null;
            artworkGeneration += 1;
            artworkAbortController?.abort();
            artworkAbortController = null;
            if (!source) return;
            if (/^data:image\/(?:png|jpeg|webp);base64,/i.test(source)
                && source.length <=
                    \#(BrowserMediaSessionPageEventDecoder.maximumArtworkDataURLCharacters)) {
              artworkDataURL = source;
              return;
            }
            let url;
            try { url = new URL(source, globalThis.location.href); } catch (_) { return; }
            if (!["http:", "https:", "blob:", "data:"].includes(url.protocol)) return;
            const generation = artworkGeneration;
            artworkAbortController = new AbortController();
            fetch(url, {
              credentials: "same-origin",
              mode: "cors",
              signal: artworkAbortController.signal
            }).then(response => {
              if (!response.ok || generation !== artworkGeneration) return;
              return readBoundedArtwork(response, generation);
            }).catch(() => {});
          };

          const hasTransportHandlers = () => actionHandlers.has("play") && actionHandlers.has("pause");
          const hasExplicitAudioSession = () => hasTransportHandlers() && !!cleanText(session.metadata?.title);
          const mediaSource = element => element.currentSrc || element.src || "";
          const eligiblePlayer = element => {
            if (!element.isConnected || element.ended) return false;
            if (element instanceof HTMLVideoElement) {
              return element.readyState >= 2 && element.videoWidth > 0 && element.videoHeight > 0
                && !isDecorative(element) && hasPlayerControls(element, interacted.has(element));
            }
            return (!isDecorative(element) && hasPlayerControls(element, interacted.has(element)))
              || hasExplicitAudioSession();
          };
          const currentPlayers = () => {
            for (const element of knownElements) {
              if (!element.isConnected) {
                knownElements.delete(element);
                qualifiedElements.delete(element);
                continue;
              }
              if (previews.has(element)) {
                qualifiedElements.delete(element);
                continue;
              }
              const source = mediaSource(element);
              const prior = qualifiedElements.get(element);
              if (prior && (prior.source !== source || prior.stream !== element.srcObject)) {
                qualifiedElements.delete(element);
              }
              if (!eligiblePlayer(element)) {
                qualifiedElements.delete(element);
                continue;
              }
              // Video control eligibility is the same as PiP. Muted intentional
              // video remains valid; audio still needs audible playback to start.
              if (!element.paused && (element instanceof HTMLVideoElement || (!element.muted && element.volume > 0))) {
                qualifiedElements.set(element, { source, stream: element.srcObject });
              }
            }
            return Array.from(qualifiedElements.keys());
          };
          const hasExplicitNonElementPlayback = () => {
            if (didObservePlayback || knownElements.size > 0 || !hasExplicitAudioSession()) {
              explicitPlaybackQualified = false;
              return false;
            }
            if (session.playbackState === "playing") explicitPlaybackQualified = true;
            if (session.playbackState === "none") explicitPlaybackQualified = false;
            return explicitPlaybackQualified;
          };
          const isAudible = players => players.some(element =>
            !element.paused && !element.ended && !element.muted && element.volume > 0);
          // Where playback stands, for a progress line: the page's own
          // setPositionState when it gave one, else its playing element's.
          let explicitPosition = null;
          const finite = value => typeof value === "number" && Number.isFinite(value) ? value : null;
          const explicitElapsed = () => {
            const { elapsed, duration, speed, playing, at } = explicitPosition;
            const moved = playing ? (performance.now() - at) / 1000 * speed : 0;
            return Math.min(Math.max(elapsed + moved, 0), duration);
          };
          const rebaseExplicitPosition = playing => {
            if (!explicitPosition) return;
            explicitPosition = { ...explicitPosition, elapsed: explicitElapsed(), playing, at: performance.now() };
          };
          const position = players => {
            if (explicitPosition) {
              const { duration, speed, playing } = explicitPosition;
              return { elapsed: explicitElapsed(), duration, rate: playing ? speed : 0 };
            }
            const element = players.find(candidate => !candidate.paused) ?? players[0];
            const duration = finite(element?.duration);
            if (!element || duration === null || duration <= 0) return null;
            return { elapsed: Math.min(Math.max(finite(element.currentTime) ?? 0, 0), duration), duration,
              rate: element.paused || element.ended ? 0 : (finite(element.playbackRate) ?? 1) };
          };

          const show = () => {
            clearTimeout(holdTimer);
            holdTimer = null;
            previewed = null;
            const metadata = session.metadata;
            shown = {
              title: cleanText(metadata?.title),
              artist: cleanText(metadata?.artist),
              album: cleanText(metadata?.album)
            };
            shownArtworkGeneration = artworkGeneration;
            shownArtworkDataURL = artworkDataURL;
          };
          // No player claimed what the page named within the hold, as when the
          // page names the next song of a stream that plays on, so it shows.
          const hold = () => {
            previewed = null;
            if (holdTimer === null) {
              holdTimer = setTimeout(() => { show(); post({}); }, holdMilliseconds);
            }
          };
          const hasSound = media => !media.muted && media.volume > 0;
          // A player with sound shows what the page named for it. A video that
          // loads or starts without sound, never had any and was never used is a
          // preview: what the page named just before it is the preview's, until
          // the person gives that video sound or the page opens it in place.
          const claim = (media, type) => {
            if (hasSound(media)) {
              sounded.add(media);
              previews.delete(media);
              if (!media.paused && (holdTimer !== null || previewed === media)) show();
            } else if (holdTimer !== null && media instanceof HTMLVideoElement
                && ["loadedmetadata", "play", "playing"].includes(type)
                && !sounded.has(media) && !interacted.has(media)) {
              clearTimeout(holdTimer);
              holdTimer = null;
              previewed = media;
              previews.add(media);
            }
          };

          const positionsMatch = (nextPos, priorState) => {
            const priorPos = priorState.pos;
            if ((nextPos === null) !== (priorPos === null)) return false;
            if (!nextPos) return true;
            if (nextPos.duration !== priorPos.duration || nextPos.rate !== priorPos.rate) return false;
            if (nextPos.rate === 0) return Math.abs(nextPos.elapsed - priorPos.elapsed) < 0.05;
            const moved = Math.max(0, performance.now() - priorState.at) / 1000 * priorPos.rate;
            const expected = Math.min(Math.max(priorPos.elapsed + moved, 0), priorPos.duration);
            return Math.abs(nextPos.elapsed - expected) < 0.5;
          };

          const post = (extra, force = false) => {
            const players = currentPlayers();
            const explicit = hasExplicitNonElementPlayback();
            const active = pageActive && (players.length > 0 || explicit);
            const playbackState = players.length
              ? (players.some(element => !element.paused) ? "playing" : "paused")
              : (explicit ? session.playbackState : "none");
            const actions = new Set(actionHandlers.keys());
            if (players.length) { actions.add("play"); actions.add("pause"); }
            const actionsList = Array.from(actions).sort();
            const actionsKey = actionsList.join(",");
            const location = String(globalThis.location.href).slice(0, 4096);
            const audible = isAudible(players);
            const muted = players.length > 0 && players.every(element => element.muted);
            const pos = position(players);
            const kind = players.length === 0 ? null
              : ((players.find(element => !element.paused) ?? players[0]) instanceof HTMLVideoElement ? "video" : "audio");
            const isEngaged = players.some(element => !element.paused && engaged.has(element));
            const hasExtra = extra && Object.keys(extra).length > 0;
            const artworkUnchanged = !hasExtra && active && lastPostedArtwork !== undefined
              && shownArtworkDataURL === lastPostedArtwork;
            if (!force && !hasExtra && lastPostedState !== null
                && location === lastPostedState.location
                && active === lastPostedState.active
                && shown.title === lastPostedState.title
                && shown.artist === lastPostedState.artist
                && shown.album === lastPostedState.album
                && (artworkUnchanged || (shownArtworkDataURL === null && lastPostedArtwork === null))
                && playbackState === lastPostedState.playbackState
                && audible === lastPostedState.audible
                && muted === lastPostedState.muted
                && actionsKey === lastPostedState.actionsKey
                && kind === lastPostedState.kind
                && isEngaged === lastPostedState.engaged
                && positionsMatch(pos, lastPostedState)) {
              return;
            }
            const payload = {
              version: 1,
              documentIdentifier,
              sequence: ++sequence,
              location,
              invalidated: false,
              active,
              title: shown.title,
              artist: shown.artist,
              album: shown.album,
              playbackState,
              audible,
              muted,
              actions: actionsList,
              position: pos,
              kind,
              engaged: isEngaged,
              ...extra
            };
            if (artworkUnchanged) {
              payload.artworkUnchanged = true;
            } else {
              payload.artworkDataURL = shownArtworkDataURL;
            }
            try {
              messageHandler.postMessage(payload);
              if (payload.invalidated || !payload.active) {
                lastPostedArtwork = undefined;
              } else {
                lastPostedArtwork = shownArtworkDataURL;
              }
              lastPostedState = payload.invalidated ? null : {
                location, active, title: shown.title, artist: shown.artist, album: shown.album,
                playbackState, audible, muted, actionsKey, kind, engaged: isEngaged,
                pos, at: performance.now()
              };
            } catch (_) {}
          };

          const wrapProperty = property => {
            let owner = session;
            let descriptor;
            while (owner && !descriptor) {
              descriptor = Object.getOwnPropertyDescriptor(owner, property);
              owner = Object.getPrototypeOf(owner);
            }
            if (!descriptor?.get || !descriptor?.set) return;
            try {
              Object.defineProperty(session, property, {
                configurable: true,
                enumerable: descriptor.enumerable,
                get() { return descriptor.get.call(session); },
                set(value) {
                  if (property === "playbackState") rebaseExplicitPosition(value !== "paused");
                  descriptor.set.call(session, value);
                  queueMicrotask(() => {
                    if (property === "metadata") {
                      refreshArtwork();
                      hold();
                    }
                    post({});
                  });
                }
              });
            } catch (_) {}
          };

          const nativeSetActionHandler = session.setActionHandler;
          if (typeof nativeSetActionHandler === "function") {
            const observedSetActionHandler = new Proxy(nativeSetActionHandler, {
              apply(target, receiver, argumentsList) {
                const [action, handler] = argumentsList;
                const result = Reflect.apply(target, session, argumentsList);
                if (typeof action === "string") {
                  if (typeof handler === "function") actionHandlers.set(action, handler);
                  else actionHandlers.delete(action);
                  queueMicrotask(() => post({}));
                }
                return result;
              }
            });
            try {
              Object.defineProperty(session, "setActionHandler", {
                configurable: true,
                value: observedSetActionHandler
              });
            } catch (_) {}
          }

          const nativeSetPositionState = session.setPositionState;
          if (typeof nativeSetPositionState === "function") {
            try {
              Object.defineProperty(session, "setPositionState", {
                configurable: true,
                value: new Proxy(nativeSetPositionState, {
                  apply(target, receiver, argumentsList) {
                    const result = Reflect.apply(target, session, argumentsList);
                    const state = argumentsList[0];
                    const duration = finite(state?.duration);
                    explicitPosition = duration && duration > 0
                      ? { elapsed: Math.min(Math.max(finite(state.position) ?? 0, 0), duration), duration,
                          speed: finite(state.playbackRate) ?? 1, playing: session.playbackState !== "paused",
                          at: performance.now() }
                      : null;
                    queueMicrotask(() => post({}));
                    return result;
                  }
                })
              });
            } catch (_) {}
          }

          wrapProperty("metadata");
          wrapProperty("playbackState");

          const schedule = () => {
            if (scheduled) return;
            scheduled = true;
            setTimeout(() => { scheduled = false; post({}); }, 100);
          };
          const mediaEvents = ["play", "playing", "pause", "ended", "emptied", "volumechange", "loadedmetadata",
            "seeked", "ratechange", "durationchange"];
          const observeMedia = event => {
            const media = event.target;
            if (!(media instanceof HTMLMediaElement)) return;
            if (["play", "playing"].includes(event.type)) didObservePlayback = true;
            if (event.type === "emptied" || event.type === "ended") qualifiedElements.delete(media);
            if (event.type === "emptied") {
              sounded.delete(media);
              previews.delete(media);
              engaged.delete(media);
            }
            claim(media, event.type);
            if (knownElements.size < 32 || knownElements.has(media)) knownElements.add(media);
            post({}, event.type === "seeked");
          };
          const attributeObserverOptions = { subtree:true, attributes:true,
            attributeFilter:["controls", "src", "hidden", "inert", "aria-hidden", "role", "class", "style"] };
          const shadowHostTags = new Set([
            "ARTICLE", "ASIDE", "BLOCKQUOTE", "BODY", "DIV", "FOOTER",
            "H1", "H2", "H3", "H4", "H5", "H6", "HEADER", "MAIN", "NAV", "P", "SECTION", "SPAN"
          ]);
          const roots = new Set([document]);
          const pendingRoots = new Set();
          let discoveryTimer = null;
          let observesAttributes = false;
          let mutationObserverPaused = false;
          const pruneDisconnected = () => {
            for (const element of knownElements) {
              if (!element.isConnected) {
                knownElements.delete(element);
                qualifiedElements.delete(element);
              }
            }
          };
          const updateAttributeObservation = () => {
            let removedRoot = false;
            for (const root of roots) {
              if (root !== document && !root.host?.isConnected) { roots.delete(root); removedRoot = true; }
            }
            const needed = knownElements.size > 0 || qualifiedElements.size > 0;
            if (needed === observesAttributes && !removedRoot) return;
            observesAttributes = needed;
            attributeObserver.disconnect();
            if (!needed) return;
            for (const root of roots) attributeObserver.observe(root, attributeObserverOptions);
          };
          const registerMedia = element => {
            if (!(element instanceof HTMLMediaElement)) return false;
            let added = false;
            if (!knownElements.has(element)) {
              if (knownElements.size >= 32) pruneDisconnected();
              if (knownElements.size < 32) {
                knownElements.add(element);
                added = true;
              }
            }
            if (knownElements.has(element) && !observedElements.has(element)) {
              observedElements.add(element);
              for (const type of mediaEvents) element.addEventListener(type, observeMedia);
            }
            return added;
          };
          const attachShadowRoot = (shadow, scannedRoots) => {
            if (!shadow) return false;
            if (!observedRoots.has(shadow)) {
              observedRoots.add(shadow);
              roots.add(shadow);
              if (!mutationObserverPaused) mutationObserver.observe(shadow, { childList:true, subtree:true });
              if (observesAttributes) attributeObserver.observe(shadow, attributeObserverOptions);
            }
            if (!scannedRoots.has(shadow)) return discover(shadow, scannedRoots);
            return false;
          };
          const discover = (root, scannedRoots = new WeakSet()) => {
            if (!root || !root.querySelectorAll) return false;
            for (let ancestor = root; ancestor; ancestor = ancestor.parentNode) {
              if (scannedRoots.has(ancestor)) return false;
            }
            scannedRoots.add(root);
            let foundNewMedia = false;
            if (registerMedia(root)) foundNewMedia = true;
            if (root.shadowRoot && attachShadowRoot(root.shadowRoot, scannedRoots)) foundNewMedia = true;
            for (const media of root.querySelectorAll('audio, video')) {
              if (registerMedia(media)) foundNewMedia = true;
            }
            if (root.firstElementChild || root === document || root instanceof ShadowRoot) {
              const walker = document.createTreeWalker(root, NodeFilter.SHOW_ELEMENT);
              let visited = 0;
              let element = walker.nextNode();
              while (element) {
                if (++visited > 10000) break;
                const tag = element.tagName;
                if (element.shadowRoot && (shadowHostTags.has(tag) || tag.includes('-'))) {
                  if (attachShadowRoot(element.shadowRoot, scannedRoots)) foundNewMedia = true;
                }
                element = walker.nextNode();
              }
            }
            return foundNewMedia;
          };
          const controlSelector = 'button, [role="button"], input[type="range"], [role="slider"], progress';
          const isControlOrContainsControl = node =>
            node instanceof Element && (node.matches(controlSelector) || Boolean(node.querySelector(controlSelector)));
          const isKnownOrAncestor = node => {
            if (!node) return false;
            for (const media of knownElements) {
              if (media === node) return true;
              for (let parent = parentOf(media); parent; parent = parentOf(parent)) {
                if (parent === node) return true;
              }
            }
            return false;
          };
          const playerContainers = () => {
            const containers = new Set();
            for (const media of knownElements) {
              let container = parentOf(media);
              for (let depth = 0; container && depth < 6; depth++, container = parentOf(container)) {
                if (container === document.body || container === document.documentElement) break;
                containers.add(container);
              }
            }
            return containers;
          };
          const isWithinPlayerContainer = (node, containers) => {
            if (!node || containers.size === 0) return false;
            for (let current = node; current && current !== document.body && current !== document.documentElement;
                current = parentOf(current)) {
              if (containers.has(current)) return true;
            }
            return false;
          };
          const flushDiscovery = () => {
            discoveryTimer = null;
            if (mutationObserverPaused) {
              mutationObserverPaused = false;
              for (const root of roots) {
                if (root === document || root.host?.isConnected) {
                  mutationObserver.observe(root, { childList:true, subtree:true });
                }
              }
            }
            let foundNewMedia = false;
            const scannedRoots = new WeakSet();
            for (const root of pendingRoots) {
              if (root === document || root.isConnected) {
                if (discover(root, scannedRoots)) foundNewMedia = true;
              }
            }
            pendingRoots.clear();
            if (foundNewMedia || knownElements.size > 0 || qualifiedElements.size > 0) {
              currentPlayers();
              updateAttributeObservation();
              if (foundNewMedia) schedule();
            }
          };
          const queueFullRescan = pauseObserver => {
            pendingRoots.clear();
            for (const root of roots) {
              if (root === document || root.host?.isConnected) pendingRoots.add(root);
            }
            if (pauseObserver && !mutationObserverPaused) {
              mutationObserverPaused = true;
              mutationObserver.disconnect();
            }
            if (discoveryTimer === null) discoveryTimer = setTimeout(flushDiscovery, 250);
          };
          const queueDiscovery = node => {
            if (node.nodeType !== Node.ELEMENT_NODE) return;
            if (node instanceof HTMLMediaElement) {
              const added = registerMedia(node);
              updateAttributeObservation();
              if (added) schedule();
              return;
            }
            if (!node.firstElementChild && !node.shadowRoot) return;
            if (pendingRoots.has(document)) return;
            if (pendingRoots.size >= 16) {
              queueFullRescan(!knownElements.size && !qualifiedElements.size);
              return;
            }
            pendingRoots.add(node);
            if (discoveryTimer === null) discoveryTimer = setTimeout(flushDiscovery, 250);
          };
          const attributeObserver = new MutationObserver(records => {
            if (!knownElements.size && !qualifiedElements.size) return;
            let relevant = false;
            let cachedContainers = null;
            const containers = () => (cachedContainers ??= playerContainers());
            for (const record of records) {
              const target = record.target;
              if (target instanceof HTMLMediaElement
                  && (record.attributeName === "src" || record.attributeName === "controls")) {
                if (!knownElements.has(target)) registerMedia(target);
                relevant = true;
              } else if (!relevant) {
                if (isKnownOrAncestor(target)) {
                  relevant = true;
                } else if (isWithinPlayerContainer(target, containers())) {
                  if (record.attributeName === "role" || isControlOrContainsControl(target)) {
                    relevant = true;
                  }
                }
              }
            }
            if (relevant) schedule();
          });
          const mutationObserver = new MutationObserver(records => {
            const hadMedia = knownElements.size > 0 || qualifiedElements.size > 0;
            if (!hadMedia && records.length >= 64) {
              queueFullRescan(true);
              return;
            }
            let relevant = false;
            for (const media of knownElements) {
              if (!media.isConnected) {
                relevant = true;
                break;
              }
            }
            let cachedContainers = null;
            const containers = () => (cachedContainers ??= playerContainers());
            for (const record of records) {
              for (const node of record.addedNodes) {
                if (node instanceof HTMLMediaElement) {
                  if (registerMedia(node)) relevant = true;
                } else {
                  queueDiscovery(node);
                }
              }
              if (!relevant && hadMedia) {
                const target = record.target;
                if (isKnownOrAncestor(target) || isWithinPlayerContainer(target, containers())) {
                  for (const node of record.addedNodes) {
                    if (isControlOrContainsControl(node)) { relevant = true; break; }
                  }
                  if (!relevant) {
                    for (const node of record.removedNodes) {
                      if (isControlOrContainsControl(node)) { relevant = true; break; }
                    }
                  }
                }
              }
            }
            if (relevant) {
              updateAttributeObservation();
              schedule();
            }
          });
          mutationObserver.observe(document, { childList:true, subtree:true });
          discover(document);
          updateAttributeObservation();
          for (const type of mediaEvents) document.addEventListener(type, event => {
            observeMedia(event);
            updateAttributeObservation();
          }, { capture:true, passive:true });
          const observeInteraction = event => {
            if (!event.isTrusted || !knownElements.size) return;
            if (event.type === 'keydown' && ![' ', 'Enter', 'k', 'K'].includes(event.key)) return;
            for (const media of knownElements) {
              let container = media;
              for (let depth = 0; container && depth < 4; depth++, container = parentOf(container)) {
                if (container === document.body || container === document.documentElement) break;
                if (event.composedPath().includes(container)) {
                  interacted.add(media);
                  engaged.add(media);
                  break;
                }
              }
            }
            schedule();
          };
          document.addEventListener('pointerdown', observeInteraction, true);
          document.addEventListener('keydown', observeInteraction, true);
          // Opening the video a preview showed may name nothing new, so what the
          // page named for the preview waits for its player again.
          const hasMediaActivity = () => knownElements.size > 0 || qualifiedElements.size > 0
            || previewed || didObservePlayback || Boolean(session.metadata) || actionHandlers.size > 0;
          const addressChanged = () => {
            if (previewed) hold();
            if (hasMediaActivity()) schedule();
          };
          for (const name of ['pushState', 'replaceState']) {
            const original = history[name];
            history[name] = function(...args) {
              const result = Reflect.apply(original, this, args);
              addressChanged();
              return result;
            };
          }
          addEventListener('popstate', addressChanged);
          addEventListener('hashchange', addressChanged);
          addEventListener('resize', () => { if (hasMediaActivity()) schedule(); });
          document.addEventListener('visibilitychange', () => { if (hasMediaActivity()) schedule(); });

          const bridge = Object.freeze({
            activate(identifier) {
              if (documentIdentifier !== identifier) {
                documentIdentifier = identifier;
                sequence = 0;
                lastPostedArtwork = undefined;
                lastPostedState = null;
              }
              pageActive = true;
              post({}, true);
            },
            emit() { post({}, true); },
            perform(action, expectedDocumentIdentifier) {
              if (expectedDocumentIdentifier !== documentIdentifier) return false;
              const players = currentPlayers();
              if (!pageActive || (!players.length && !hasExplicitNonElementPlayback())) return false;
              const handler = actionHandlers.get(action);
              if (typeof handler === "function") handler({ action });
              else if (action === "play" || action === "pause") {
                for (const element of players) {
                  if (action === "play") element.play()?.catch(() => {});
                  else element.pause();
                }
              } else return false;
              queueMicrotask(() => post({}));
              return true;
            },
            setMuted(muted, expectedDocumentIdentifier) {
              if (expectedDocumentIdentifier !== documentIdentifier) return false;
              const next = muted === true;
              let touched = false;
              if (!pageActive) return false;
              for (const element of currentPlayers()) {
                try {
                  element.muted = next;
                  touched = true;
                } catch (_) {}
              }
              queueMicrotask(() => post({}));
              return touched;
            }
          });
          Object.defineProperty(globalThis, "__crestMediaSessionBridge", {
            value: bridge,
            configurable: false,
            enumerable: false,
            writable: false
          });
          addEventListener("pagehide", () => {
            pageActive = false;
            artworkGeneration += 1;
            artworkAbortController?.abort();
            post({ invalidated: true, active: false });
          });
          addEventListener("pageshow", () => { pageActive = true; schedule(); });
          queueMicrotask(() => {
            refreshArtwork();
            show();
            post({});
          });
        })();
        """#
}

/// Shared DOM policy for recognizing an intentional player. PiP adds its own
/// presentation capability and viewport requirements; Now Playing also retains
/// paused and background playback while the same player still exists.
enum BrowserMediaPlayerPolicyScript {
    static let source = #"""
          const parentOf = element => element.parentElement || element.getRootNode()?.host;
          const isDecorative = video => {
            for (let element = video; element; element = parentOf(element)) {
              const style = getComputedStyle(element);
              if (element.hidden || element.inert || element.getAttribute('aria-hidden') === 'true'
                  || ['presentation', 'none'].includes(element.getAttribute('role'))
                  || style.display === 'none' || style.visibility !== 'visible'
                  || Number(style.opacity) === 0 || style.pointerEvents === 'none') return true;
            }
            return false;
          };
          const hasPlayerControls = (video, wasInteracted = false) => {
            if (video.controls) return true;
            const videoArea = video.getBoundingClientRect().width * video.getBoundingClientRect().height;
            let container = parentOf(video);
            for (let depth = 0; container && depth < 6; depth++, container = parentOf(container)) {
              if (container === document.body || container === document.documentElement) break;
              const bounds = container.getBoundingClientRect();
              if (bounds.width * bounds.height > Math.max(videoArea * 6, 4000000)) break;
              // A lone "pause background animation" control is deliberately not a
              // player. Seek/volume sliders plus transport buttons identify a real
              // control surface without depending on the language of its labels.
              const exposed = control => {
                for (let element = control; element && element !== container; element = parentOf(element)) {
                  if (element.hidden || getComputedStyle(element).display === 'none') return false;
                }
                return true;
              };
              const buttons = Array.from(container.querySelectorAll('button, [role="button"]')).filter(exposed);
              const timeline = Array.from(container.querySelectorAll('input[type="range"], [role="slider"], progress')).some(exposed);
              if (buttons.length >= 2 && timeline) return true;
              // Players without a seek bar (live streams) can qualify after a real
              // click/key interaction and with multiple actual playback controls.
              if (wasInteracted && buttons.length >= 2) {
                const controls = Array.from(buttons).filter(button =>
                  /play|pause|mute|volume|fullscreen/i.test(
                    [button.getAttribute('aria-label'), button.title, button.textContent].join(' ')
                  ));
                if (controls.length >= 2) return true;
              }
            }
            return false;
          };
        """#
}
