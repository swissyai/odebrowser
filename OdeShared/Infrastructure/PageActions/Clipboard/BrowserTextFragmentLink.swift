import Foundation

// MARK: - Types

/// Selected text and optional surrounding context extracted from a page for
/// constructing a Text Fragment (`#:~:text=`) URL.
struct BrowserTextFragmentSelection: Equatable, Sendable {
    let text: String
    var prefix: String? = nil
    var suffix: String? = nil
    var precedingText: String? = nil
    var followingText: String? = nil
}

/// The generated Text Fragment link and how many tracking parameters were
/// removed from its base URL.
struct BrowserTextFragmentResult: Equatable, Sendable {
    let url: URL
    let removedParameterCount: Int
}

/// Builds standards-compliant WICG Text Fragment links (`#:~:text=`) with
/// whole-word expansion, context disambiguation, and tracking-parameter
/// removal.
struct BrowserTextFragmentLink {
    // MARK: - Static Variables

    static let maximumExactWords = 12
    static let maximumExactCharacters = 120
    static let rangeEdgeWordCount = 5
    static let maximumContextWords = 5

    // MARK: - Actions - Generation

    /// Builds a `#:~:text=` link for `url` and `selection`, or nil when `url`
    /// is not an HTTP/HTTPS page or `selection` holds no visible text.
    static func generate(
        for url: URL,
        selection: BrowserTextFragmentSelection,
        documentText: String? = nil,
        cleansLinks: Bool = true
    ) -> BrowserTextFragmentResult? {
        guard let scheme = url.scheme?.lowercased(),
            scheme == "http" || scheme == "https",
            let host = url.host(), !host.isEmpty
        else { return nil }

        let cleaned = BrowserLinkSanitizer.sanitize(url, cleansLinks: cleansLinks)
        let rawString = cleaned.url.absoluteString
        let baseString =
            rawString.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first
            .map(String.init) ?? rawString

        let expanded = expandWholeWords(selection, in: documentText)
        let paragraphs = normalizedParagraphs(in: expanded.text)
        guard !paragraphs.isEmpty else { return nil }

        let (textStart, textEnd) = splitTerms(from: paragraphs)
        let fullCollapsed = paragraphs.joined(separator: " ")
        let (prefix, suffix) = resolveContext(
            selection: expanded,
            fullCollapsed: fullCollapsed,
            documentText: documentText
        )
        let directive = formatDirective(prefix: prefix, textStart: textStart, textEnd: textEnd, suffix: suffix)
        guard let fragmentURL = URL(string: "\(baseString)#:~:text=\(directive)") else { return nil }
        return BrowserTextFragmentResult(url: fragmentURL, removedParameterCount: cleaned.removedParameterCount)
    }

    // MARK: - Actions - Word boundaries and terms

    private static func expandWholeWords(
        _ selection: BrowserTextFragmentSelection,
        in documentText: String?
    ) -> BrowserTextFragmentSelection {
        var text = selection.text
        var preceding = selection.precedingText ?? ""
        var following = selection.followingText ?? ""
        let normalizedDoc = documentText.map { collapseWhitespace($0).lowercased() }

        if let first = text.first, isWordCharacter(first) {
            var boundary = preceding.endIndex
            while boundary > preceding.startIndex {
                let prev = preceding.index(before: boundary)
                guard isWordCharacter(preceding[prev]) else { break }
                boundary = prev
            }
            if boundary < preceding.endIndex {
                let lead = String(preceding[boundary...])
                let joinedLead = (lead + leadingWord(of: text)).lowercased()
                if normalizedDoc == nil || normalizedDoc!.contains(joinedLead) {
                    text = lead + text
                    preceding = String(preceding[..<boundary])
                }
            }
        }

        if let last = text.last, isWordCharacter(last) {
            var boundary = following.startIndex
            while boundary < following.endIndex {
                guard isWordCharacter(following[boundary]) else { break }
                boundary = following.index(after: boundary)
            }
            if boundary > following.startIndex {
                let trail = String(following[..<boundary])
                let joinedTrail = (trailingWord(of: text) + trail).lowercased()
                if normalizedDoc == nil || normalizedDoc!.contains(joinedTrail) {
                    text += trail
                    following = String(following[boundary...])
                }
            }
        }

        return BrowserTextFragmentSelection(
            text: text,
            prefix: selection.prefix,
            suffix: selection.suffix,
            precedingText: selection.precedingText == nil ? nil : preceding,
            followingText: selection.followingText == nil ? nil : following
        )
    }

    private static func leadingWord(of text: String) -> String {
        String(text.prefix { isWordCharacter($0) })
    }

    private static func trailingWord(of text: String) -> String {
        var boundary = text.endIndex
        while boundary > text.startIndex {
            let prev = text.index(before: boundary)
            guard isWordCharacter(text[prev]) else { break }
            boundary = prev
        }
        return String(text[boundary...])
    }

    private static func splitTerms(from paragraphs: [String]) -> (textStart: String, textEnd: String?) {
        if paragraphs.count > 1 {
            let startWords = splitWords(paragraphs.first ?? "")
            let endWords = splitWords(paragraphs.last ?? "")
            let start = startWords.prefix(rangeEdgeWordCount).joined(separator: " ")
            let end = endWords.suffix(rangeEdgeWordCount).joined(separator: " ")
            return (start, end.isEmpty ? nil : end)
        }

        let single = paragraphs[0]
        let words = splitWords(single)
        guard words.count > maximumExactWords || single.count > maximumExactCharacters else {
            return (single, nil)
        }
        guard words.count >= 2 else { return (single, nil) }

        let startCount = min(rangeEdgeWordCount, words.count / 2)
        let endCount = min(rangeEdgeWordCount, words.count - startCount)
        let start = words.prefix(startCount).joined(separator: " ")
        let end = words.suffix(endCount).joined(separator: " ")
        return (start, end)
    }

    private static func resolveContext(
        selection: BrowserTextFragmentSelection,
        fullCollapsed: String,
        documentText: String?
    ) -> (prefix: String?, suffix: String?) {
        let explicitPrefix = selection.prefix.map(collapseWhitespace).flatMap { $0.isEmpty ? nil : $0 }
        let explicitSuffix = selection.suffix.map(collapseWhitespace).flatMap { $0.isEmpty ? nil : $0 }
        if explicitPrefix != nil || explicitSuffix != nil {
            return (explicitPrefix, explicitSuffix)
        }
        guard let documentText else { return (nil, nil) }
        return disambiguate(
            target: fullCollapsed,
            preceding: selection.precedingText ?? "",
            following: selection.followingText ?? "",
            in: documentText
        )
    }

    private static func disambiguate(
        target: String,
        preceding: String,
        following: String,
        in documentText: String
    ) -> (prefix: String?, suffix: String?) {
        let normalizedDoc = collapseWhitespace(documentText).lowercased()
        let normalizedTarget = target.lowercased()
        guard occurrenceCount(of: normalizedTarget, in: normalizedDoc) > 1 else {
            return (nil, nil)
        }

        let precedingWords = splitWords(collapseWhitespace(preceding))
        let followingWords = splitWords(collapseWhitespace(following))

        var chosenPrefix: String?
        if !precedingWords.isEmpty {
            for count in 1...min(maximumContextWords, precedingWords.count) {
                let candidate = precedingWords.suffix(count).joined(separator: " ")
                let probe = "\(candidate.lowercased()) \(normalizedTarget)"
                chosenPrefix = candidate
                if occurrenceCount(of: probe, in: normalizedDoc) <= 1 {
                    return (chosenPrefix, nil)
                }
            }
        }

        var chosenSuffix: String?
        if !followingWords.isEmpty {
            let prefixLead = chosenPrefix.map { "\($0.lowercased()) " } ?? ""
            for count in 1...min(maximumContextWords, followingWords.count) {
                let candidate = followingWords.prefix(count).joined(separator: " ")
                let probe = "\(prefixLead)\(normalizedTarget) \(candidate.lowercased())"
                chosenSuffix = candidate
                if occurrenceCount(of: probe, in: normalizedDoc) <= 1 {
                    return (chosenPrefix, chosenSuffix)
                }
            }
        }

        return (chosenPrefix, chosenSuffix)
    }

    // MARK: - Actions - Formatting

    private static func formatDirective(
        prefix: String?,
        textStart: String,
        textEnd: String?,
        suffix: String?
    ) -> String {
        var parts: [String] = []
        if let prefix, !prefix.isEmpty {
            parts.append("\(percentEncodeFragmentTerm(prefix))-")
        }
        parts.append(percentEncodeFragmentTerm(textStart))
        if let textEnd, !textEnd.isEmpty {
            parts.append(percentEncodeFragmentTerm(textEnd))
        }
        if let suffix, !suffix.isEmpty {
            parts.append("-\(percentEncodeFragmentTerm(suffix))")
        }
        return parts.joined(separator: ",")
    }

    /// Percent-encodes every byte outside ASCII letters, digits, `.`, `_`, and `~`
    /// so spaces, `-`, `,`, `&`, `%`, and non-ASCII text stay valid in a
    /// `#:~:text=` directive.
    static func percentEncodeFragmentTerm(_ term: String) -> String {
        var encoded = ""
        encoded.reserveCapacity(term.utf8.count * 2)
        for byte in term.utf8 {
            if isUnreservedFragmentByte(byte) {
                encoded.append(Character(UnicodeScalar(byte)))
            } else {
                encoded.append(String(format: "%%%02X", byte))
            }
        }
        return encoded
    }

    private static func isUnreservedFragmentByte(_ byte: UInt8) -> Bool {
        switch byte {
        case 0x30...0x39,  // 0-9
            0x41...0x5A,  // A-Z
            0x61...0x7A,  // a-z
            0x2E,  // .
            0x5F,  // _
            0x7E:  // ~
            true
        default:
            false
        }
    }

    private static func isWordCharacter(_ character: Character) -> Bool {
        character.isLetter || character.isNumber
    }

    private static func normalizedParagraphs(in text: String) -> [String] {
        text.components(separatedBy: .newlines)
            .map(collapseWhitespace)
            .filter { !$0.isEmpty }
    }

    private static func collapseWhitespace(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func splitWords(_ text: String) -> [String] {
        text.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    private static func occurrenceCount(of needle: String, in haystack: String) -> Int {
        guard !needle.isEmpty else { return 0 }
        var count = 0
        var searchStart = haystack.startIndex
        while let range = haystack.range(of: needle, range: searchStart..<haystack.endIndex) {
            count += 1
            if count > 1 { return count }
            searchStart = range.upperBound
        }
        return count
    }
}
