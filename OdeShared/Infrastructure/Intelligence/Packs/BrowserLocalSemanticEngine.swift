import Accelerate
import Foundation
import NaturalLanguage

// MARK: - Types

/// Unified local semantic embedding and scoring engine. Uses the opt-in
/// downloaded CoreML/ANE Semantic & DOM Pack (`MLComputeUnits.cpuAndNeuralEngine`)
/// when installed, and seamlessly falls back to Apple's built-in 0-MB
/// `NLEmbedding.sentenceEmbedding` when no pack is installed.
actor BrowserLocalSemanticEngine {
    // MARK: - Types

    enum Backend: String, Equatable, Sendable {
        case coreMLANE
        case appleNLEmbedding
    }

    // MARK: - Static Variables

    static let shared = BrowserLocalSemanticEngine()
    private static let maximumCachedVectors = 512

    // MARK: - Variables

    private let installer: BrowserIntelligencePackInstaller
    private let lifecycle: BrowserIntelligencePackLifecycle
    private var vectorCache: [String: [Float]] = [:]
    private var cacheOrder: [String] = []

    // MARK: - Initializers

    init(
        installer: BrowserIntelligencePackInstaller = .shared,
        lifecycle: BrowserIntelligencePackLifecycle = .shared
    ) {
        self.installer = installer
        self.lifecycle = lifecycle
    }

    // MARK: - Actions - Backend

    /// Which local backend is currently active for embeddings.
    func activeBackend() async -> Backend {
        await installer.installedAssets(for: .semanticANE) != nil ? .coreMLANE : .appleNLEmbedding
    }

    func clearCache() {
        vectorCache.removeAll()
        cacheOrder.removeAll()
    }

    // MARK: - Actions - Embedding & Scoring

    /// Computes an L2-normalized semantic vector for `text`, or nil if no local
    /// embedding backend can encode the text.
    func embed(_ text: String) async -> [Float]? {
        let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return nil }
        if let cached = vectorCache[normalized] { return cached }

        let vector: [Float]?
        if let coreMLVector = await embedWithCoreMLPack(normalized) {
            vector = coreMLVector
        } else {
            vector = Self.embedWithNaturalLanguage(normalized)
        }
        if let vector {
            remember(vector, for: normalized)
        }
        return vector
    }

    /// Scores `candidates` against `query` locally, returning cosine similarity
    /// scores in `[0, 1]` keyed by candidate `id`.
    func score(
        query: String,
        candidates: [(id: String, text: String)]
    ) async -> [String: Float] {
        guard !candidates.isEmpty, let queryVector = await embed(query) else { return [:] }
        var results: [String: Float] = [:]
        results.reserveCapacity(candidates.count)
        for candidate in candidates {
            guard let candidateVector = await embed(candidate.text),
                candidateVector.count == queryVector.count
            else { continue }
            let raw = CoreMLSemanticEngine.cosineSimilarity(queryVector, candidateVector)
            let clamped = max(0, min(1, raw))
            results[candidate.id] = clamped
        }
        return results
    }

    // MARK: - Actions - CoreML & NaturalLanguage Backends

    private func embedWithCoreMLPack(_ text: String) async -> [Float]? {
        guard let assets = await installer.installedAssets(for: .semanticANE) else { return nil }
        let pack = BrowserIntelligencePackID.semanticANE
        guard
            let engine = try? await lifecycle.acquire(
                pack,
                loader: {
                    try CoreMLSemanticEngine(
                        compiledModelURL: assets.modelURL,
                        vocabularyURL: assets.vocabularyURL,
                        embeddingDimension: pack.embeddingDimension,
                        maxTokenCount: pack.maxTokenCount)
                })
        else { return nil }
        return try? engine.embed(text)
    }

    /// Built-in 0-MB Apple `NLEmbedding.sentenceEmbedding` fallback (falling
    /// back to averaged `NLEmbedding.wordEmbedding` if sentence embeddings are
    /// unavailable for the detected language).
    nonisolated static func embedWithNaturalLanguage(_ text: String) -> [Float]? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        let preferredLanguage = recognizer.dominantLanguage ?? .english

        if let sentence = NLEmbedding.sentenceEmbedding(for: preferredLanguage)
            ?? NLEmbedding.sentenceEmbedding(for: .english),
            let raw = sentence.vector(for: text)
        {
            return CoreMLSemanticEngine.l2Normalize(raw.map(Float.init))
        }
        guard
            let words = NLEmbedding.wordEmbedding(for: preferredLanguage)
                ?? NLEmbedding.wordEmbedding(for: .english)
        else { return nil }
        return averageWordEmbedding(for: text, using: words)
    }

    private nonisolated static func averageWordEmbedding(for text: String, using embedding: NLEmbedding) -> [Float]? {
        let tokens = text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        var sum = [Float](repeating: 0, count: embedding.dimension)
        var count: Float = 0
        for token in tokens {
            guard let vec = embedding.vector(for: token) else { continue }
            for index in 0..<sum.count {
                sum[index] += Float(vec[index])
            }
            count += 1
        }
        guard count > 0 else { return nil }
        return CoreMLSemanticEngine.l2Normalize(sum)
    }

    private func remember(_ vector: [Float], for key: String) {
        if vectorCache[key] == nil {
            cacheOrder.append(key)
        }
        vectorCache[key] = vector
        while cacheOrder.count > Self.maximumCachedVectors {
            let oldest = cacheOrder.removeFirst()
            vectorCache.removeValue(forKey: oldest)
        }
    }
}
