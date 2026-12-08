import Foundation

/// One entry parsed from a local RSS or Atom feed attached to a folder.
struct BrowserLiveFolderFeedItem: Identifiable, Equatable, Codable, Sendable {
    let id: String
    let title: String
    let url: URL
    let publishedAt: Date?
    let subtitle: String?
}

/// Persisted local subscription linking a sidebar folder to an RSS, Atom, or
/// GitHub feed. Stored strictly on-device with no cloud relay.
struct BrowserLiveFolderSubscription: Equatable, Codable, Sendable {
    let folderID: UUID
    let feedURL: URL
    let displayLabel: String
    var lastRefreshedAt: Date?
    var items: [BrowserLiveFolderFeedItem]
    var lastError: String?
}

enum BrowserLiveFolderError: LocalizedError, Equatable, Sendable {
    case invalidFeedURL
    case unsupportedScheme
    case emptyFeed
    case requestFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidFeedURL:
            return "Enter a valid RSS, Atom, or GitHub URL (for example owner/repo)."
        case .unsupportedScheme:
            return "Only http:// and https:// feed addresses are supported."
        case .emptyFeed:
            return "No RSS or Atom entries were found at this address."
        case .requestFailed(let message):
            return message
        }
    }
}

/// Normalizes user-entered RSS/Atom URLs and GitHub shorthands (`owner/repo`)
/// into safe `http(s)` feed URLs and concise labels.
enum BrowserLiveFolderURLNormalizer {
    struct ResolvedFeed: Equatable, Sendable {
        let url: URL
        let label: String
    }

    static func resolve(_ rawInput: String) throws -> ResolvedFeed {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw BrowserLiveFolderError.invalidFeedURL }

        if let githubFeed = resolveGitHubShorthand(trimmed) {
            return githubFeed
        }

        let candidateString: String
        if trimmed.contains("://") {
            candidateString = trimmed
        } else if let colonIndex = trimmed.firstIndex(of: ":"),
            colonIndex > trimmed.startIndex,
            trimmed[..<colonIndex].unicodeScalars.allSatisfy({
                CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "+-.")).contains($0)
            }),
            trimmed[trimmed.startIndex].isLetter
        {
            throw BrowserLiveFolderError.unsupportedScheme
        } else if trimmed.contains("."), !trimmed.contains(" ") {
            candidateString = "https://\(trimmed)"
        } else {
            throw BrowserLiveFolderError.invalidFeedURL
        }

        guard let parsed = URL(string: candidateString),
            let scheme = parsed.scheme?.lowercased()
        else {
            throw BrowserLiveFolderError.invalidFeedURL
        }
        guard scheme == "http" || scheme == "https" else {
            throw BrowserLiveFolderError.unsupportedScheme
        }
        guard let host = parsed.host, !host.isEmpty else {
            throw BrowserLiveFolderError.invalidFeedURL
        }

        if let normalizedGitHub = normalizeGitHubRepositoryURL(parsed) {
            return normalizedGitHub
        }
        return ResolvedFeed(url: parsed, label: label(for: parsed, host: host))
    }

    private static func resolveGitHubShorthand(_ input: String) -> ResolvedFeed? {
        guard !input.contains("://"), !input.contains(" ") else { return nil }
        let parts = input.split(separator: "/", omittingEmptySubsequences: true)
        guard parts.count == 2 else { return nil }
        let owner = String(parts[0])
        let repo = String(parts[1])
        guard isGitHubSegment(owner), isGitHubSegment(repo), !owner.contains(".") else { return nil }
        guard let url = URL(string: "https://github.com/\(owner)/\(repo)/releases.atom") else { return nil }
        return ResolvedFeed(url: url, label: "\(owner)/\(repo) releases")
    }

    private static func normalizeGitHubRepositoryURL(_ url: URL) -> ResolvedFeed? {
        let host = url.host?.lowercased()
        guard host == "github.com" || host == "www.github.com" else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        guard parts.count == 2, isGitHubSegment(parts[0]), isGitHubSegment(parts[1]) else {
            if parts.count >= 3, parts.last?.hasSuffix(".atom") == true {
                let kind = parts.last?.replacingOccurrences(of: ".atom", with: "") ?? "feed"
                return ResolvedFeed(url: url, label: "\(parts[0])/\(parts[1]) \(kind)")
            }
            return nil
        }
        let repo = parts[1].hasSuffix(".git") ? String(parts[1].dropLast(4)) : parts[1]
        guard let feedURL = URL(string: "https://github.com/\(parts[0])/\(repo)/releases.atom") else {
            return nil
        }
        return ResolvedFeed(url: feedURL, label: "\(parts[0])/\(repo) releases")
    }

    private static func isGitHubSegment(_ value: String) -> Bool {
        guard !value.isEmpty, value.count <= 100 else { return false }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        return value.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    private static func label(for url: URL, host: String) -> String {
        let cleanedHost = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        let lastSegment = url.lastPathComponent
        if !lastSegment.isEmpty, lastSegment != "/", lastSegment.count <= 24 {
            return "\(cleanedHost) · \(lastSegment)"
        }
        return cleanedHost
    }
}
