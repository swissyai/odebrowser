import CryptoKit
import Foundation
import Observation
import Security

/// Strict local-only approval storage for custom Boost JavaScript.
///
/// Approvals never sync through iCloud or travel in exports, and are keyed by
/// `(spaceID, site, sha256(customJs))`. Editing, importing, or receiving a
/// different script invalidates approval immediately until a person explicitly
/// inspects the code and allows it on this Mac.
@MainActor
@Observable
final class BrowserBoostScriptApprovalStore {
    // MARK: - Types

    /// One approved script revision for a single site in a single Space.
    struct Key: Hashable, Codable, Sendable {
        let spaceID: UUID
        let site: String
        let scriptHash: String

        init(spaceID: UUID, site: String, scriptHash: String) {
            self.spaceID = spaceID
            self.site = BrowserBoostScriptApprovalStore.normalizedSite(site)
            self.scriptHash = scriptHash
        }

        init(spaceID: UUID, site: String, script: String) {
            self.init(
                spaceID: spaceID,
                site: site,
                scriptHash: BrowserBoostScriptApprovalStore.scriptHash(of: script)
            )
        }
    }

    // MARK: - Static Variables

    static let shared = BrowserBoostScriptApprovalStore()

    nonisolated private static let hexDigits = Array("0123456789abcdef".utf16)

    // MARK: - Variables

    /// Every script revision currently approved on this device.
    private(set) var approvedKeys: Set<Key>

    @ObservationIgnored private let storage: any BrowserBoostScriptApprovalStorage

    // MARK: - Initializers

    init(storage: any BrowserBoostScriptApprovalStorage) {
        self.storage = storage
        self.approvedKeys = storage.load()
    }

    convenience init() {
        let environment = BrowserLaunchEnvironment.current
        if environment.usesEphemeralProfileStorage {
            self.init(storage: InMemoryBoostScriptApprovalStorage())
        } else {
            self.init(storage: KeychainBoostScriptApprovalStorage())
        }
    }

    // MARK: - Actions - Hashing

    /// SHA-256 hex digest of `script` (exact UTF-8 bytes, never trimmed).
    nonisolated static func scriptHash(of script: String) -> String {
        let digest = SHA256.hash(data: Data(script.utf8))
        var utf16 = [UInt16]()
        utf16.reserveCapacity(SHA256.byteCount * 2)
        for byte in digest {
            utf16.append(hexDigits[Int(byte >> 4)])
            utf16.append(hexDigits[Int(byte & 0x0F)])
        }
        return String(utf16CodeUnits: utf16, count: utf16.count)
    }

    /// First 12 hex characters of `script`'s SHA-256 digest for review UI.
    nonisolated static func shortFingerprint(of script: String) -> String {
        String(scriptHash(of: script).prefix(12))
    }

    nonisolated static func normalizedSite(_ site: String) -> String {
        site.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    // MARK: - Actions - Approvals

    /// Whether `key` is explicitly approved on this device.
    func isApproved(_ key: Key) -> Bool {
        approvedKeys.contains(key)
    }

    /// Whether `script` is non-empty and explicitly approved for `(spaceID, site)`
    /// on this device.
    func isApproved(spaceID: UUID, site: String, script: String) -> Bool {
        guard !script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return approvedKeys.contains(Key(spaceID: spaceID, site: site, script: script))
    }

    /// Approves `script` for `(spaceID, site)` on this device, replacing any
    /// previously approved revision for that same site in that Space.
    func approve(spaceID: UUID, site: String, script: String) {
        guard !script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let normalized = Self.normalizedSite(site)
        var next = approvedKeys.filter { !($0.spaceID == spaceID && $0.site == normalized) }
        next.insert(Key(spaceID: spaceID, site: normalized, script: script))
        guard next != approvedKeys else { return }
        approvedKeys = next
        storage.save(next)
    }

    /// Revokes any approved script for `(spaceID, site)` on this device.
    func revoke(spaceID: UUID, site: String) {
        let normalized = Self.normalizedSite(site)
        let next = approvedKeys.filter { !($0.spaceID == spaceID && $0.site == normalized) }
        guard next != approvedKeys else { return }
        approvedKeys = next
        storage.save(next)
    }
}

/// Local-only persistence port for approved Boost custom JavaScript hashes.
protocol BrowserBoostScriptApprovalStorage: Sendable {
    func load() -> Set<BrowserBoostScriptApprovalStore.Key>
    func save(_ keys: Set<BrowserBoostScriptApprovalStore.Key>)
}

/// Ephemeral storage used during isolated launches and unit tests.
final class InMemoryBoostScriptApprovalStorage: BrowserBoostScriptApprovalStorage, @unchecked Sendable {
    // MARK: - Variables

    private let lock = NSLock()
    private var keys: Set<BrowserBoostScriptApprovalStore.Key>

    // MARK: - Initializers

    init(keys: Set<BrowserBoostScriptApprovalStore.Key> = []) {
        self.keys = keys
    }

    // MARK: - Actions - Persistence

    func load() -> Set<BrowserBoostScriptApprovalStore.Key> {
        lock.withLock { keys }
    }

    func save(_ keys: Set<BrowserBoostScriptApprovalStore.Key>) {
        lock.withLock { self.keys = keys }
    }
}

/// App-local protected file storage excluded from backups (0700 dir / 0600 file),
/// used when the process cannot access the Data Protection Keychain.
final class FileBoostScriptApprovalStorage: BrowserBoostScriptApprovalStorage, @unchecked Sendable {
    // MARK: - Variables

    private let lock = NSLock()
    private let fileURL: URL?

    // MARK: - Initializers

    init(fileURL: URL? = FileBoostScriptApprovalStorage.defaultFileURL()) {
        self.fileURL = fileURL
    }

    private static func defaultFileURL() -> URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent(ProductIdentity.storageDirectoryName, isDirectory: true)
            .appendingPathComponent("boost-script-approvals.json", isDirectory: false)
    }

    // MARK: - Actions - Persistence

    func load() -> Set<BrowserBoostScriptApprovalStore.Key> {
        lock.withLock {
            guard let fileURL, let data = try? Data(contentsOf: fileURL),
                let decoded = try? JSONDecoder().decode([BrowserBoostScriptApprovalStore.Key].self, from: data)
            else { return [] }
            return Set(decoded)
        }
    }

    func save(_ keys: Set<BrowserBoostScriptApprovalStore.Key>) {
        lock.withLock {
            guard let fileURL else { return }
            let directory = fileURL.deletingLastPathComponent()
            do {
                try FileManager.default.createDirectory(
                    at: directory,
                    withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700]
                )
                let ordered = keys.sorted {
                    ($0.spaceID.uuidString, $0.site, $0.scriptHash)
                        < ($1.spaceID.uuidString, $1.site, $1.scriptHash)
                }
                let data = try JSONEncoder().encode(ordered)
                try data.write(to: fileURL, options: .atomic)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
                var url = fileURL
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                try? url.setResourceValues(values)
            } catch {
                // Keep in-memory state intact if local disk write fails.
            }
        }
    }
}

/// Local-only macOS/iOS Keychain storage (`kSecAttrSynchronizable = false`,
/// `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`), falling back to app-local
/// `0600` protected storage when running without Keychain entitlements.
final class KeychainBoostScriptApprovalStorage: BrowserBoostScriptApprovalStorage {
    // MARK: - Static Variables

    static let defaultService = "\(ProductIdentity.serviceNamespace).boost-script-approvals"
    static let defaultAccount = "approved-scripts"

    // MARK: - Variables

    private let client: any SecurityCredentialKeychainClient
    private let service: String
    private let account: String
    private let fallback: (any BrowserBoostScriptApprovalStorage)?

    // MARK: - Initializers

    init(
        client: any SecurityCredentialKeychainClient = SystemSecurityCredentialKeychainClient(),
        service: String = KeychainBoostScriptApprovalStorage.defaultService,
        account: String = KeychainBoostScriptApprovalStorage.defaultAccount,
        fallback: (any BrowserBoostScriptApprovalStorage)? = FileBoostScriptApprovalStorage()
    ) {
        self.client = client
        self.service = service
        self.account = account
        self.fallback = fallback
    }

    // MARK: - Actions - Persistence

    func load() -> Set<BrowserBoostScriptApprovalStore.Key> {
        var lookup = baseQuery()
        lookup[kSecMatchLimit] = kSecMatchLimitOne
        lookup[kSecReturnData] = true
        let response = client.copyMatching(lookup)
        if response.status == errSecMissingEntitlement {
            return fallback?.load() ?? []
        }
        guard response.status == errSecSuccess, let data = response.result as? Data,
            let decoded = try? JSONDecoder().decode([BrowserBoostScriptApprovalStore.Key].self, from: data)
        else { return [] }
        return Set(decoded)
    }

    func save(_ keys: Set<BrowserBoostScriptApprovalStore.Key>) {
        let ordered = keys.sorted {
            ($0.spaceID.uuidString, $0.site, $0.scriptHash)
                < ($1.spaceID.uuidString, $1.site, $1.scriptHash)
        }
        guard let data = try? JSONEncoder().encode(ordered) else { return }
        let updateAttributes: [CFString: Any] = [
            kSecValueData: data,
            kSecAttrSynchronizable: false,
        ]
        let status = client.update(baseQuery(), attributes: updateAttributes)
        if status == errSecSuccess { return }
        if status == errSecMissingEntitlement {
            fallback?.save(keys)
            return
        }
        guard status == errSecItemNotFound else { return }
        var addAttributes = baseQuery()
        addAttributes[kSecValueData] = data
        addAttributes[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let addStatus = client.add(addAttributes)
        if addStatus == errSecMissingEntitlement {
            fallback?.save(keys)
        }
    }

    private func baseQuery() -> [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecAttrSynchronizable: false,
            kSecUseDataProtectionKeychain: true,
        ]
    }
}
