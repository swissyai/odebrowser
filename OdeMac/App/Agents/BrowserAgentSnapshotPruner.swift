import Foundation

/// Semantically prunes large `take_snapshot` accessibility outlines to the
/// top-K sections most relevant to an agent's `goal`, preserving full ancestor
/// chains, original element `uid`s, protected-field redactions, and document
/// order. Because the snapshot script already recorded the full-document read
/// baseline before pruning, subsequent `take_snapshot(changes: true)` calls
/// remain accurate across the entire page.
enum BrowserAgentSnapshotPruner {
    // MARK: - Types

    struct Result: Equatable, Sendable {
        let outline: String
        let keptSections: Int
        let totalSections: Int
        let keptElements: Int
        let totalElements: Int
        let truncated: Bool
    }

    private struct OutlineLine {
        let index: Int
        let depth: Int
        let raw: String
        let parentIndex: Int?
        let role: String?
        let headingLevel: Int?
        let hasUID: Bool
        let searchableText: String
    }

    private struct Section {
        let id: String
        let startIndex: Int
        let endIndex: Int
        let summaryText: String
    }

    // MARK: - Static Variables

    static let defaultMaxSections = 4
    static let minimumSections = 1
    static let maximumSections = 20

    private static let sectionRoles: Set<String> = [
        "heading", "navigation", "main", "banner", "contentinfo", "complementary",
        "region", "form", "dialog", "table", "list", "article", "section", "tablist",
    ]
    private static let containerLandmarkRoles: Set<String> = [
        "main", "article", "section", "region", "banner", "contentinfo", "complementary", "dialog",
    ]
    private static let headingTerminatingRoles: Set<String> = [
        "banner", "navigation", "main", "contentinfo", "complementary", "dialog",
    ]

    // MARK: - Actions - Pruning

    /// Clamps a requested `max_sections` parameter into `1...20`, defaulting to 4.
    static func clampedSectionCount(_ requested: Double?) -> Int {
        guard let requested, requested.isFinite else { return defaultMaxSections }
        return min(max(Int(requested), minimumSections), maximumSections)
    }

    /// Prunes `outline` to the top `maxSections` sections relevant to `goal`,
    /// keeping full ancestor chains and verbatim lines (including `uid`s and
    /// `[password]`/`[protected]` redactions), bounded to `maxChars`.
    static func prune(
        outline: String,
        goal: String,
        maxSections: Int = defaultMaxSections,
        maxChars: Int = BrowserAgentPageScript.snapshotLimit,
        scorer: (@Sendable (String, [(id: String, text: String)]) async -> [String: Float])? = nil
    ) async -> Result {
        let trimmedGoal = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        let lines = parseLines(outline)
        let totalElements = lines.filter(\.hasUID).count
        guard !lines.isEmpty, !trimmedGoal.isEmpty else {
            return Result(
                outline: outline, keptSections: 0, totalSections: 0, keptElements: totalElements,
                totalElements: totalElements, truncated: false)
        }
        let sections = partitionSections(lines)
        let limit = min(max(maxSections, minimumSections), maximumSections)
        guard sections.count > limit else {
            let fitted = fitLines(lines.map(\.index), from: lines, maxChars: maxChars)
            return Result(
                outline: fitted.text, keptSections: sections.count, totalSections: sections.count,
                keptElements: fitted.elements, totalElements: totalElements, truncated: fitted.truncated)
        }

        let candidates = sections.map { (id: $0.id, text: $0.summaryText) }
        let semanticScores: [String: Float]
        if let scorer {
            semanticScores = await scorer(trimmedGoal, candidates)
        } else {
            semanticScores = await BrowserLocalSemanticEngine.shared.score(query: trimmedGoal, candidates: candidates)
        }

        let goalTokens = tokenize(trimmedGoal)
        let ranked = sections.map { section -> (section: Section, score: Float) in
            let semantic = semanticScores[section.id] ?? 0
            let lexical = lexicalOverlap(goalTokens: goalTokens, candidateText: section.summaryText)
            return (section, semantic * 0.72 + lexical * 0.28)
        }
        let chosen = ranked.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.section.startIndex < rhs.section.startIndex
        }
        .prefix(limit)
        .map(\.section)
        .sorted { $0.startIndex < $1.startIndex }

        var keptIndices = Set<Int>()
        for section in chosen {
            for index in section.startIndex..<section.endIndex {
                keptIndices.insert(index)
            }
            var ancestor = lines[section.startIndex].parentIndex
            while let parent = ancestor {
                if !keptIndices.insert(parent).inserted { break }
                ancestor = lines[parent].parentIndex
            }
        }
        let ordered = keptIndices.sorted()
        let fitted = fitLines(ordered, from: lines, maxChars: maxChars)
        return Result(
            outline: fitted.text, keptSections: chosen.count, totalSections: sections.count,
            keptElements: fitted.elements, totalElements: totalElements, truncated: fitted.truncated)
    }

    // MARK: - Actions - Outline Parsing

    private static func parseLines(_ outline: String) -> [OutlineLine] {
        guard !outline.isEmpty else { return [] }
        let rawLines = outline.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var parsed: [OutlineLine] = []
        parsed.reserveCapacity(rawLines.count)
        var stack: [(depth: Int, index: Int)] = []

        for (index, raw) in rawLines.enumerated() where !raw.isEmpty {
            let depth = raw.prefix { $0 == " " }.count
            while let top = stack.last, top.depth >= depth {
                stack.removeLast()
            }
            let parentIndex = stack.last?.index
            let trimmed = String(raw.dropFirst(depth))
            let role = extractRole(from: trimmed)
            let headingLevel = role == "heading" ? extractHeadingLevel(from: trimmed) : nil
            let hasUID = trimmed.contains("[uid=")
            let searchable = stripMetadata(from: trimmed)
            let lineIndex = parsed.count
            parsed.append(
                OutlineLine(
                    index: lineIndex, depth: depth, raw: raw, parentIndex: parentIndex, role: role,
                    headingLevel: headingLevel, hasUID: hasUID, searchableText: searchable))
            stack.append((depth, lineIndex))
            _ = index
        }
        return parsed
    }

    private static func extractRole(from trimmed: String) -> String? {
        guard trimmed.hasPrefix("- ") else { return nil }
        let rest = trimmed.dropFirst(2)
        let role = rest.prefix { !$0.isWhitespace }
        return role.isEmpty ? nil : String(role)
    }

    private static func extractHeadingLevel(from trimmed: String) -> Int? {
        guard let range = trimmed.range(of: "[level=") else { return nil }
        let digits = trimmed[range.upperBound...].prefix { $0.isNumber }
        return Int(digits)
    }

    private static func stripMetadata(from trimmed: String) -> String {
        var cleaned = trimmed
        for pattern in [#"\[uid=[^\]]+\]"#, #"\[level=\d+\]"#, #"\[href=[^\]]+\]"#, #"\[src=[^\]]+\]"#] {
            cleaned = cleaned.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        }
        return cleaned.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Actions - Section Partitioning

    private static func partitionSections(_ lines: [OutlineLine]) -> [Section] {
        var sections: [Section] = []
        var cursor = 0
        while cursor < lines.count {
            let root = lines[cursor]
            if isSectionRoot(root) {
                let end = sectionEnd(startingAt: cursor, in: lines)
                if shouldDescendIntoContainer(at: cursor, end: end, in: lines) {
                    cursor += 1
                    continue
                }
                let summary = sectionSummary(lines[cursor..<end])
                sections.append(
                    Section(id: "s\(sections.count)", startIndex: cursor, endIndex: end, summaryText: summary))
                cursor = end
            } else {
                var end = cursor + 1
                while end < lines.count, !isSectionRoot(lines[end]), lines[end].depth > 0 {
                    end += 1
                }
                let summary = sectionSummary(lines[cursor..<end])
                sections.append(
                    Section(id: "s\(sections.count)", startIndex: cursor, endIndex: end, summaryText: summary))
                cursor = end
            }
        }
        return sections
    }

    private static func shouldDescendIntoContainer(at start: Int, end: Int, in lines: [OutlineLine]) -> Bool {
        guard let role = lines[start].role, containerLandmarkRoles.contains(role), end > start + 1 else {
            return false
        }
        let childDepth = lines[start].depth + 1
        var headingCount = 0
        for index in (start + 1)..<end {
            let line = lines[index]
            if line.role == "heading" {
                headingCount += 1
                if headingCount >= 2 { return true }
            }
            if line.depth == childDepth, let childRole = line.role, containerLandmarkRoles.contains(childRole) {
                return true
            }
        }
        return false
    }

    private static func isSectionRoot(_ line: OutlineLine) -> Bool {
        if let role = line.role, sectionRoles.contains(role) { return true }
        return line.depth == 0
    }

    private static func sectionEnd(startingAt start: Int, in lines: [OutlineLine]) -> Int {
        let root = lines[start]
        var end = start + 1
        while end < lines.count {
            let current = lines[end]
            if current.depth < root.depth { break }
            if root.role == "heading" {
                if current.role == "heading",
                    let rootLevel = root.headingLevel,
                    let currentLevel = current.headingLevel,
                    currentLevel <= rootLevel
                {
                    break
                }
                if current.depth == root.depth, let role = current.role,
                    headingTerminatingRoles.contains(role)
                {
                    break
                }
            } else if current.depth == root.depth {
                break
            }
            end += 1
        }
        return end
    }

    private static func sectionSummary(_ slice: ArraySlice<OutlineLine>) -> String {
        var text = ""
        for line in slice {
            guard !line.searchableText.isEmpty else { continue }
            if !text.isEmpty { text.append(" ") }
            text.append(line.searchableText)
            if text.count >= 600 { break }
        }
        return String(text.prefix(600))
    }

    // MARK: - Actions - Scoring & Output

    private static func tokenize(_ text: String) -> Set<String> {
        Set(
            text.lowercased()
                .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
                .map(String.init)
                .filter { $0.count >= 2 })
    }

    private static func lexicalOverlap(goalTokens: Set<String>, candidateText: String) -> Float {
        guard !goalTokens.isEmpty else { return 0 }
        let candidateTokens = tokenize(candidateText)
        guard !candidateTokens.isEmpty else { return 0 }
        var hits: Float = 0
        for token in goalTokens {
            if candidateTokens.contains(token)
                || candidateTokens.contains(where: { $0.hasPrefix(token) || token.hasPrefix($0) && $0.count >= 4 })
            {
                hits += 1
            }
        }
        return hits / Float(goalTokens.count)
    }

    private static func fitLines(
        _ indices: [Int],
        from lines: [OutlineLine],
        maxChars: Int
    ) -> (text: String, elements: Int, truncated: Bool) {
        var output: [String] = []
        var length = 0
        var elements = 0
        var truncated = false
        for index in indices {
            let line = lines[index]
            let addition = line.raw.count + (output.isEmpty ? 0 : 1)
            if length + addition > maxChars {
                truncated = true
                break
            }
            output.append(line.raw)
            length += addition
            if line.hasUID { elements += 1 }
        }
        return (output.joined(separator: "\n"), elements, truncated)
    }
}
