import ImageIO
import WebKit
import XCTest

@testable import Ode

@MainActor
final class BrowserMediaSessionWebKitFixtureTests: XCTestCase {
    func testPlayerControlsAndMediaLifetimeDetermineEligibility() async throws {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        var events: [BrowserMediaSessionPageEvent] = []
        let proxy = BrowserMediaSessionContentBridge.install(in: configuration.userContentController) {
            if let event = BrowserMediaSessionPageEventDecoder.decode($0.body) { events.append(event) }
        }
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 900, height: 700), configuration: configuration)
        defer { withExtendedLifetime(proxy) {} }
        webView.loadHTMLString("<main id='player'></main>", baseURL: URL(string: "https://media.crest.test"))
        try await waitUntil("the bridge") { !events.isEmpty }

        func check(_ script: String, active: Bool, _ reason: String) async throws {
            let count = events.count
            try await webView.evaluateJavaScript(script + "; globalThis.__crestMediaSessionBridge.emit(); true")
            try await waitUntil("a fresh report for " + reason) {
                events.count > count && events.last?.hasActiveSession == active
            }
            XCTAssertEqual(events.last?.hasActiveSession, active, reason)
        }
        try await check(
            "navigator.mediaSession.playbackState='playing'", active: false,
            "a playbackState hint alone is not a player")
        try await check(
            "navigator.mediaSession.metadata=new MediaMetadata({title:'Web Audio music'}); navigator.mediaSession.setActionHandler('play',()=>{}); navigator.mediaSession.setActionHandler('pause',()=>{})",
            active: true, "explicit Web Audio music keeps standard transport controls")
        try await check(
            "navigator.mediaSession.playbackState='paused'", active: true, "explicit Web Audio music can pause")
        try await check(
            "navigator.mediaSession.playbackState='none'", active: false, "stopping Web Audio clears its session")
        try await check(
            "navigator.mediaSession.metadata=null; navigator.mediaSession.setActionHandler('play',null); navigator.mediaSession.setActionHandler('pause',null)",
            active: false, "cleared Web Audio stays inactive")
        let mediaSetup = """
            globalThis.player = document.querySelector('#player');
            globalThis.media = document.createElement('video');
            player.append(media);
            for (const [key, value] of Object.entries({ paused:false, ended:false, readyState:4,
              videoWidth:640, videoHeight:360, currentSrc:'https://media.crest.test/one.mp4' })) {
              Object.defineProperty(media, key, { configurable:true, writable:true, value });
            }
            media.style.cssText='width:640px;height:360px';
            media.dispatchEvent(new Event('playing'));
            """
        try await check(mediaSetup, active: false, "audible uncontrolled previews stay excluded")
        try await check("media.controls=true", active: true, "native controlled playback qualifies")
        try await check(
            "media.paused=true; media.dispatchEvent(new Event('pause'))", active: true, "pause retains a current player"
        )
        try await check("media.remove()", active: false, "removal clears a paused player")
        try await check("player.append(media)", active: false, "reinsertion does not restore old qualification")
        try await check(
            "media.paused=false; media.dispatchEvent(new Event('playing'))", active: true, "new playback qualifies")
        try await check(
            "media.currentSrc='https://media.crest.test/two.mp4'; media.paused=true", active: false,
            "a replacement source must play first")
        try await check(
            "media.paused=false; media.dispatchEvent(new Event('playing'))", active: true,
            "replacement playback qualifies")
        try await check(
            "media.ended=true; media.dispatchEvent(new Event('ended'))", active: false, "ended media leaves no card")
        try await check(
            "media.ended=false; media.dispatchEvent(new Event('playing'))", active: true, "replay qualifies")
        try await check(
            "player.hidden=true; history.pushState({},'', '/away')", active: false, "hidden SPA player leaves no card")
        try await check(
            "player.hidden=false; media.controls=false; player.insertAdjacentHTML('beforeend', '<button>Play</button><button>Mute</button><input type=range>')",
            active: true, "custom controls use PiP player recognition")
        try await check("media.muted=true", active: true, "muting a controlled video retains it")
        try await check(
            "player.replaceChildren(); navigator.mediaSession.playbackState='playing'", active: false,
            "stale page playbackState cannot replace removed media")
        try await check(
            "globalThis.chime=document.createElement('audio'); player.append(chime); Object.defineProperty(chime,'paused',{value:false}); chime.dispatchEvent(new Event('playing'))",
            active: false, "incidental audio without controls stays excluded")
        try await check("chime.controls=true", active: true, "ordinary native audio controls remain eligible")
        let beforeReplacement = events.count
        try await webView.evaluateJavaScript("player.replaceChildren(document.createElement('p')); true")
        try await waitUntil("DOM replacement to publish without another media event") {
            events.count > beforeReplacement && events.last?.hasActiveSession == false
        }
        XCTAssertEqual(events.last?.hasActiveSession, false)

    }

    func testUnrelatedDOMMutationsDoNotSpamBridgeAndControlsChangesStillTrigger() async throws {
        let pngData = Data([
            0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D,
            0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
            0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, 0x89, 0x00, 0x00, 0x00,
            0x0A, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
            0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00, 0x00, 0x00, 0x00, 0x49,
            0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
        ])
        let artworkDataURL = "data:image/png;base64,\(pngData.base64EncodedString())"

        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        var rawPayloads: [[String: Any]] = []
        var decodedEvents: [BrowserMediaSessionPageEvent] = []
        let proxy = BrowserMediaSessionContentBridge.install(in: configuration.userContentController) { message in
            if let dict = message.body as? [String: Any] {
                rawPayloads.append(dict)
            }
            if let event = BrowserMediaSessionPageEventDecoder.decode(message.body) {
                decodedEvents.append(event)
            }
        }
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 900, height: 700), configuration: configuration)
        defer { withExtendedLifetime(proxy) {} }
        webView.loadHTMLString(
            "<div id='unrelated' class='a'>tick</div><div id='wrapper'><main id='player'></main></div>",
            baseURL: URL(string: "https://media.crest.test")
        )
        try await waitUntil("the bridge") { !decodedEvents.isEmpty }

        let setup = """
            globalThis.wrapper = document.querySelector('#wrapper');
            globalThis.player = document.querySelector('#player');
            globalThis.media = document.createElement('video');
            player.append(media);
            for (const [key, value] of Object.entries({ paused:false, ended:false, readyState:4,
              videoWidth:640, videoHeight:360, duration:120, currentTime:10, playbackRate:1,
              controls:true, currentSrc:'https://media.crest.test/one.mp4' })) {
              Object.defineProperty(media, key, { configurable:true, writable:true, value });
            }
            media.style.cssText='width:640px;height:360px';
            navigator.mediaSession.metadata = new MediaMetadata({
              title: 'Fixture Track',
              artwork: [{ src: \(String(reflecting: artworkDataURL)), sizes: '64x64', type: 'image/png' }]
            });
            media.dispatchEvent(new Event('playing'));
            globalThis.__crestMediaSessionBridge.emit();
            true
            """
        try await webView.evaluateJavaScript(setup)
        try await waitUntil("active session with artwork") {
            decodedEvents.last?.hasActiveSession == true && decodedEvents.last?.artworkData == pngData
        }

        let countBeforeUnrelated = rawPayloads.count
        for tick in 0..<10 {
            try await webView.evaluateJavaScript(
                """
                (() => {
                  const el = document.getElementById('unrelated');
                  el.className = (\(tick) % 2 === 0) ? 'a' : 'b';
                  el.style.opacity = String(0.5 + (\(tick) % 5) * 0.1);
                  media.currentTime = 10 + \(tick) * 0.05;
                  return true;
                })();
                """
            )
            try await Task.sleep(for: .milliseconds(30))
        }
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(rawPayloads.count, countBeforeUnrelated, "Unrelated DOM mutations must not emit bridge posts.")

        // Pausing sends a state update, but omits unchanged artworkDataURL.
        try await webView.evaluateJavaScript("media.paused = true; media.dispatchEvent(new Event('pause')); true")
        try await waitUntil("pause post") { decodedEvents.last?.playbackState == .paused }
        let pausePayload = try XCTUnwrap(rawPayloads.last)
        XCTAssertEqual(pausePayload["artworkUnchanged"] as? Bool, true)
        XCTAssertNil(pausePayload["artworkDataURL"])
        XCTAssertEqual(decodedEvents.last?.artworkUnchanged, true)

        // Ancestor hiding (isDecorative) still triggers a scheduled bridge update.
        let countBeforeHide = decodedEvents.count
        try await webView.evaluateJavaScript("wrapper.style.display = 'none'; true")
        try await waitUntil("ancestor hide post") {
            decodedEvents.count > countBeforeHide && decodedEvents.last?.hasActiveSession == false
        }
        XCTAssertEqual(decodedEvents.last?.hasActiveSession, false)
    }
}
