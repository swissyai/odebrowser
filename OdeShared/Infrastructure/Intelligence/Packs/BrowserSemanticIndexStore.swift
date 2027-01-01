import CryptoKit
import Foundation
import Security

// MARK: - Types

/// Storage abstraction for per-profile 256-bit symmetric keys so production
/// persists in the Data Protection Keychain while isolated/in-memory sessions
/// and tests never touch the user's Keychain.
protocol BrowserSemanticIndexKeyStore: Sendable {
    func loadKey(for profileID: UUID) -> SymmetricKey?
    func saveKey(_ key: SymmetricKey, for profileID: UUID) throws
    func deleteKey(for profileID: UUID)
}

/// One vector record stored in a profile's encrypted FP16 semantic index.
struct BrowserSemanticIndexEntry: Equatable, Sendable {
    let key: String
    let updatedAt: Date
    let vector: [Float]
}

/// Keychain-backed per-profile 256-bit symmetric key store.
struct KeychainSemanticIndexKeyStore: BrowserSemanticIndexKeyStore {
    // MARK: - Static Variables

    static let service = "\(ProductIdentity.serviceNamespace).semantic-index"

    // MARK: - Actions - Keychain

    func loadKey(for profileID: UUID) -> SymmetricKey? {
        var lookup = query(for: profileID)
        lookup[kSecReturnData] = true
        lookup[kSecMatchLimit] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(lookup as CFDictionary, &result) == errSecSuccess,
            let data = result as? Data, data.count == 32
        else { return nil }
        return SymmetricKey(data: data)
    }

    func saveKey(_ key: SymmetricKey, for profileID: UUID) throws {
        let data = key.withUnsafeBytes { Data($0) }
        let base = query(for: profileID)
        let updated = SecItemUpdate(base as CFDictionary, [kSecValueData: data] as CFDictionary)
        if updated == errSecSuccess { return }
        guard updated == errSecItemNotFound else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(updated))
        }
        var attributes = base
        attributes[kSecValueData] = data
        attributes[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let added = SecItemAdd(attributes as CFDictionary, nil)
        guard added == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(added))
        }
    }

    func deleteKey(for profileID: UUID) {
        SecItemDelete(query(for: profileID) as CFDictionary)
    }

    private func query(for profileID: UUID) -> [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: Self.service,
            kSecAttrAccount: profileID.uuidString.lowercased(),
            kSecUseDataProtectionKeychain: true,
        ]
    }
}

/// Ephemeral in-memory key store used during isolated sessions and tests so
/// real user Keychain items are never read or modified.
final class InMemorySemanticIndexKeyStore: BrowserSemanticIndexKeyStore, @unchecked Sendable {
    // MARK: - Variables

    private let lock = NSLock()
    private var keys: [UUID: Data] = [:]

    // MARK: - Actions - Keys

    func loadKey(for profileID: UUID) -> SymmetricKey? {
        lock.withLock { keys[profileID].map(SymmetricKey.init(data:)) }
    }

    func saveKey(_ key: SymmetricKey, for profileID: UUID) throws {
        let data = key.withUnsafeBytes { Data($0) }
        lock.withLock { keys[profileID] = data }
    }

    func deleteKey(for profileID: UUID) {
        lock.withLock { _ = keys.removeValue(forKey: profileID) }
    }

    func hasKey(for profileID: UUID) -> Bool {
        lock.withLock { keys[profileID] != nil }
    }
}

/// Per-profile AES-256-GCM encrypted FP16 semantic vector store
/// (`<profileID>.odevec`).
///
/// Privacy invariants:
/// - Never reads, writes, or allocates keys for private browsing or locked Spaces.
/// - Deleting a Space calls `removeAll(for:)` to cryptographically shred both
///   the `.odevec` file and the per-profile 256-bit Keychain key.
actor BrowserSemanticIndexStore {
    // MARK: - Static Variables

    static let shared = BrowserSemanticIndexStore()
    private static let magic: [UInt8] = [0x4F, 0x44, 0x45, 0x56]  // "ODEV"
    private static let formatVersion: UInt16 = 1
    private static let maximumEntriesPerProfile = 2_000

    // MARK: - Variables

    private let directory: URL
    private let keyStore: any BrowserSemanticIndexKeyStore
    private var cache: [UUID: [String: BrowserSemanticIndexEntry]] = [:]

    // MARK: - Initializers

    init(
        directory: URL = BrowserSemanticIndexStore.defaultDirectory(),
        keyStore: (any BrowserSemanticIndexKeyStore)? = nil
    ) {
        self.directory = directory
        self.keyStore = keyStore ?? Self.defaultKeyStore()
    }

    // MARK: - Actions - Paths

    nonisolated private static var isIsolatedOrTesting: Bool {
        let env = ProcessInfo.processInfo.environment
        return env["ODE_USE_IN_MEMORY_CREDENTIALS"] == "1"
            || env["ODE_ISOLATED_SESSION"] == "1"
            || env["XCTestConfigurationFilePath"] != nil
    }

    nonisolated static func defaultDirectory() -> URL {
        if isIsolatedOrTesting {
            return FileManager.default.temporaryDirectory
                .appendingPathComponent(
                    "ode-isolated-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true
                )
                .appendingPathComponent("Intelligence", isDirectory: true)
                .appendingPathComponent("Index", isDirectory: true)
        }
        let appSupport =
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return
            appSupport
            .appendingPathComponent(ProductIdentity.storageDirectoryName, isDirectory: true)
            .appendingPathComponent("Intelligence", isDirectory: true)
            .appendingPathComponent("Index", isDirectory: true)
    }

    nonisolated static func defaultKeyStore() -> any BrowserSemanticIndexKeyStore {
        if isIsolatedOrTesting {
            return InMemorySemanticIndexKeyStore()
        }
        return KeychainSemanticIndexKeyStore()
    }

    func fileURL(for profileID: UUID) -> URL {
        directory.appendingPathComponent("\(profileID.uuidString.lowercased()).odevec")
    }

    // MARK: - Actions - Persistence

    /// Upserts `entries` into `profileID`'s encrypted FP16 vector store.
    /// Strictly a no-op when `isPrivate` or `isLocked` is true.
    func upsert(
        _ entries: [BrowserSemanticIndexEntry],
        for profileID: UUID,
        isPrivate: Bool,
        isLocked: Bool
    ) {
        guard !isPrivate, !isLocked, !entries.isEmpty else { return }
        var map = loadEntries(for: profileID, isPrivate: false, isLocked: false)
        for entry in entries where !entry.key.isEmpty && !entry.vector.isEmpty {
            map[entry.key] = entry
        }
        if map.count > Self.maximumEntriesPerProfile {
            let kept = map.values.sorted { $0.updatedAt > $1.updatedAt }.prefix(Self.maximumEntriesPerProfile)
            map = Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0) })
        }
        cache[profileID] = map
        try? persist(Array(map.values), for: profileID)
    }

    /// Loads decrypted entries for `profileID`. Returns empty immediately when
    /// `isPrivate` or `isLocked` is true.
    func loadEntries(
        for profileID: UUID,
        isPrivate: Bool,
        isLocked: Bool
    ) -> [String: BrowserSemanticIndexEntry] {
        guard !isPrivate, !isLocked else { return [:] }
        if let cached = cache[profileID] { return cached }
        guard let key = keyStore.loadKey(for: profileID),
            let ciphertext = try? Data(contentsOf: fileURL(for: profileID)),
            let box = try? AES.GCM.SealedBox(combined: ciphertext),
            let plaintext = try? AES.GCM.open(box, using: key),
            let decoded = Self.decodeBinary(plaintext)
        else { return [:] }
        let map = Dictionary(uniqueKeysWithValues: decoded.map { ($0.key, $0) })
        cache[profileID] = map
        return map
    }

    /// Scores stored vectors for `profileID` against `queryVector` via
    /// Accelerate cosine similarity. Returns empty for private/locked Spaces.
    func query(
        vector queryVector: [Float],
        for profileID: UUID,
        isPrivate: Bool,
        isLocked: Bool,
        minimumScore: Float = 0.25,
        limit: Int = 24
    ) -> [String: Float] {
        guard !isPrivate, !isLocked, !queryVector.isEmpty else { return [:] }
        let entries = loadEntries(for: profileID, isPrivate: false, isLocked: false)
        var scored: [(String, Float)] = []
        for entry in entries.values where entry.vector.count == queryVector.count {
            let similarity = CoreMLSemanticEngine.cosineSimilarity(queryVector, entry.vector)
            if similarity >= minimumScore {
                scored.append((entry.key, min(1, similarity)))
            }
        }
        scored.sort { $0.1 > $1.1 }
        return Dictionary(uniqueKeysWithValues: scored.prefix(limit))
    }

    /// Canonical URL key used for rich-snippet indexing and deletion:
    /// `http`/`https` only, lowercased scheme and host, with fragments stripped.
    nonisolated static func normalizedURLKey(_ rawURL: String) -> String? {
        guard var components = URLComponents(string: rawURL),
            let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
            let host = components.host?.lowercased(), !host.isEmpty
        else { return nil }
        components.scheme = scheme
        components.host = host
        components.fragment = nil
        return components.string
    }

    /// Indexes a visited page's title, host, and visible headings/lead snippet
    /// into `profileID`'s encrypted FP16 vector store. Strictly a no-op for
    /// private browsing, locked Spaces, or non-HTTP(S) URLs.
    func indexPageSnippet(
        url rawURL: String,
        title: String,
        snippet: String,
        for profileID: UUID,
        isPrivate: Bool,
        isLocked: Bool,
        engine: BrowserLocalSemanticEngine = .shared
    ) async {
        guard !isPrivate, !isLocked, let key = Self.normalizedURLKey(rawURL) else { return }
        let host = URL(string: key)?.host()?.lowercased() ?? ""
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedSnippet = snippet.trimmingCharacters(in: .whitespacesAndNewlines)
        let combined = [trimmedTitle, host, trimmedSnippet].filter { !$0.isEmpty }.joined(separator: " ")
        guard !combined.isEmpty, let vector = await engine.embed(combined) else { return }
        upsert(
            [BrowserSemanticIndexEntry(key: key, updatedAt: .now, vector: vector)],
            for: profileID,
            isPrivate: false,
            isLocked: false)
    }

    /// Removes any indexed vector for `rawURL` (ignoring fragments) from `profileID`.
    func remove(url rawURL: String, for profileID: UUID) {
        let normalized = Self.normalizedURLKey(rawURL)
        let stripped = String(rawURL.prefix { $0 != "#" })
        removeMatching(for: profileID) { key in
            key == rawURL || key == stripped || (normalized != nil && key == normalized)
        }
    }

    /// Removes every indexed vector belonging to `host` (or its subdomains) from `profileID`.
    func remove(matchingHost rawHost: String, for profileID: UUID) {
        let targetHost = (URL(string: rawHost)?.host() ?? rawHost).lowercased()
        guard !targetHost.isEmpty else { return }
        removeMatching(for: profileID) { key in
            guard let entryHost = URL(string: key)?.host()?.lowercased() else { return false }
            return entryHost == targetHost || entryHost.hasSuffix("." + targetHost)
        }
    }

    /// Cryptographically shreds `profileID`'s semantic index: clears memory,
    /// deletes `<profileID>.odevec`, and deletes its 256-bit Keychain key.
    func removeAll(for profileID: UUID) {
        cache.removeValue(forKey: profileID)
        let url = fileURL(for: profileID)
        if FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.removeItem(at: url)
        }
        keyStore.deleteKey(for: profileID)
    }

    private func removeMatching(for profileID: UUID, where shouldRemove: (String) -> Bool) {
        var map = loadEntries(for: profileID, isPrivate: false, isLocked: false)
        guard !map.isEmpty else { return }
        let before = map.count
        map = map.filter { !shouldRemove($0.key) }
        guard map.count != before else { return }
        if map.isEmpty {
            removeAll(for: profileID)
        } else {
            cache[profileID] = map
            try? persist(Array(map.values), for: profileID)
        }
    }

    // MARK: - Actions - Encryption & FP16 Binary Codec

    private func persist(_ entries: [BrowserSemanticIndexEntry], for profileID: UUID) throws {
        guard let dimension = entries.first?.vector.count, dimension > 0 else { return }
        let homogeneous = entries.filter { $0.vector.count == dimension }
        let plaintext = Self.encodeBinary(homogeneous, dimension: dimension)
        let key: SymmetricKey
        if let existing = keyStore.loadKey(for: profileID) {
            key = existing
        } else {
            let created = SymmetricKey(size: .bits256)
            try keyStore.saveKey(created, for: profileID)
            key = created
        }
        let sealed = try AES.GCM.seal(plaintext, using: key)
        guard let combined = sealed.combined else { return }
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let destination = fileURL(for: profileID)
        #if os(iOS)
            try combined.write(to: destination, options: [.atomic, .completeFileProtection])
        #else
            try combined.write(to: destination, options: [.atomic])
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
        #endif
    }

    private static func encodeBinary(_ entries: [BrowserSemanticIndexEntry], dimension: Int) -> Data {
        var data = Data()
        data.append(contentsOf: magic)
        append(formatVersion, to: &data)
        append(UInt16(dimension), to: &data)
        append(UInt32(entries.count), to: &data)
        for entry in entries {
            let keyBytes = Data(entry.key.utf8)
            append(UInt32(keyBytes.count), to: &data)
            data.append(keyBytes)
            append(entry.updatedAt.timeIntervalSince1970.bitPattern, to: &data)
            for value in entry.vector {
                append(floatToHalfBits(value), to: &data)
            }
        }
        return data
    }

    private static func decodeBinary(_ data: Data) -> [BrowserSemanticIndexEntry]? {
        var cursor = 0
        guard data.count >= 12, Array(data[0..<4]) == magic else { return nil }
        cursor = 4
        guard let version: UInt16 = read(from: data, cursor: &cursor), version == formatVersion,
            let dim16: UInt16 = read(from: data, cursor: &cursor),
            let count32: UInt32 = read(from: data, cursor: &cursor)
        else { return nil }
        let dimension = Int(dim16)
        let count = Int(count32)
        guard dimension > 0, count >= 0, count <= maximumEntriesPerProfile * 2 else { return nil }
        var entries: [BrowserSemanticIndexEntry] = []
        entries.reserveCapacity(count)
        for _ in 0..<count {
            guard let keyLen32: UInt32 = read(from: data, cursor: &cursor) else { return nil }
            let keyLen = Int(keyLen32)
            guard cursor + keyLen <= data.count,
                let key = String(data: data[cursor..<(cursor + keyLen)], encoding: .utf8)
            else { return nil }
            cursor += keyLen
            guard let epochBits: UInt64 = read(from: data, cursor: &cursor) else { return nil }
            let updatedAt = Date(timeIntervalSince1970: Double(bitPattern: epochBits))
            var vector = [Float](repeating: 0, count: dimension)
            for index in 0..<dimension {
                guard let bits: UInt16 = read(from: data, cursor: &cursor) else { return nil }
                vector[index] = halfBitsToFloat(bits)
            }
            entries.append(BrowserSemanticIndexEntry(key: key, updatedAt: updatedAt, vector: vector))
        }
        return entries
    }

    private static func append<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        var little = value.littleEndian
        withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
    }

    private static func read<T: FixedWidthInteger>(from data: Data, cursor: inout Int) -> T? {
        let size = MemoryLayout<T>.size
        guard cursor + size <= data.count else { return nil }
        var value: T = 0
        _ = withUnsafeMutableBytes(of: &value) { dest in
            data.copyBytes(to: dest, from: cursor..<(cursor + size))
        }
        cursor += size
        return T(littleEndian: value)
    }

    private static func floatToHalfBits(_ value: Float) -> UInt16 {
        #if arch(arm64)
            return Float16(value).bitPattern
        #else
            let bits = value.bitPattern
            let sign = UInt16((bits >> 16) & 0x8000)
            let exp = Int((bits >> 23) & 0xFF) - 127 + 15
            let mantissa = (bits >> 13) & 0x03FF
            if exp <= 0 { return sign }
            if exp >= 31 { return sign | 0x7C00 }
            return sign | UInt16(exp << 10) | UInt16(mantissa)
        #endif
    }

    private static func halfBitsToFloat(_ bits: UInt16) -> Float {
        #if arch(arm64)
            return Float(Float16(bitPattern: bits))
        #else
            let sign = UInt32(bits & 0x8000) << 16
            let exp = Int((bits >> 10) & 0x1F)
            let mantissa = UInt32(bits & 0x03FF)
            if exp == 0 { return Float(bitPattern: sign) }
            if exp == 31 { return Float(bitPattern: sign | 0x7F80_0000 | (mantissa << 13)) }
            let adjusted = UInt32(exp - 15 + 127) << 23
            return Float(bitPattern: sign | adjusted | (mantissa << 13))
        #endif
    }
}
