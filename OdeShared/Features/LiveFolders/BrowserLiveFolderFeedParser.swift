import Foundation

/// Pure-Foundation RSS 2.0 and Atom 1.0 parser used by local-first Live Folders.
enum BrowserLiveFolderFeedParser {
    static let defaultLimit = 12

    static func parse(data: Data, baseURL: URL? = nil, limit: Int = defaultLimit) -> [BrowserLiveFolderFeedItem] {
        guard !data.isEmpty, limit > 0 else { return [] }
        let delegate = FeedXMLDelegate(baseURL: baseURL)
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldResolveExternalEntities = false
        _ = parser.parse()

        var seenURLs: Set<String> = []
        let unique = delegate.items.filter { item in
            seenURLs.insert(item.url.absoluteString).inserted
        }
        let sorted = unique.sorted { lhs, rhs in
            switch (lhs.publishedAt, rhs.publishedAt) {
            case (let left?, let right?):
                return left > right
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            case (nil, nil):
                return false
            }
        }
        return Array(sorted.prefix(limit))
    }
}

private final class FeedXMLDelegate: NSObject, XMLParserDelegate {
    private let baseURL: URL?
    private(set) var items: [BrowserLiveFolderFeedItem] = []

    private var inEntry = false
    private var currentElement = ""
    private var currentTitle = ""
    private var currentLink = ""
    private var currentID = ""
    private var currentDate = ""
    private var currentAuthor = ""

    init(baseURL: URL?) {
        self.baseURL = baseURL
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let name = elementName.lowercased()
        currentElement = name

        if name == "item" || name == "entry" {
            inEntry = true
            currentTitle = ""
            currentLink = ""
            currentID = ""
            currentDate = ""
            currentAuthor = ""
            return
        }

        if inEntry, name == "link", let href = attributeDict["href"], !href.isEmpty {
            let rel = attributeDict["rel"]?.lowercased() ?? "alternate"
            if rel == "alternate" || currentLink.isEmpty {
                currentLink = href
            }
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard inEntry else { return }
        appendText(string)
    }

    func parser(_ parser: XMLParser, foundCDATA cdataBlock: Data) {
        guard inEntry, let text = String(data: cdataBlock, encoding: .utf8) else { return }
        appendText(text)
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let name = elementName.lowercased()
        if name == "item" || name == "entry" {
            commitEntry()
            inEntry = false
        }
        currentElement = ""
    }

    private func appendText(_ text: String) {
        switch currentElement {
        case "title":
            currentTitle += text
        case "link":
            currentLink += text
        case "guid", "id":
            currentID += text
        case "pubdate", "updated", "published", "dc:date":
            currentDate += text
        case "author", "name", "dc:creator":
            currentAuthor += text
        default:
            break
        }
    }

    private func commitEntry() {
        let linkText = currentLink.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = resolveSafeURL(linkText) else { return }

        let cleanedTitle = Self.cleanText(currentTitle)
        let title = cleanedTitle.isEmpty ? (url.host ?? url.absoluteString) : cleanedTitle
        let rawID = currentID.trimmingCharacters(in: .whitespacesAndNewlines)
        let identifier = rawID.isEmpty ? url.absoluteString : rawID
        let publishedAt = Self.parseDate(currentDate.trimmingCharacters(in: .whitespacesAndNewlines))
        let cleanedAuthor = Self.cleanText(currentAuthor)
        let subtitle = cleanedAuthor.isEmpty ? url.host : cleanedAuthor

        items.append(
            BrowserLiveFolderFeedItem(
                id: identifier,
                title: title,
                url: url,
                publishedAt: publishedAt,
                subtitle: subtitle
            )
        )
    }

    private func resolveSafeURL(_ raw: String) -> URL? {
        guard !raw.isEmpty else { return nil }
        let url = URL(string: raw, relativeTo: baseURL)?.absoluteURL
        guard let scheme = url?.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return nil
        }
        return url
    }

    private static func cleanText(_ raw: String) -> String {
        let withoutTags = raw.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        return
            withoutTags
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private static func parseDate(_ raw: String) -> Date? {
        guard !raw.isEmpty else { return nil }
        if let iso = parseISO8601(raw) { return iso }
        return parseRFC822(raw)
    }

    private static func parseISO8601(_ raw: String) -> Date? {
        let withFractional = ISO8601DateFormatter()
        withFractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFractional.date(from: raw) { return date }

        let standard = ISO8601DateFormatter()
        standard.formatOptions = [.withInternetDateTime]
        return standard.date(from: raw)
    }

    private static func parseRFC822(_ raw: String) -> Date? {
        let formats = [
            "EEE, dd MMM yyyy HH:mm:ss Z",
            "EEE, d MMM yyyy HH:mm:ss Z",
            "EEE, dd MMM yyyy HH:mm:ss zzz",
            "dd MMM yyyy HH:mm:ss Z",
        ]
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        for format in formats {
            formatter.dateFormat = format
            if let date = formatter.date(from: raw) { return date }
        }
        return nil
    }
}
