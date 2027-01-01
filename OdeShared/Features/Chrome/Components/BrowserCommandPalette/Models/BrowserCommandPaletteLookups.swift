import Foundation

// MARK: - Types

/// One candidate local Space record passed to the on-device semantic scorer for
/// private `@local` recall.
struct BrowserLocalSemanticCandidate: Sendable {
    let recordID: UUID?
    let place: String?
    let text: String
    let profileID: UUID
    let isPrivate: Bool
    let isLocked: Bool
}

/// What the palette asks beyond the window it speaks for: the core's ranked
/// answer, the search suggestions and encyclopedia summary that answer
/// allows, the device's dictionary, whether the device is online, and the
/// pasteboard when the palette opens. Each defaults to the device's own; a
/// test or a preview replaces the ones it controls.
@MainActor
struct BrowserCommandPaletteLookups {
    // MARK: - Variables

    /// The answer to a question; nil ranks it in the window's core on a
    /// background thread.
    let answer: (@Sendable (PaletteSuggestions) async -> PaletteAnswer?)?
    /// How long after a keystroke's answer the palette waits before it
    /// fetches suggestions and a summary, so a quick typist sends none.
    let suggestionDebounce: Duration
    let suggestions: @Sendable (URL) async throws -> [String]
    /// Whether the device can reach the internet, so Shift-Return may open a
    /// search's first result rather than act as Return.
    let isOnline: () -> Bool
    /// What the device's dictionary says for a word, looked up on the device,
    /// or nil where it has nothing to say.
    let definition: @Sendable (String) async -> PaletteDefinition?
    /// Shows a word in the device's dictionary, answering whether it could.
    let showInDictionary: (String) -> Bool
    /// The encyclopedia summary a lookup the core named finds, or nil.
    let webSummary: @Sendable (PaletteWebLookup) async -> PaletteWebSummary?
    /// Only Apple’s already-installed on-device models. Never downloads or prompts.
    let translation: @Sendable (PaletteTranslationLookup) async -> PaletteTranslationResult
    /// Private typed-text previews always use Apple's on-device model directly.
    let generativeAnswer: @Sendable (PaletteGenerativeLookup) async -> PaletteGenerativeResult
    /// Optional streaming private answer port for progressive `.nonnumeric` display.
    let streamGenerativeAnswer:
        (
            @Sendable (PaletteGenerativeLookup, @escaping @Sendable (String) async -> Void) async ->
                PaletteGenerativeResult
        )?
    let generativeDebounce: Duration
    /// Local-only semantic scorer used inside `@local` for synonym/concept recall.
    let semanticMatches: @Sendable (String, [BrowserLocalSemanticCandidate]) async -> [PaletteSemanticMatch]
    /// The text on the pasteboard, read once as the palette opens.
    let pasteboard: () -> String?

    // MARK: - Initializers

    init(
        suggestionDebounce: Duration = .milliseconds(250),
        fetchSuggestions: @escaping @Sendable (URL) async throws -> [String] = { address in
            try await BrowserSearchSuggestionClient.shared.suggestions(from: address)
        },
        isOnline: @escaping () -> Bool = { BrowserNetworkPath.shared.isSatisfied },
        lookUpDefinition: @escaping @Sendable (String) async -> PaletteDefinition? = { term in
            await BrowserDictionary.definition(of: term)
        },
        showInDictionary: @escaping (String) -> Bool = { BrowserDictionary.show($0) },
        fetchWebSummary: @escaping @Sendable (PaletteWebLookup) async -> PaletteWebSummary? = { lookup in
            await BrowserWebAnswerClient.shared.summary(for: lookup)
        },
        answer: (@Sendable (PaletteSuggestions) async -> PaletteAnswer?)? = nil,
        translate: @escaping @Sendable (PaletteTranslationLookup) async -> PaletteTranslationResult = { lookup in
            await BrowserPaletteTranslationClient.shared.translate(lookup)
        },
        generativeDebounce: Duration = .milliseconds(300),
        generateAnswer: (@Sendable (PaletteGenerativeLookup) async -> PaletteGenerativeResult)? = nil,
        streamGenerativeAnswer:
            (
                @Sendable (PaletteGenerativeLookup, @escaping @Sendable (String) async -> Void) async ->
                    PaletteGenerativeResult
            )? = nil,
        semanticMatches: @escaping @Sendable (String, [BrowserLocalSemanticCandidate]) async -> [PaletteSemanticMatch] =
            BrowserCommandPaletteLookups.defaultSemanticMatches,
        readPasteboard: @escaping () -> String? = { nil }
    ) {
        self.answer = answer
        self.suggestionDebounce = suggestionDebounce
        suggestions = fetchSuggestions
        self.isOnline = isOnline
        definition = lookUpDefinition
        self.showInDictionary = showInDictionary
        webSummary = fetchWebSummary
        translation = translate
        self.generativeDebounce = generativeDebounce
        if let generateAnswer {
            generativeAnswer = generateAnswer
            self.streamGenerativeAnswer = streamGenerativeAnswer
        } else {
            generativeAnswer = { lookup in await BrowserPrivateAnswerClient.shared.answer(lookup) }
            self.streamGenerativeAnswer =
                streamGenerativeAnswer
                ?? { lookup, onPartial in
                    await BrowserPrivateAnswerClient.shared.answer(lookup, onPartial: onPartial)
                }
        }
        self.semanticMatches = semanticMatches
        pasteboard = readPasteboard
    }

    // MARK: - Actions - Local Semantic Scoring

    /// Scores `candidates` locally via `BrowserLocalSemanticEngine` (CoreML ANE
    /// pack or built-in 0-MB `NLEmbedding.sentenceEmbedding`), persisting FP16
    /// vectors only for unlocked non-private Spaces.
    nonisolated static func defaultSemanticMatches(
        query: String,
        candidates: [BrowserLocalSemanticCandidate]
    ) async -> [PaletteSemanticMatch] {
        guard !candidates.isEmpty, let queryVector = await BrowserLocalSemanticEngine.shared.embed(query) else {
            return []
        }
        let first = candidates[0]
        let stored = await BrowserSemanticIndexStore.shared.loadEntries(
            for: first.profileID, isPrivate: first.isPrivate, isLocked: first.isLocked)
        var newEntries: [BrowserSemanticIndexEntry] = []
        var matches: [PaletteSemanticMatch] = []
        for candidate in candidates {
            let urlKey = candidate.place.flatMap(BrowserSemanticIndexStore.normalizedURLKey)
            let cacheKey = urlKey ?? candidate.recordID?.uuidString ?? candidate.place ?? candidate.text
            let vector: [Float]
            if let existing = (urlKey.flatMap { stored[$0]?.vector } ?? stored[cacheKey]?.vector),
                existing.count == queryVector.count
            {
                vector = existing
            } else if let computed = await BrowserLocalSemanticEngine.shared.embed(candidate.text),
                computed.count == queryVector.count
            {
                vector = computed
                if !candidate.isPrivate && !candidate.isLocked {
                    newEntries.append(BrowserSemanticIndexEntry(key: cacheKey, updatedAt: .now, vector: computed))
                }
            } else {
                continue
            }
            let similarity = CoreMLSemanticEngine.cosineSimilarity(queryVector, vector)
            if similarity >= 0.25 {
                matches.append(
                    PaletteSemanticMatch(
                        recordID: candidate.recordID, place: candidate.place, score: Double(min(1, similarity))))
            }
        }
        if !newEntries.isEmpty {
            await BrowserSemanticIndexStore.shared.upsert(
                newEntries, for: first.profileID, isPrivate: first.isPrivate, isLocked: first.isLocked)
        }
        return matches.sorted { $0.score > $1.score }.prefix(12).map { $0 }
    }
}
