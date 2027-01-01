import CoreML
import CryptoKit
import Darwin
import Foundation

// MARK: - Types

/// Current installation state for one optional intelligence pack.
enum BrowserIntelligencePackStatus: Equatable, Sendable {
    case notInstalled
    case downloading(progress: Double)
    case verifying
    case compiling
    case installed(BrowserIntelligencePackReceipt)
    case failed(String)
}

/// Downloads, cryptographically verifies, compiles, and atomically installs
/// optional CoreML/ANE intelligence packs into Application Support without
/// adding any weight to `Ode.app`.
actor BrowserIntelligencePackInstaller {
    // MARK: - Types

    /// Refuses redirects to non-HTTPS or untrusted hosts during downloads.
    private final class RedirectValidator: NSObject, URLSessionTaskDelegate, Sendable {
        let allowedHosts: Set<String>

        init(allowedHosts: Set<String>) {
            self.allowedHosts = allowedHosts
        }

        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest
        ) async -> URLRequest? {
            guard let url = request.url,
                BrowserIntelligencePackManifest.isAllowedDownloadURL(url, allowedHosts: allowedHosts)
            else { return nil }
            return request
        }
    }

    // MARK: - Static Variables

    static let shared = BrowserIntelligencePackInstaller()
    static let requestTimeout: TimeInterval = 120
    static let downloadResourceTimeout: TimeInterval = 1_800
    static let receiptFilename = "receipt.json"
    static let seededArchiveHashKey = "crest.intelligence.seeded-pack-sha256"
    static let seedDirectoryName = "SeedPacks"
    static let seedManifestFilename = "manifest-v1.json"

    private static let tarBlockSize = 512
    private static let streamChunkSize = 1_048_576
    private static let maxInMemoryZlibBytes: Int64 = 64 * 1_024 * 1_024
    private static let unifiedPackOrder: [BrowserIntelligencePackID] = [.enhancedLocalAI, .semanticANE]

    // MARK: - Variables

    private let baseDirectory: URL
    private let publicKeyProvider: @Sendable () -> Curve25519.Signing.PublicKey?
    private let allowedHosts: Set<String>
    private let lifecycle: BrowserIntelligencePackLifecycle
    private let modelCompiler: @Sendable (URL) async throws -> URL
    private let session: URLSession
    private let redirectValidator: RedirectValidator
    private var statuses: [BrowserIntelligencePackID: BrowserIntelligencePackStatus] = [:]

    // MARK: - Initializers

    init(
        baseDirectory: URL = BrowserIntelligencePackInstaller.defaultBaseDirectory(),
        publicKey: Curve25519.Signing.PublicKey? = nil,
        allowedHosts: Set<String> = BrowserIntelligencePackManifest.defaultAllowedHosts,
        lifecycle: BrowserIntelligencePackLifecycle = .shared,
        modelCompiler: @escaping @Sendable (URL) async throws -> URL = { url in
            try await MLModel.compileModel(at: url)
        }
    ) {
        self.baseDirectory = baseDirectory
        if let publicKey {
            self.publicKeyProvider = { publicKey }
        } else {
            self.publicKeyProvider = Self.bundlePublicKey
        }
        self.allowedHosts = allowedHosts
        self.lifecycle = lifecycle
        self.modelCompiler = modelCompiler
        self.redirectValidator = RedirectValidator(allowedHosts: allowedHosts)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = Self.requestTimeout
        configuration.timeoutIntervalForResource = Self.downloadResourceTimeout
        self.session = URLSession(configuration: configuration)
    }

    // MARK: - Actions - Paths & Status

    nonisolated static func defaultBaseDirectory() -> URL {
        let env = ProcessInfo.processInfo.environment
        if env["ODE_ISOLATED_SESSION"] == "1" || env["XCTestConfigurationFilePath"] != nil {
            return FileManager.default.temporaryDirectory
                .appendingPathComponent(
                    "ode-isolated-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true
                )
                .appendingPathComponent("Intelligence", isDirectory: true)
        }
        let appSupport =
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return
            appSupport
            .appendingPathComponent(ProductIdentity.storageDirectoryName, isDirectory: true)
            .appendingPathComponent("Intelligence", isDirectory: true)
    }

    nonisolated static func bundlePublicKey() -> Curve25519.Signing.PublicKey? {
        guard let encoded = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String,
            let raw = Data(base64Encoded: encoded.trimmingCharacters(in: .whitespacesAndNewlines)),
            let key = try? Curve25519.Signing.PublicKey(rawRepresentation: raw)
        else { return nil }
        return key
    }

    func installedDirectory(for packID: BrowserIntelligencePackID) -> URL {
        baseDirectory
            .appendingPathComponent("Installed", isDirectory: true)
            .appendingPathComponent(packID.name, isDirectory: true)
    }

    func stagingRootDirectory() -> URL {
        baseDirectory.appendingPathComponent("Staging", isDirectory: true)
    }

    /// Reads the persisted receipt for `packID` if installed and intact on disk.
    func receipt(for packID: BrowserIntelligencePackID) -> BrowserIntelligencePackReceipt? {
        let url = installedDirectory(for: packID).appendingPathComponent(Self.receiptFilename)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(BrowserIntelligencePackReceipt.self, from: data)
    }

    /// Current status of `packID` for Settings UI and runtime loaders.
    func status(for packID: BrowserIntelligencePackID) -> BrowserIntelligencePackStatus {
        if let active = statuses[packID] { return active }
        if let receipt = receipt(for: packID) { return .installed(receipt) }
        return .notInstalled
    }

    /// Installed URLs for the compiled CoreML model and vocabulary, or nil when
    /// `packID` is not installed.
    func installedAssets(for packID: BrowserIntelligencePackID) -> (modelURL: URL, vocabularyURL: URL)? {
        guard let receipt = receipt(for: packID) else { return nil }
        let root = installedDirectory(for: packID)
        let modelURL = root.appendingPathComponent(receipt.compiledModelRelativePath)
        let vocabURL = root.appendingPathComponent(receipt.vocabularyRelativePath)
        guard FileManager.default.fileExists(atPath: modelURL.path),
            FileManager.default.fileExists(atPath: vocabURL.path)
        else { return nil }
        return (modelURL, vocabURL)
    }

    /// Resolves installed CoreML semantic assets from either the unified
    /// Enhanced Local AI Pack or the legacy Semantic & DOM Pack.
    func installedSemanticAssets() -> (packID: BrowserIntelligencePackID, modelURL: URL, vocabularyURL: URL)? {
        for packID in Self.unifiedPackOrder {
            if let assets = installedAssets(for: packID) {
                return (packID, assets.modelURL, assets.vocabularyURL)
            }
        }
        return nil
    }

    /// Resolves the installed local GGUF model URL if the Enhanced Local AI
    /// Pack includes `web-synthesis.gguf`.
    func installedLLMURL(for packID: BrowserIntelligencePackID? = nil) -> URL? {
        let candidates = packID.map { [$0] } ?? Self.unifiedPackOrder
        for candidate in candidates {
            guard let receipt = receipt(for: candidate), let llmRelativePath = receipt.llmRelativePath else { continue }
            let llmURL = installedDirectory(for: candidate).appendingPathComponent(llmRelativePath)
            if FileManager.default.fileExists(atPath: llmURL.path) {
                return llmURL
            }
        }
        return nil
    }

    /// Combined status for the unified Enhanced Local AI Pack row in Settings.
    func unifiedStatus() -> BrowserIntelligencePackStatus {
        for packID in Self.unifiedPackOrder {
            let current = status(for: packID)
            if case .notInstalled = current { continue }
            return current
        }
        return .notInstalled
    }

    // MARK: - Actions - Install & Remove

    /// Verifies and installs a bundled pack from `Contents/Resources/SeedPacks`
    /// once per archive hash on fresh Enhanced Local AI installs, respecting
    /// any subsequent user removal or explicit intelligence toggle choice.
    @discardableResult
    func seedBundledPackIfNeeded(
        bundle: Bundle = .main,
        defaultsSuiteName: String? = nil
    ) async -> Bool {
        guard let seedDirectory = bundle.resourceURL?.appendingPathComponent(Self.seedDirectoryName, isDirectory: true)
        else { return false }
        return await seedBundledPackIfNeeded(seedDirectory: seedDirectory, defaultsSuiteName: defaultsSuiteName)
    }

    /// Verifies and installs a bundled pack from `seedDirectory` once per
    /// `archiveSHA256`, skipping if already seeded or if no seed is present.
    @discardableResult
    func seedBundledPackIfNeeded(
        seedDirectory: URL,
        defaultsSuiteName: String? = nil
    ) async -> Bool {
        let defaults = defaultsSuiteName.flatMap(UserDefaults.init(suiteName:)) ?? .standard
        let manifestURL = seedDirectory.appendingPathComponent(Self.seedManifestFilename)
        guard FileManager.default.fileExists(atPath: manifestURL.path),
            let manifestData = try? Data(contentsOf: manifestURL),
            let manifest = try? decodeVerifiedManifest(from: manifestData)
        else { return false }

        let hash = manifest.archiveSHA256.lowercased()
        if defaults.string(forKey: Self.seededArchiveHashKey) == hash {
            return false
        }
        if let existing = receipt(for: manifest.packID), existing.archiveSHA256.lowercased() == hash {
            defaults.set(hash, forKey: Self.seededArchiveHashKey)
            return false
        }
        guard let archiveURL = resolveSeedArchiveURL(in: seedDirectory, for: manifest),
            (try? await install(manifest: manifest, archiveFileURL: archiveURL)) != nil
        else { return false }

        defaults.set(hash, forKey: Self.seededArchiveHashKey)
        if defaults.object(forKey: BrowserIntelligencePreference.enabledKey) == nil {
            defaults.set(true, forKey: BrowserIntelligencePreference.enabledKey)
            defaults.set(
                BrowserIntelligencePreference.Choice.enhancedLocal.name,
                forKey: BrowserIntelligencePreference.providerKey)
        }
        return true
    }

    private func resolveSeedArchiveURL(in seedDirectory: URL, for manifest: BrowserIntelligencePackManifest) -> URL? {
        let candidates = [
            manifest.downloadURL.lastPathComponent,
            "\(manifest.packID.name).tar",
            "enhanced-local-ai.tar",
            "semantic-ane.tar",
        ]
        for filename in candidates where !filename.isEmpty && !filename.contains("/") {
            let url = seedDirectory.appendingPathComponent(filename)
            if FileManager.default.fileExists(atPath: url.path) {
                return url
            }
        }
        return nil
    }

    /// Fetches the signed manifest from `manifestURL`, downloads its archive
    /// over an ephemeral HTTPS session, verifies Ed25519 + SHA-256 + safe paths,
    /// compiles for ANE, and installs atomically.
    @discardableResult
    func downloadAndInstall(
        manifestURL: URL = ProductIdentity.intelligenceManifestURL,
        packID: BrowserIntelligencePackID = .semanticANE
    ) async throws -> BrowserIntelligencePackReceipt {
        statuses[packID] = .downloading(progress: 0)
        do {
            guard BrowserIntelligencePackManifest.isAllowedDownloadURL(manifestURL, allowedHosts: allowedHosts) else {
                throw BrowserIntelligencePackFailure.disallowedDownloadURL
            }
            let manifestData = try await fetchData(from: manifestURL)
            let manifest = try decodeVerifiedManifest(from: manifestData)
            guard manifest.packID == packID || Self.unifiedPackOrder.contains(manifest.packID) else {
                throw BrowserIntelligencePackFailure.invalidSignature
            }
            statuses[packID] = .downloading(progress: 0.2)
            let downloadedArchiveURL = try await downloadFile(from: manifest.downloadURL)
            defer { try? FileManager.default.removeItem(at: downloadedArchiveURL) }
            statuses[packID] = .downloading(progress: 1.0)
            let receipt = try await install(manifest: manifest, archiveFileURL: downloadedArchiveURL)
            if manifest.packID != packID {
                statuses[packID] = nil
            }
            return receipt
        } catch {
            statuses[packID] = .failed(error.localizedDescription)
            throw error
        }
    }

    /// Verifies `manifest` and `archiveData` by staging into a private temporary
    /// file and delegating to the streaming file-based installer.
    @discardableResult
    func install(
        manifest: BrowserIntelligencePackManifest,
        archiveData: Data
    ) async throws -> BrowserIntelligencePackReceipt {
        let stagedArchiveURL = try writePrivateStagingFile(archiveData, prefix: "archive")
        defer { try? FileManager.default.removeItem(at: stagedArchiveURL) }
        return try await install(manifest: manifest, archiveFileURL: stagedArchiveURL)
    }

    /// Verifies `manifest` and the archive at `archiveFileURL` using bounded
    /// streaming I/O, unpacks safely into a private anti-TOCTOU staging folder,
    /// compiles CoreML assets, writes `receipt.json`, and atomically swaps into
    /// `Installed/<packID>/`.
    @discardableResult
    func install(
        manifest: BrowserIntelligencePackManifest,
        archiveFileURL: URL
    ) async throws -> BrowserIntelligencePackReceipt {
        let packID = manifest.packID
        statuses[packID] = .verifying
        do {
            let publicKey = try resolvePublicKey()
            guard manifest.verifySignature(using: publicKey) else {
                throw BrowserIntelligencePackFailure.invalidSignature
            }
            try manifest.validateMetadata(allowedHosts: allowedHosts)
            try verifyArchiveFile(at: archiveFileURL, against: manifest)

            let staging = try createPrivateStagingDirectory()
            defer { try? FileManager.default.removeItem(at: staging) }

            let payload = try unpackSafeTarArchive(at: archiveFileURL, into: staging)
            try verifyExtractedTree(root: staging, expected: manifest.files, extractedPaths: payload)

            statuses[packID] = .compiling
            let compiledRelativePath = try await compileModelIfNeeded(in: staging, packID: packID)
            let llmRelativePath: String? =
                if let llmName = packID.llmFilename,
                    FileManager.default.fileExists(atPath: staging.appendingPathComponent(llmName).path)
                {
                    llmName
                } else {
                    nil
                }
            let receipt = BrowserIntelligencePackReceipt(
                packID: packID,
                version: manifest.version,
                installedAt: .now,
                sizeBytes: manifest.sizeBytes,
                archiveSHA256: manifest.archiveSHA256.lowercased(),
                compiledModelRelativePath: compiledRelativePath,
                vocabularyRelativePath: packID.vocabularyFilename,
                llmRelativePath: llmRelativePath,
                files: manifest.files
            )
            let receiptData = try JSONEncoder().encode(receipt)
            try receiptData.write(to: staging.appendingPathComponent(Self.receiptFilename), options: .atomic)
            try installAtomically(staging: staging, packID: packID)
            await lifecycle.evict(packID)
            statuses[packID] = .installed(receipt)
            return receipt
        } catch {
            statuses[packID] = .failed(error.localizedDescription)
            throw error
        }
    }

    /// Evicts any resident model in memory and removes the installed pack from disk.
    func remove(_ packID: BrowserIntelligencePackID) async throws {
        await lifecycle.evict(packID)
        let target = installedDirectory(for: packID)
        if FileManager.default.fileExists(atPath: target.path) {
            try FileManager.default.removeItem(at: target)
        }
        statuses[packID] = .notInstalled
    }

    /// Removes every unified pack variant and evicts all resident resources.
    func removeUnifiedPack() async throws {
        for packID in Self.unifiedPackOrder {
            try await remove(packID)
        }
    }

    // MARK: - Actions - Verification & Staging

    private func resolvePublicKey() throws -> Curve25519.Signing.PublicKey {
        guard let key = publicKeyProvider() else { throw BrowserIntelligencePackFailure.missingSigningKey }
        return key
    }

    private func decodeVerifiedManifest(from data: Data) throws -> BrowserIntelligencePackManifest {
        let publicKey = try resolvePublicKey()
        if let envelope = try? JSONDecoder().decode(BrowserIntelligencePackSignedEnvelope.self, from: data) {
            return try envelope.verifiedManifest(using: publicKey)
        }
        let manifest = try JSONDecoder().decode(BrowserIntelligencePackManifest.self, from: data)
        guard manifest.verifySignature(using: publicKey) else {
            throw BrowserIntelligencePackFailure.invalidSignature
        }
        return manifest
    }

    private func verifyArchiveFile(at url: URL, against manifest: BrowserIntelligencePackManifest) throws {
        let fileSize = try regularFileSize(at: url)
        guard fileSize == manifest.sizeBytes else {
            throw BrowserIntelligencePackFailure.invalidArchiveSize
        }
        let (digest, streamedSize) = try streamSHA256AndSize(of: url)
        guard streamedSize == manifest.sizeBytes else {
            throw BrowserIntelligencePackFailure.invalidArchiveSize
        }
        guard digest == manifest.archiveSHA256.lowercased() else {
            throw BrowserIntelligencePackFailure.archiveDigestMismatch
        }
    }

    private func regularFileSize(at url: URL) throws -> Int64 {
        var info = stat()
        guard stat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            throw BrowserIntelligencePackFailure.invalidArchiveSize
        }
        return Int64(info.st_size)
    }

    private func streamSHA256AndSize(of url: URL) throws -> (sha256: String, sizeBytes: Int64) {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        var totalBytes: Int64 = 0
        while true {
            let chunk: Data? = try autoreleasepool {
                try handle.read(upToCount: Self.streamChunkSize)
            }
            guard let chunk, !chunk.isEmpty else { break }
            hasher.update(data: chunk)
            totalBytes += Int64(chunk.count)
        }
        let hex = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return (hex, totalBytes)
    }

    private func writePrivateStagingFile(_ data: Data, prefix: String) throws -> URL {
        let root = stagingRootDirectory()
        try FileManager.default.createDirectory(
            at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let stagedURL = root.appendingPathComponent("\(prefix)-\(UUID().uuidString.lowercased()).tar")
        let fd = open(stagedURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else {
            throw BrowserIntelligencePackFailure.unsafeArchiveEntry(stagedURL.lastPathComponent)
        }
        defer { close(fd) }
        let writer = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        try writer.write(contentsOf: data)
        return stagedURL
    }

    private func createPrivateStagingDirectory() throws -> URL {
        let root = stagingRootDirectory()
        let fileManager = FileManager.default
        try fileManager.createDirectory(
            at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let staging = root.appendingPathComponent(UUID().uuidString.lowercased(), isDirectory: true)
        try fileManager.createDirectory(
            at: staging, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return staging
    }

    private func compileModelIfNeeded(in staging: URL, packID: BrowserIntelligencePackID) async throws -> String {
        let sourceModelURL = staging.appendingPathComponent(packID.modelFilename)
        guard FileManager.default.fileExists(atPath: sourceModelURL.path) else {
            throw BrowserIntelligencePackFailure.missingExpectedFile(packID.modelFilename)
        }
        if sourceModelURL.pathExtension == "mlmodelc" {
            return packID.modelFilename
        }
        let compiledTempURL: URL
        do {
            compiledTempURL = try await modelCompiler(sourceModelURL)
        } catch {
            throw BrowserIntelligencePackFailure.modelCompilationFailed(error.localizedDescription)
        }
        let compiledName = (packID.modelFilename as NSString).deletingPathExtension + ".mlmodelc"
        let destination = staging.appendingPathComponent(compiledName)
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.moveItem(at: compiledTempURL, to: destination)
        return compiledName
    }

    private func installAtomically(staging: URL, packID: BrowserIntelligencePackID) throws {
        let target = installedDirectory(for: packID)
        let parent = target.deletingLastPathComponent()
        let fileManager = FileManager.default
        try fileManager.createDirectory(
            at: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if fileManager.fileExists(atPath: target.path) {
            _ = try fileManager.replaceItemAt(target, withItemAt: staging)
        } else {
            try fileManager.moveItem(at: staging, to: target)
        }
    }

    private func fetchData(from url: URL) async throws -> Data {
        var request = URLRequest(url: url, timeoutInterval: Self.requestTimeout)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, response) = try await session.data(for: request, delegate: redirectValidator)
        try validateHTTPResponse(response)
        return data
    }

    private func downloadFile(from url: URL) async throws -> URL {
        var request = URLRequest(url: url, timeoutInterval: Self.requestTimeout)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (temporaryURL, response) = try await session.download(for: request, delegate: redirectValidator)
        let stagedURL = stagingRootDirectory().appendingPathComponent(
            "download-\(UUID().uuidString.lowercased()).tar")
        do {
            try validateHTTPResponse(response)
            try FileManager.default.createDirectory(
                at: stagingRootDirectory(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try FileManager.default.moveItem(at: temporaryURL, to: stagedURL)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: stagedURL.path)
            return stagedURL
        } catch {
            try? FileManager.default.removeItem(at: temporaryURL)
            try? FileManager.default.removeItem(at: stagedURL)
            throw error
        }
    }

    private func validateHTTPResponse(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else {
            throw BrowserIntelligencePackFailure.downloadFailed(0)
        }
        guard (200...299).contains(http.statusCode) else {
            throw BrowserIntelligencePackFailure.downloadFailed(http.statusCode)
        }
        guard let finalURL = http.url,
            BrowserIntelligencePackManifest.isAllowedDownloadURL(finalURL, allowedHosts: allowedHosts)
        else {
            throw BrowserIntelligencePackFailure.disallowedDownloadURL
        }
    }

    // MARK: - Actions - Safe Archive Extraction

    /// Streams a POSIX `ustar` tar archive (or small zlib-compressed fixture)
    /// into `staging` in 1 MiB chunks, refusing symlinks, hardlinks, device
    /// nodes, path traversal, and oversized payloads before writing to disk.
    private func unpackSafeTarArchive(at archiveFileURL: URL, into staging: URL) throws -> Set<String> {
        let (tarURL, temporaryTarURL) = try prepareTarSource(at: archiveFileURL)
        defer {
            if let temporaryTarURL { try? FileManager.default.removeItem(at: temporaryTarURL) }
        }
        let tarFileSize = try regularFileSize(at: tarURL)
        let reader = try FileHandle(forReadingFrom: tarURL)
        defer { try? reader.close() }

        let canonicalRoot = staging.standardizedFileURL.resolvingSymlinksInPath().path
        var offset: Int64 = 0
        var totalExtracted: Int64 = 0
        var extractedFiles = Set<String>()

        while offset + Int64(Self.tarBlockSize) <= tarFileSize {
            let header = try readExact(Self.tarBlockSize, from: reader)
            if header.allSatisfy({ $0 == 0 }) { break }
            let entry = try parseTarHeader(header[...])
            offset += Int64(Self.tarBlockSize)
            try validateTarEntry(entry, remainingBytes: tarFileSize - offset, totalExtracted: &totalExtracted)

            let remainder = entry.size % Int64(Self.tarBlockSize)
            let paddingBytes = remainder == 0 ? 0 : Int64(Self.tarBlockSize) - remainder
            if entry.isDirectory {
                offset += entry.size + paddingBytes
                try reader.seek(toOffset: UInt64(offset))
                continue
            }

            let destination = try safeDestination(for: entry.path, in: staging, canonicalRoot: canonicalRoot)
            try streamCopy(byteCount: entry.size, from: reader, to: destination, relativePath: entry.path)
            offset += entry.size + paddingBytes
            if paddingBytes > 0 {
                try reader.seek(toOffset: UInt64(offset))
            }
            extractedFiles.insert(entry.path)
        }
        return extractedFiles
    }

    private func prepareTarSource(at archiveFileURL: URL) throws -> (url: URL, cleanup: URL?) {
        if try hasUstarMagic(at: archiveFileURL) {
            return (archiveFileURL, nil)
        }
        let fileSize = try regularFileSize(at: archiveFileURL)
        guard fileSize <= Self.maxInMemoryZlibBytes,
            let rawData = try? Data(contentsOf: archiveFileURL),
            let inflated = try? (rawData as NSData).decompressed(using: .zlib) as Data,
            inflated.count >= Self.tarBlockSize
        else {
            return (archiveFileURL, nil)
        }
        let inflatedURL = try writePrivateStagingFile(inflated, prefix: "inflated")
        return (inflatedURL, inflatedURL)
    }

    private func hasUstarMagic(at fileURL: URL) throws -> Bool {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        guard let header = try handle.read(upToCount: Self.tarBlockSize),
            header.count >= Self.tarBlockSize,
            let magic = String(data: header[257..<262], encoding: .ascii)
        else { return false }
        return magic == "ustar"
    }

    private func readExact(_ count: Int, from handle: FileHandle) throws -> Data {
        var buffer = Data()
        buffer.reserveCapacity(count)
        while buffer.count < count {
            let chunk = try handle.read(upToCount: count - buffer.count)
            guard let chunk, !chunk.isEmpty else {
                throw BrowserIntelligencePackFailure.invalidArchiveSize
            }
            buffer.append(chunk)
        }
        return buffer
    }

    private func streamCopy(byteCount: Int64, from reader: FileHandle, to destination: URL, relativePath: String) throws
    {
        let fd = open(destination.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else {
            throw BrowserIntelligencePackFailure.unsafeArchiveEntry(relativePath)
        }
        defer { close(fd) }
        let writer = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        var remaining = byteCount
        while remaining > 0 {
            let toRead = Int(min(remaining, Int64(Self.streamChunkSize)))
            let readCount: Int = try autoreleasepool {
                guard let chunk = try reader.read(upToCount: toRead), !chunk.isEmpty else {
                    throw BrowserIntelligencePackFailure.invalidArchiveSize
                }
                try writer.write(contentsOf: chunk)
                return chunk.count
            }
            remaining -= Int64(readCount)
        }
    }

    private struct TarEntry {
        let path: String
        let size: Int64
        let typeFlag: UInt8
        var isDirectory: Bool { typeFlag == UInt8(ascii: "5") }
    }

    private func parseTarHeader(_ header: Data.SubSequence) throws -> TarEntry {
        let base = header.startIndex
        let rawName = readTarString(header[base..<(base + 100)])
        let rawPrefix = readTarString(header[(base + 345)..<(base + 500)])
        let combined = rawPrefix.isEmpty ? rawName : "\(rawPrefix)/\(rawName)"
        let sizeText = readTarString(header[(base + 124)..<(base + 136)])
        let size = Int64(sizeText.trimmingCharacters(in: .whitespaces), radix: 8) ?? -1
        let typeFlag = header[base + 156]
        return TarEntry(path: combined, size: size, typeFlag: typeFlag)
    }

    private func readTarString(_ slice: Data.SubSequence) -> String {
        let bytes = slice.prefix { $0 != 0 }
        return String(bytes: bytes, encoding: .utf8) ?? ""
    }

    private func validateTarEntry(
        _ entry: TarEntry, remainingBytes: Int64, totalExtracted: inout Int64
    ) throws {
        // Explicitly refuse symlinks ('2'), hardlinks ('1'), devices ('3','4','6'), and unknown link types.
        let isRegular = entry.typeFlag == 0 || entry.typeFlag == UInt8(ascii: "0")
        guard isRegular || entry.isDirectory else {
            throw BrowserIntelligencePackFailure.unsafeArchiveEntry(entry.path)
        }
        let normalizedPath = entry.isDirectory && entry.path.hasSuffix("/") ? String(entry.path.dropLast()) : entry.path
        guard BrowserIntelligencePackManifest.isSafeRelativePath(normalizedPath) else {
            throw BrowserIntelligencePackFailure.unsafeArchiveEntry(entry.path)
        }
        guard entry.size >= 0, entry.size <= remainingBytes else {
            throw BrowserIntelligencePackFailure.invalidArchiveSize
        }
        totalExtracted += entry.size
        guard totalExtracted <= BrowserIntelligencePackManifest.maximumArchiveBytes else {
            throw BrowserIntelligencePackFailure.invalidArchiveSize
        }
    }

    private func safeDestination(for relativePath: String, in staging: URL, canonicalRoot: String) throws -> URL {
        let destination = staging.appendingPathComponent(relativePath)
        let parent = destination.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let resolvedParent = parent.standardizedFileURL.resolvingSymlinksInPath().path
        guard resolvedParent == canonicalRoot || resolvedParent.hasPrefix(canonicalRoot + "/") else {
            throw BrowserIntelligencePackFailure.unsafeArchiveEntry(relativePath)
        }
        return destination
    }

    /// Verifies that extracted files match `expected` exactly (no missing files,
    /// no unlisted files, no symlinks or hardlinks, and matching per-file SHA-256).
    private func verifyExtractedTree(
        root: URL,
        expected: [BrowserIntelligencePackManifest.FileEntry],
        extractedPaths: Set<String>
    ) throws {
        let expectedByPath = Dictionary(uniqueKeysWithValues: expected.map { ($0.path, $0) })
        for path in extractedPaths where expectedByPath[path] == nil {
            throw BrowserIntelligencePackFailure.unexpectedArchiveFile(path)
        }
        for entry in expected {
            guard extractedPaths.contains(entry.path) else {
                throw BrowserIntelligencePackFailure.missingExpectedFile(entry.path)
            }
            let fileURL = root.appendingPathComponent(entry.path)
            try verifyNoSymlinkOrHardlink(at: fileURL, relativePath: entry.path)
            let (digest, sizeBytes) = try streamSHA256AndSize(of: fileURL)
            guard sizeBytes == entry.sizeBytes, digest == entry.sha256.lowercased() else {
                throw BrowserIntelligencePackFailure.fileDigestMismatch(entry.path)
            }
        }
    }

    private func verifyNoSymlinkOrHardlink(at url: URL, relativePath: String) throws {
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            throw BrowserIntelligencePackFailure.missingExpectedFile(relativePath)
        }
        let fileType = info.st_mode & S_IFMT
        guard fileType == S_IFREG, info.st_nlink == 1 else {
            throw BrowserIntelligencePackFailure.unsafeArchiveEntry(relativePath)
        }
    }

    // MARK: - Actions - Tar Encoding

    /// Builds a POSIX `ustar` tar archive from in-memory entries, used for
    /// deterministic packaging and tamper-rejection verification.
    nonisolated static func buildTarArchive(entries: [(path: String, data: Data, typeFlag: UInt8)]) -> Data {
        var archive = Data()
        for entry in entries {
            var header = Data(count: tarBlockSize)
            writeTarField(entry.path, into: &header, offset: 0, length: 100)
            writeTarField("0000600\0", into: &header, offset: 100, length: 8)
            writeTarField("0000000\0", into: &header, offset: 108, length: 8)
            writeTarField("0000000\0", into: &header, offset: 116, length: 8)
            let sizeOctal = String(format: "%011o\0", entry.data.count)
            writeTarField(sizeOctal, into: &header, offset: 124, length: 12)
            writeTarField("00000000000\0", into: &header, offset: 136, length: 12)
            for idx in 148..<156 { header[idx] = UInt8(ascii: " ") }
            header[156] = entry.typeFlag
            writeTarField("ustar\0", into: &header, offset: 257, length: 6)
            writeTarField("00", into: &header, offset: 263, length: 2)
            let checksum = header.reduce(0) { $0 + Int($1) }
            let checksumOctal = String(format: "%06o\0 ", checksum)
            writeTarField(checksumOctal, into: &header, offset: 148, length: 8)
            archive.append(header)
            archive.append(entry.data)
            let remainder = entry.data.count % tarBlockSize
            if remainder != 0 {
                archive.append(Data(count: tarBlockSize - remainder))
            }
        }
        archive.append(Data(count: tarBlockSize * 2))
        return archive
    }

    private nonisolated static func writeTarField(_ value: String, into buffer: inout Data, offset: Int, length: Int) {
        let bytes = Array(value.utf8.prefix(length))
        for (index, byte) in bytes.enumerated() {
            buffer[offset + index] = byte
        }
    }
}
