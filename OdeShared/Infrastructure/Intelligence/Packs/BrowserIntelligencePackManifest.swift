import CryptoKit
import Foundation

// MARK: - Types

/// Self-describing fixed set of optional, browser-downloaded on-device
/// intelligence packs. Adding a pack adds one static instance here.
struct BrowserIntelligencePackID: Hashable, Sendable {
    // MARK: - Static Variables

    static let semanticANE = BrowserIntelligencePackID(
        name: "semantic-ane",
        title: "Enhanced Local AI Pack",
        modelFilename: "semantic.mlpackage",
        vocabularyFilename: "vocab.txt",
        llmFilename: "web-synthesis.gguf",
        embeddingDimension: 384,
        maxTokenCount: 128
    )

    static let enhancedLocalAI = BrowserIntelligencePackID(
        name: "enhanced-local-ai",
        title: "Enhanced Local AI Pack",
        modelFilename: "semantic.mlpackage",
        vocabularyFilename: "vocab.txt",
        llmFilename: "web-synthesis.gguf",
        embeddingDimension: 384,
        maxTokenCount: 128
    )

    static let all: [BrowserIntelligencePackID] = [semanticANE, enhancedLocalAI]

    // MARK: - Variables

    let name: String
    let title: String
    let modelFilename: String
    let vocabularyFilename: String
    let llmFilename: String?
    let embeddingDimension: Int
    let maxTokenCount: Int

    // MARK: - Actions - Lookup

    static func named(_ name: String) -> BrowserIntelligencePackID? {
        all.first { $0.name == name }
    }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.name == rhs.name }

    func hash(into hasher: inout Hasher) { hasher.combine(name) }
}

extension BrowserIntelligencePackID: Codable {
    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let found = Self.named(raw) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unknown intelligence pack: \(raw)")
        }
        self = found
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(name)
    }
}

/// Errors thrown while fetching, verifying, unpacking, or installing an
/// optional on-device intelligence pack.
enum BrowserIntelligencePackFailure: LocalizedError, Equatable, Sendable {
    case missingSigningKey
    case invalidSignature
    case unsupportedArchitecture(String)
    case unsupportedOSVersion(String)
    case disallowedDownloadURL
    case invalidArchiveSize
    case archiveDigestMismatch
    case unsafeArchiveEntry(String)
    case missingExpectedFile(String)
    case unexpectedArchiveFile(String)
    case fileDigestMismatch(String)
    case downloadFailed(Int)
    case modelCompilationFailed(String)

    var errorDescription: String? {
        switch self {
        case .missingSigningKey:
            String(localized: "Ode’s verification key isn’t available in this build.")
        case .invalidSignature:
            String(localized: "The intelligence pack’s signature couldn’t be verified.")
        case .unsupportedArchitecture:
            String(localized: "This intelligence pack requires Apple silicon.")
        case .unsupportedOSVersion(let required):
            String(localized: "This intelligence pack requires OS version \(required) or later.")
        case .disallowedDownloadURL:
            String(localized: "The intelligence pack download address isn’t trusted.")
        case .invalidArchiveSize:
            String(localized: "The intelligence pack’s size didn’t match its manifest.")
        case .archiveDigestMismatch:
            String(localized: "The downloaded intelligence pack was corrupted or modified.")
        case .unsafeArchiveEntry:
            String(localized: "The intelligence pack contained an unsafe file path or link.")
        case .missingExpectedFile(let path):
            String(localized: "The intelligence pack is missing \(path).")
        case .unexpectedArchiveFile(let path):
            String(localized: "The intelligence pack contained an unlisted file (\(path)).")
        case .fileDigestMismatch(let path):
            String(localized: "The file \(path) didn’t match its expected checksum.")
        case .downloadFailed(let status):
            String(localized: "Download failed with HTTP status \(status).")
        case .modelCompilationFailed:
            String(localized: "The downloaded model couldn’t be compiled for Apple Neural Engine.")
        }
    }
}

/// Persisted receipt written atomically into an installed pack directory.
struct BrowserIntelligencePackReceipt: Codable, Equatable, Sendable {
    let packID: BrowserIntelligencePackID
    let version: String
    let installedAt: Date
    let sizeBytes: Int64
    let archiveSHA256: String
    let compiledModelRelativePath: String
    let vocabularyRelativePath: String
    let llmRelativePath: String?
    let files: [BrowserIntelligencePackManifest.FileEntry]

    init(
        packID: BrowserIntelligencePackID,
        version: String,
        installedAt: Date,
        sizeBytes: Int64,
        archiveSHA256: String,
        compiledModelRelativePath: String,
        vocabularyRelativePath: String,
        llmRelativePath: String? = nil,
        files: [BrowserIntelligencePackManifest.FileEntry]
    ) {
        self.packID = packID
        self.version = version
        self.installedAt = installedAt
        self.sizeBytes = sizeBytes
        self.archiveSHA256 = archiveSHA256
        self.compiledModelRelativePath = compiledModelRelativePath
        self.vocabularyRelativePath = vocabularyRelativePath
        self.llmRelativePath = llmRelativePath
        self.files = files
    }
}

/// Optional detached-signature envelope wrapping raw manifest JSON bytes.
struct BrowserIntelligencePackSignedEnvelope: Codable, Equatable, Sendable {
    let manifest: Data
    let signature: String

    /// Verifies the detached Ed25519 signature over the exact manifest bytes
    /// and decodes the manifest.
    func verifiedManifest(using publicKey: Curve25519.Signing.PublicKey) throws -> BrowserIntelligencePackManifest {
        guard let signatureData = Data(base64Encoded: signature),
            publicKey.isValidSignature(signatureData, for: manifest)
        else {
            throw BrowserIntelligencePackFailure.invalidSignature
        }
        return try JSONDecoder().decode(BrowserIntelligencePackManifest.self, from: manifest)
    }
}

/// Signed, typed manifest describing one downloadable on-device CoreML pack.
struct BrowserIntelligencePackManifest: Codable, Equatable, Sendable {
    // MARK: - Types

    struct FileEntry: Codable, Equatable, Sendable {
        let path: String
        let sha256: String
        let sizeBytes: Int64
    }

    // MARK: - Static Variables

    static let requiredArchitecture = "arm64"
    static let maximumArchiveBytes: Int64 = 2_048 * 1_024 * 1_024
    static let defaultAllowedHosts: Set<String> = [
        "odebrowser.com",
        "cdn.odebrowser.com",
        "downloads.odebrowser.com",
        "github.com",
        "objects.githubusercontent.com",
        "release-assets.githubusercontent.com",
    ]

    // MARK: - Variables

    let version: String
    let minOSVersion: String
    let architecture: String
    let packID: BrowserIntelligencePackID
    let downloadURL: URL
    let archiveSHA256: String
    let sizeBytes: Int64
    let files: [FileEntry]
    let signature: String

    // MARK: - Actions - Verification

    /// Deterministic UTF-8 signing payload covering every manifest field except
    /// `signature`, sorted by file path so signatures never depend on JSON key
    /// order.
    func canonicalSigningPayload() -> Data {
        var lines = [
            "ode-intelligence-manifest-v1",
            "version:\(version)",
            "minOSVersion:\(minOSVersion)",
            "architecture:\(architecture)",
            "packID:\(packID.name)",
            "downloadURL:\(downloadURL.absoluteString)",
            "archiveSHA256:\(archiveSHA256.lowercased())",
            "sizeBytes:\(sizeBytes)",
        ]
        for file in files.sorted(by: { $0.path < $1.path }) {
            lines.append("file:\(file.path)|\(file.sha256.lowercased())|\(file.sizeBytes)")
        }
        return Data(lines.joined(separator: "\n").utf8)
    }

    /// Verifies the manifest's Ed25519 signature using `publicKey`.
    func verifySignature(using publicKey: Curve25519.Signing.PublicKey) -> Bool {
        guard let signatureData = Data(base64Encoded: signature) else { return false }
        return publicKey.isValidSignature(signatureData, for: canonicalSigningPayload())
    }

    /// Validates architecture, OS version, HTTPS host trust, archive bounds,
    /// and per-file paths and digests before any download or disk write.
    func validateMetadata(
        allowedHosts: Set<String> = Self.defaultAllowedHosts,
        currentOSVersion: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion
    ) throws {
        guard architecture == Self.requiredArchitecture else {
            throw BrowserIntelligencePackFailure.unsupportedArchitecture(architecture)
        }
        guard Self.satisfies(minimum: minOSVersion, current: currentOSVersion) else {
            throw BrowserIntelligencePackFailure.unsupportedOSVersion(minOSVersion)
        }
        guard Self.isAllowedDownloadURL(downloadURL, allowedHosts: allowedHosts) else {
            throw BrowserIntelligencePackFailure.disallowedDownloadURL
        }
        guard sizeBytes > 0, sizeBytes <= Self.maximumArchiveBytes else {
            throw BrowserIntelligencePackFailure.invalidArchiveSize
        }
        guard Self.isValidSHA256Hex(archiveSHA256) else {
            throw BrowserIntelligencePackFailure.archiveDigestMismatch
        }
        guard !files.isEmpty else {
            throw BrowserIntelligencePackFailure.missingExpectedFile(packID.modelFilename)
        }
        var seenPaths = Set<String>()
        for entry in files {
            guard Self.isSafeRelativePath(entry.path), seenPaths.insert(entry.path).inserted else {
                throw BrowserIntelligencePackFailure.unsafeArchiveEntry(entry.path)
            }
            guard entry.sizeBytes >= 0, Self.isValidSHA256Hex(entry.sha256) else {
                throw BrowserIntelligencePackFailure.fileDigestMismatch(entry.path)
            }
        }
    }

    static func isAllowedDownloadURL(_ url: URL, allowedHosts: Set<String> = defaultAllowedHosts) -> Bool {
        guard url.scheme?.lowercased() == "https",
            url.user == nil, url.password == nil,
            let host = url.host?.lowercased(), !host.isEmpty
        else { return false }
        return allowedHosts.contains(host)
    }

    static func isSafeRelativePath(_ path: String) -> Bool {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.hasPrefix("\\"),
            !path.contains("\\"), !path.contains("\0")
        else { return false }
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !components.isEmpty else { return false }
        return !components.contains { $0.isEmpty || $0 == "." || $0 == ".." }
    }

    static func isValidSHA256Hex(_ hex: String) -> Bool {
        hex.count == 64 && hex.allSatisfy { $0.isHexDigit }
    }

    static func sha256Hex(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func satisfies(minimum: String, current: OperatingSystemVersion) -> Bool {
        let parts = minimum.split(separator: ".").compactMap { Int($0) }
        guard !parts.isEmpty else { return false }
        let reqMajor = parts[0]
        let reqMinor = parts.count > 1 ? parts[1] : 0
        let reqPatch = parts.count > 2 ? parts[2] : 0
        if current.majorVersion != reqMajor { return current.majorVersion > reqMajor }
        if current.minorVersion != reqMinor { return current.minorVersion > reqMinor }
        return current.patchVersion >= reqPatch
    }
}
