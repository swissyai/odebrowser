import Accelerate
import CoreML
import Foundation

// MARK: - Types

/// Pure-Swift WordPiece / Unigram subword tokenizer that converts UTF-8 text
/// into fixed-length `input_ids` and `attention_mask` sequences for CoreML
/// sentence-embedding models without third-party dependencies.
struct CoreMLSemanticTokenizer: Sendable {
    // MARK: - Static Variables

    private static let clsTokens = ["[CLS]", "<s>"]
    private static let sepTokens = ["[SEP]", "</s>"]
    private static let padTokens = ["[PAD]", "<pad>"]
    private static let unkTokens = ["[UNK]", "<unk>"]

    // MARK: - Variables

    let maxTokenCount: Int
    private let vocabulary: [String: Int32]
    private let clsID: Int32
    private let sepID: Int32
    private let padID: Int32
    private let unkID: Int32
    private let usesSentencePiecePrefix: Bool

    // MARK: - Initializers

    init(vocabularyURL: URL, maxTokenCount: Int = 128) throws {
        let content = try String(contentsOf: vocabularyURL, encoding: .utf8)
        self.init(vocabularyText: content, maxTokenCount: maxTokenCount)
    }

    init(vocabularyText: String, maxTokenCount: Int = 128) {
        self.maxTokenCount = max(8, maxTokenCount)
        var map: [String: Int32] = [:]
        var hasSentencePiece = false
        for (index, rawLine) in vocabularyText.split(whereSeparator: \.isNewline).enumerated() {
            let token = String(rawLine)
            if map[token] == nil {
                map[token] = Int32(index)
                if token.hasPrefix("\u{2581}") { hasSentencePiece = true }
            }
        }
        vocabulary = map
        usesSentencePiecePrefix = hasSentencePiece
        padID = Self.padTokens.compactMap { map[$0] }.first ?? 0
        unkID = Self.unkTokens.compactMap { map[$0] }.first ?? 100
        clsID = Self.clsTokens.compactMap { map[$0] }.first ?? 101
        sepID = Self.sepTokens.compactMap { map[$0] }.first ?? 102
    }

    // MARK: - Actions - Tokenizing

    /// Encodes `text` into `(inputIDs, attentionMask)` padded or truncated to
    /// `maxTokenCount`.
    func encode(_ text: String) -> (inputIDs: [Int32], attentionMask: [Int32]) {
        let words = splitBasicTokens(text.lowercased())
        var ids: [Int32] = [clsID]
        let payloadLimit = maxTokenCount - 2
        for word in words {
            let subwords = tokenizeWord(word)
            for tokenID in subwords {
                guard ids.count - 1 < payloadLimit else { break }
                ids.append(tokenID)
            }
            if ids.count - 1 >= payloadLimit { break }
        }
        ids.append(sepID)
        let activeCount = ids.count
        var mask = Array(repeating: Int32(1), count: activeCount)
        if activeCount < maxTokenCount {
            let padding = maxTokenCount - activeCount
            ids.append(contentsOf: repeatElement(padID, count: padding))
            mask.append(contentsOf: repeatElement(Int32(0), count: padding))
        }
        return (ids, mask)
    }

    private func splitBasicTokens(_ text: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        for scalar in text.unicodeScalars {
            if CharacterSet.whitespacesAndNewlines.contains(scalar) {
                if !current.isEmpty {
                    tokens.append(current)
                    current = ""
                }
            } else if CharacterSet.punctuationCharacters.contains(scalar) {
                if !current.isEmpty {
                    tokens.append(current)
                    current = ""
                }
                tokens.append(String(scalar))
            } else {
                current.unicodeScalars.append(scalar)
            }
        }
        if !current.isEmpty { tokens.append(current) }
        return tokens
    }

    private func tokenizeWord(_ word: String) -> [Int32] {
        let prefixed = usesSentencePiecePrefix ? "\u{2581}\(word)" : word
        if let direct = vocabulary[prefixed] { return [direct] }
        if usesSentencePiecePrefix, let bare = vocabulary[word] { return [bare] }

        let chars = Array(word)
        var result: [Int32] = []
        var start = 0
        while start < chars.count {
            var end = chars.count
            var matched: Int32?
            while start < end {
                let piece = String(chars[start..<end])
                let candidate: String
                if start == 0 {
                    candidate = usesSentencePiecePrefix ? "\u{2581}\(piece)" : piece
                } else {
                    candidate = usesSentencePiecePrefix ? piece : "##\(piece)"
                }
                if let id = vocabulary[candidate] {
                    matched = id
                    break
                }
                end -= 1
            }
            guard let id = matched else { return [unkID] }
            result.append(id)
            start = end
        }
        return result.isEmpty ? [unkID] : result
    }
}

/// ANE-targeted CoreML sentence embedding engine managed by
/// `BrowserIntelligencePackLifecycle` so its memory is released when idle.
final class CoreMLSemanticEngine: BrowserIntelligenceResidentResource, @unchecked Sendable {
    // MARK: - Variables

    private let lock = NSLock()
    private var model: MLModel?
    private let tokenizer: CoreMLSemanticTokenizer
    let embeddingDimension: Int

    // MARK: - Initializers

    init(compiledModelURL: URL, vocabularyURL: URL, embeddingDimension: Int = 384, maxTokenCount: Int = 128) throws {
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .cpuAndNeuralEngine
        self.model = try MLModel(contentsOf: compiledModelURL, configuration: configuration)
        self.tokenizer = try CoreMLSemanticTokenizer(vocabularyURL: vocabularyURL, maxTokenCount: maxTokenCount)
        self.embeddingDimension = embeddingDimension
    }

    // MARK: - Actions - Lifecycle

    func release() {
        lock.withLock {
            model = nil
        }
    }

    // MARK: - Actions - Embedding

    /// Computes an L2-normalized embedding vector for `text` on the Apple Neural
    /// Engine / CPU, returning nil if the engine has been evicted.
    func embed(_ text: String) throws -> [Float]? {
        let liveModel = lock.withLock { model }
        guard let liveModel else { return nil }
        let (inputIDs, attentionMask) = tokenizer.encode(text)
        let inputIDsArray = try Self.makeInt32Matrix(inputIDs)
        let attentionArray = try Self.makeInt32Matrix(attentionMask)
        let provider = try MLDictionaryFeatureProvider(dictionary: [
            "input_ids": MLFeatureValue(multiArray: inputIDsArray),
            "attention_mask": MLFeatureValue(multiArray: attentionArray),
        ])
        let output = try liveModel.prediction(from: provider)
        guard let tensor = Self.firstEmbeddingArray(in: output) else { return nil }
        let raw = Self.extractEmbedding(from: tensor, attentionMask: attentionMask)
        return Self.l2Normalize(raw)
    }

    // MARK: - Actions - Vector Math

    /// L2-normalizes `vector` using Accelerate (`vDSP`).
    static func l2Normalize(_ vector: [Float]) -> [Float] {
        guard !vector.isEmpty else { return [] }
        var sumSquares: Float = 0
        vDSP_svesq(vector, 1, &sumSquares, vDSP_Length(vector.count))
        let norm = sqrtf(sumSquares)
        guard norm > 1e-12 else { return vector }
        var divisor = norm
        var normalized = [Float](repeating: 0, count: vector.count)
        vDSP_vsdiv(vector, 1, &divisor, &normalized, 1, vDSP_Length(vector.count))
        return normalized
    }

    /// Cosine similarity between two L2-normalized vectors using Accelerate (`vDSP`).
    static func cosineSimilarity(_ lhs: [Float], _ rhs: [Float]) -> Float {
        let count = min(lhs.count, rhs.count)
        guard count > 0 else { return 0 }
        var dot: Float = 0
        vDSP_dotpr(lhs, 1, rhs, 1, &dot, vDSP_Length(count))
        return max(-1, min(1, dot))
    }

    // MARK: - Actions - Tensor Helpers

    private static func makeInt32Matrix(_ values: [Int32]) throws -> MLMultiArray {
        let array = try MLMultiArray(shape: [1, NSNumber(value: values.count)], dataType: .int32)
        let pointer = array.dataPointer.bindMemory(to: Int32.self, capacity: values.count)
        values.withUnsafeBufferPointer { source in
            if let base = source.baseAddress {
                pointer.update(from: base, count: values.count)
            }
        }
        return array
    }

    private static func firstEmbeddingArray(in output: any MLFeatureProvider) -> MLMultiArray? {
        for preferred in ["sentence_embedding", "embeddings", "last_hidden_state", "output"] {
            if let array = output.featureValue(for: preferred)?.multiArrayValue {
                return array
            }
        }
        for name in output.featureNames {
            if let array = output.featureValue(for: name)?.multiArrayValue {
                return array
            }
        }
        return nil
    }

    private static func extractEmbedding(from array: MLMultiArray, attentionMask: [Int32]) -> [Float] {
        let dims = array.shape.map(\.intValue)
        if dims.count == 2 {
            let width = dims[1]
            return (0..<width).map { array[[0, NSNumber(value: $0)]].floatValue }
        }
        if dims.count == 3 {
            // Mean-pool token embeddings masked by `attentionMask`.
            let seqLen = min(dims[1], attentionMask.count)
            let hidden = dims[2]
            var pooled = [Float](repeating: 0, count: hidden)
            var activeTokens: Float = 0
            for token in 0..<seqLen where attentionMask[token] != 0 {
                activeTokens += 1
                for dim in 0..<hidden {
                    pooled[dim] += array[[0, NSNumber(value: token), NSNumber(value: dim)]].floatValue
                }
            }
            if activeTokens > 0 {
                var count = activeTokens
                vDSP_vsdiv(pooled, 1, &count, &pooled, 1, vDSP_Length(hidden))
            }
            return pooled
        }
        return (0..<array.count).map { array[$0].floatValue }
    }
}
