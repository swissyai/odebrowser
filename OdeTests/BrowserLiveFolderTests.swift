import Foundation
import Testing

@testable import Ode

struct BrowserLiveFolderTests {
    @Test func urlNormalizerHandlesGitHubShorthandAndRejectsUnsafeSchemes() throws {
        let shorthand = try BrowserLiveFolderURLNormalizer.resolve("swissyai/odebrowser")
        #expect(shorthand.url.absoluteString == "https://github.com/swissyai/odebrowser/releases.atom")
        #expect(shorthand.label == "swissyai/odebrowser releases")

        let repoURL = try BrowserLiveFolderURLNormalizer.resolve("https://github.com/apple/swift")
        #expect(repoURL.url.absoluteString == "https://github.com/apple/swift/releases.atom")

        let rssURL = try BrowserLiveFolderURLNormalizer.resolve("https://news.ycombinator.com/rss")
        #expect(rssURL.url.absoluteString == "https://news.ycombinator.com/rss")

        #expect(throws: BrowserLiveFolderError.unsupportedScheme) {
            _ = try BrowserLiveFolderURLNormalizer.resolve("javascript:alert(1)")
        }
        #expect(throws: BrowserLiveFolderError.unsupportedScheme) {
            _ = try BrowserLiveFolderURLNormalizer.resolve("file:///etc/passwd")
        }
    }

    @Test func parserReadsRSSItemsAndSortsNewestFirst() throws {
        let xml = """
            <?xml version="1.0" encoding="UTF-8"?>
            <rss version="2.0">
              <channel>
                <title>Test RSS</title>
                <item>
                  <title><![CDATA[Older <b>Release</b>]]></title>
                  <link>https://example.com/older</link>
                  <guid>old-1</guid>
                  <pubDate>Mon, 01 Dec 2026 10:00:00 +0000</pubDate>
                </item>
                <item>
                  <title>Newer Release</title>
                  <link>https://example.com/newer</link>
                  <guid>new-2</guid>
                  <pubDate>Tue, 08 Dec 2026 12:00:00 +0000</pubDate>
                </item>
                <item>
                  <title>Unsafe Item</title>
                  <link>javascript:alert(1)</link>
                  <guid>bad-3</guid>
                </item>
              </channel>
            </rss>
            """
        let items = BrowserLiveFolderFeedParser.parse(data: Data(xml.utf8))
        #expect(items.count == 2)
        #expect(items[0].title == "Newer Release")
        #expect(items[0].url.absoluteString == "https://example.com/newer")
        #expect(items[1].title == "Older Release")
    }

    @Test func parserReadsGitHubAtomFeed() throws {
        let atom = """
            <?xml version="1.0" encoding="UTF-8"?>
            <feed xmlns="http://www.w3.org/2005/Atom">
              <title>Release notes from odebrowser</title>
              <entry>
                <id>tag:github.com,2008:Repository/1/v0.9.0</id>
                <updated>2026-12-08T05:00:00Z</updated>
                <link rel="alternate" type="text/html" href="/swissyai/odebrowser/releases/tag/v0.9.0"/>
                <title>v0.9.0</title>
                <author><name>theo</name></author>
              </entry>
            </feed>
            """
        let baseURL = try #require(URL(string: "https://github.com/swissyai/odebrowser/releases.atom"))
        let items = BrowserLiveFolderFeedParser.parse(data: Data(atom.utf8), baseURL: baseURL)
        #expect(items.count == 1)
        #expect(items[0].title == "v0.9.0")
        #expect(items[0].url.absoluteString == "https://github.com/swissyai/odebrowser/releases/tag/v0.9.0")
        #expect(items[0].subtitle == "theo")
    }

    @MainActor
    @Test func storePersistsSubscriptionsAndEnforcesCooldown() async throws {
        let suiteName = "ode.test.livefolders.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let folderID = UUID()
        let store = BrowserLiveFolderStore(defaults: defaults, storageKey: "subs")
        _ = try store.subscribe(folderID: folderID, rawInput: "swissyai/odebrowser")

        let atomData = Data(
            """
            <feed xmlns="http://www.w3.org/2005/Atom">
              <entry>
                <id>1</id>
                <updated>2026-12-08T05:00:00Z</updated>
                <link rel="alternate" href="https://github.com/swissyai/odebrowser/releases/tag/v1"/>
                <title>v1</title>
              </entry>
            </feed>
            """.utf8)

        let t0 = Date(timeIntervalSince1970: 1_765_170_000)
        await store.refresh(folderID: folderID, force: false, now: t0) { _ in atomData }

        let reloaded = BrowserLiveFolderStore(defaults: defaults, storageKey: "subs")
        let sub = try #require(reloaded.subscription(for: folderID))
        #expect(sub.items.count == 1)
        #expect(sub.items[0].title == "v1")
        #expect(!reloaded.shouldRefresh(folderID: folderID, now: t0.addingTimeInterval(60), cooldown: 900))
        #expect(reloaded.shouldRefresh(folderID: folderID, now: t0.addingTimeInterval(901), cooldown: 900))

        reloaded.unsubscribe(folderID: folderID)
        #expect(reloaded.subscription(for: folderID) == nil)
    }
}
