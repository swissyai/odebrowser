import Foundation
import WebKit

struct BrowserVisitedLinkSnapshot: Sendable {
    private(set) var strings: [String]
    private(set) var urls: [URL]
    private(set) var normalizedSet: Set<String>

    init(strings: [String]) {
        self.strings = strings
        self.urls = strings.compactMap(URL.init(string:))
        self.normalizedSet = Set(strings)
    }

    mutating func prepend(
        strings newStrings: [String],
        maximumCount: Int = BrowserVisitedLinkStyler.maximumVisitedURLCount
    ) {
        guard !newStrings.isEmpty else { return }
        let newURLs = newStrings.compactMap(URL.init(string:))
        let keepCount = max(0, maximumCount - newStrings.count)
        if strings.count > keepCount {
            strings.removeLast(strings.count - keepCount)
        }
        strings.insert(contentsOf: newStrings, at: 0)
        let keepURLCount = max(0, maximumCount - newURLs.count)
        if urls.count > keepURLCount {
            urls.removeLast(urls.count - keepURLCount)
        }
        urls.insert(contentsOf: newURLs, at: 0)
        normalizedSet.formUnion(newStrings)
    }
}

@MainActor
enum BrowserVisitedLinkStyler {
    nonisolated static let maximumVisitedURLCount = 5_000
    private static let contentWorld = WKContentWorld.world(
        name: "com.odebrowser.ode.visited-links"
    )

    #if DEBUG
        private(set) static var fullReplacementCountForTesting = 0
        private(set) static var incrementalAppendCountForTesting = 0
        private(set) static var normalizedAddressCountForTesting = 0
        private(set) static var jsPayloadStringCountForTesting = 0
        private(set) static var jsPayloadByteCountForTesting = 0

        static func resetMetricsForTesting() {
            fullReplacementCountForTesting = 0
            incrementalAppendCountForTesting = 0
            normalizedAddressCountForTesting = 0
            jsPayloadStringCountForTesting = 0
            jsPayloadByteCountForTesting = 0
        }
    #endif

    nonisolated static func supports(_ pageURL: URL) -> Bool {
        guard let scheme = pageURL.scheme?.lowercased(), pageURL.host() != nil else {
            return false
        }
        return scheme == "http" || scheme == "https"
    }

    nonisolated static func normalizedVisitedURLStrings(for addresses: [String]) -> [String] {
        guard !addresses.isEmpty else { return [] }
        let kept = (try? OdeCore.answer(HistoryAddresses(addresses: addresses)))?.normalized ?? []
        return kept.compactMap { $0 }
    }

    nonisolated static func normalizedVisitedURLStrings(
        _ history: [HistoryEntryState]
    ) -> [String] {
        // The core names the address history keeps for each entry, and none
        // for one it does not keep, such as a local file, in one call.
        let addresses = history.prefix(maximumVisitedURLCount).map(\.url)
        return normalizedVisitedURLStrings(for: addresses)
    }

    static func normalizedVisitedURLStringsTracking(for addresses: [String]) -> [String] {
        #if DEBUG
            normalizedAddressCountForTesting += addresses.count
        #endif
        return normalizedVisitedURLStrings(for: addresses)
    }

    static func apply(
        history: [HistoryEntryState],
        to webView: WKWebView
    ) async {
        guard let pageURL = webView.url, supports(pageURL) else { return }
        let addresses = history.prefix(maximumVisitedURLCount).map(\.url)
        let strings = normalizedVisitedURLStringsTracking(for: addresses)
        await applyFull(snapshot: BrowserVisitedLinkSnapshot(strings: strings), to: webView)
    }

    static func applyFull(
        snapshot: BrowserVisitedLinkSnapshot,
        to webView: WKWebView
    ) async {
        guard let pageURL = webView.url, supports(pageURL) else { return }
        #if os(macOS)
            guard let store = BrowserNativeVisitedLinkStore(webView: webView) else {
                return
            }
            #if DEBUG
                fullReplacementCountForTesting += 1
            #endif
            store.replace(with: snapshot.urls)
            let pageURLVariants = await matchingPageURLVariants(
                visitedURLStrings: snapshot.strings,
                in: webView
            )
            store.add(pageURLVariants)
        #endif
    }

    static func applyIncremental(
        newURLStrings: [String],
        snapshot: BrowserVisitedLinkSnapshot,
        isNewDocument: Bool,
        to webView: WKWebView
    ) async {
        guard let pageURL = webView.url, supports(pageURL) else { return }
        #if os(macOS)
            guard let store = BrowserNativeVisitedLinkStore(webView: webView) else {
                return
            }
            #if DEBUG
                incrementalAppendCountForTesting += 1
            #endif
            let newURLs = newURLStrings.compactMap(URL.init(string:))
            if !newURLs.isEmpty {
                store.add(newURLs)
            }
            if isNewDocument {
                let pageURLVariants = await matchingPageURLVariants(
                    against: snapshot.normalizedSet,
                    in: webView
                )
                store.add(pageURLVariants)
            } else if !newURLStrings.isEmpty {
                let pageURLVariants = await matchingPageURLVariants(
                    visitedURLStrings: newURLStrings,
                    in: webView
                )
                store.add(pageURLVariants)
            }
        #endif
    }

    #if os(macOS)
        #if DEBUG
            static func containsVisitedURL(_ url: URL, in webView: WKWebView) -> Bool {
                BrowserNativeVisitedLinkStore(webView: webView)?.contains(url) == true
            }
        #endif

        private static func matchingPageURLVariants(
            visitedURLStrings: [String],
            in webView: WKWebView
        ) async -> [URL] {
            #if DEBUG
                jsPayloadStringCountForTesting += visitedURLStrings.count
                jsPayloadByteCountForTesting += visitedURLStrings.reduce(0) { $0 + $1.utf8.count }
            #endif
            guard
                let result = try? await webView.callAsyncJavaScript(
                    pageURLVariantScript,
                    arguments: ["visitedURLs": visitedURLStrings],
                    in: nil,
                    contentWorld: contentWorld
                ) as? [String]
            else { return [] }
            return result.compactMap(URL.init(string:))
        }

        private static func matchingPageURLVariants(
            against normalizedVisitedSet: Set<String>,
            in webView: WKWebView
        ) async -> [URL] {
            guard !normalizedVisitedSet.isEmpty,
                let candidates = try? await webView.callAsyncJavaScript(
                    pageVariantCandidatesScript,
                    arguments: [:],
                    in: nil,
                    contentWorld: contentWorld
                ) as? [[String]]
            else { return [] }
            return candidates.compactMap { pair in
                guard pair.count == 2, normalizedVisitedSet.contains(pair[0]) else { return nil }
                return URL(string: pair[1])
            }
        }

        private static let normalizeURLScript = #"""
            const normalized = (rawValue) => {
              try {
                const url = new URL(rawValue, document.baseURI);
                const labels = url.hostname.toLowerCase().split('.');
                const googleIndex = labels.lastIndexOf('google');
                const googlePrefix = labels.slice(0, googleIndex);
                const googleSuffixCount = labels.length - googleIndex - 1;
                const isGoogleRedirect = googleIndex >= 0
                  && (googlePrefix.length === 0
                    || googlePrefix.every((label) => label === 'www'))
                  && googleSuffixCount >= 1
                  && googleSuffixCount <= 2
                  && url.pathname === '/url';
                if (isGoogleRedirect) {
                  const destination = url.searchParams.get('q') || url.searchParams.get('url');
                  if (destination) return normalized(destination);
                }
                if (url.protocol !== 'http:' && url.protocol !== 'https:') return null;
                url.hash = '';
                return url.href;
              } catch (_) {
                return null;
              }
            };
            """#

        private static let pageVariantCandidatesScript =
            normalizeURLScript + #"""
                const variants = [];
                for (const link of document.querySelectorAll('a[href]')) {
                  const source = link.href;
                  const destination = normalized(source);
                  if (destination && destination !== source) {
                    variants.push([destination, source]);
                  }
                }
                return variants;
                """#

        private static let pageURLVariantScript =
            normalizeURLScript + #"""
                const normalizedVisitedURLs = new Set(
                  visitedURLs.map(normalized).filter(Boolean)
                );
                return Array.from(document.querySelectorAll('a[href]'))
                  .map((link) => ({
                    destination: normalized(link.href),
                    source: link.href
                  }))
                  .filter(({ destination, source }) =>
                    destination !== source && normalizedVisitedURLs.has(destination)
                  )
                  .map(({ source }) => source);
                """#
    #endif
}

#if os(macOS)
    /// Runtime access to WebKit's native visited-link store.
    ///
    /// WKWebView does not publish this browser-facing facility. Ode's directly
    /// distributed macOS app already resolves WebKit browser SPI defensively;
    /// keeping it out of the iOS build preserves App Store compatibility there.
    @MainActor
    private struct BrowserNativeVisitedLinkStore {
        private typealias ContainsVisitedLink =
            @convention(c) (
                AnyObject,
                Selector,
                NSURL
            ) -> Bool

        private static let storeSelector = NSSelectorFromString("_visitedLinkStore")
        private static let addSelector = NSSelectorFromString("addVisitedLinkWithURL:")
        private static let containsSelector = NSSelectorFromString("containsVisitedLinkWithURL:")
        private static let removeAllSelector = NSSelectorFromString("removeAll")

        private let store: NSObject

        init?(webView: WKWebView) {
            let configuration = webView.configuration
            guard configuration.responds(to: Self.storeSelector),
                let store = configuration.perform(Self.storeSelector)?.takeUnretainedValue()
                    as? NSObject,
                store.responds(to: Self.addSelector),
                store.responds(to: Self.containsSelector),
                store.responds(to: Self.removeAllSelector)
            else { return nil }
            self.store = store
        }

        func replace(with urls: [URL]) {
            store.perform(Self.removeAllSelector)
            add(urls)
        }

        func add(_ urls: [URL]) {
            for url in urls {
                store.perform(Self.addSelector, with: url as NSURL)
            }
        }

        func contains(_ url: URL) -> Bool {
            let implementation = store.method(for: Self.containsSelector)
            let contains = unsafeBitCast(implementation, to: ContainsVisitedLink.self)
            return contains(store, Self.containsSelector, url as NSURL)
        }
    }
#endif
