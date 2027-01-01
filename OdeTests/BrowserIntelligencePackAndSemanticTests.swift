import CryptoKit
import Foundation
import XCTest

@testable import Ode

/// Durable security, privacy, lifecycle, and agent-contract tests for:
/// 1. Signed downloadable CoreML/ANE intelligence pack tamper rejection.
/// 2. Per-profile AES-256-GCM FP16 vector store privacy & Space deletion erasure.
/// 3. Idle, Low Power Mode, and memory-pressure lifecycle eviction (0 MB idle).
/// 4. MCP `take_snapshot(goal:)` semantic pruning preserving ancestors, uids, and redactions.
/// 5. Command Bar `@extract` & hybrid `@local` privacy invariants + progressive streaming.
final class BrowserIntelligencePackAndSemanticTests: XCTestCase {
    // MARK: - Types

    private final class LowPowerFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var flag = false

        var isEnabled: Bool {
            get { lock.withLock { flag } }
            set { lock.withLock { flag = newValue } }
        }
    }

    private final class MockResidentResource: BrowserIntelligenceResidentResource, @unchecked Sendable {
        private let lock = NSLock()
        private(set) var releaseCount = 0

        func release() {
            lock.withLock { releaseCount += 1 }
        }
    }

    // MARK: - Actions - 1. Pack Cryptographic Verification & Tamper Rejection

    func testPackInstallerVerifiesSignatureInstallsAtomicallyAndRemovesCleanly() async throws {
        let tempRoot = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let signingKey = Curve25519.Signing.PrivateKey()
        let lifecycle = BrowserIntelligencePackLifecycle(observeSystemEvents: false)
        let installer = makeInstaller(root: tempRoot, publicKey: signingKey.publicKey, lifecycle: lifecycle)

        let (manifest, archive) = try makeSignedPack(signingKey: signingKey)
        let receipt = try await installer.install(manifest: manifest, archiveData: archive)
        XCTAssertEqual(receipt.packID, .semanticANE)
        XCTAssertEqual(receipt.version, "1.0.0")
        XCTAssertTrue(receipt.compiledModelRelativePath.hasSuffix(".mlmodelc"))

        let assets = await installer.installedAssets(for: .semanticANE)
        XCTAssertNotNil(assets)
        XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(assets?.modelURL.path)))
        XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(assets?.vocabularyURL.path)))

        // Removing the pack evicts resident memory and deletes installed files.
        let resource = MockResidentResource()
        _ = try await lifecycle.acquire(.semanticANE) { resource }
        let isLoadedBeforeRemove = await lifecycle.isLoaded(.semanticANE)
        XCTAssertTrue(isLoadedBeforeRemove)

        try await installer.remove(.semanticANE)
        let isLoadedAfterRemove = await lifecycle.isLoaded(.semanticANE)
        let assetsAfterRemove = await installer.installedAssets(for: .semanticANE)
        XCTAssertFalse(isLoadedAfterRemove)
        XCTAssertEqual(resource.releaseCount, 1)
        XCTAssertNil(assetsAfterRemove)
    }

    func testPackInstallerRejectsInvalidSignatureTamperedDigestAndUnsafeArchiveEntries() async throws {
        let tempRoot = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let signingKey = Curve25519.Signing.PrivateKey()
        let wrongKey = Curve25519.Signing.PrivateKey()
        let installer = makeInstaller(root: tempRoot, publicKey: signingKey.publicKey)

        // 1. Invalid Ed25519 signature.
        let (badSigManifest, validArchive) = try makeSignedPack(signingKey: wrongKey)
        await assertThrowsPackFailure(.invalidSignature) {
            try await installer.install(manifest: badSigManifest, archiveData: validArchive)
        }

        // 2. Archive SHA-256 tampering (same byte count, flipped byte).
        let (goodManifest, goodArchive) = try makeSignedPack(signingKey: signingKey)
        var flippedArchive = goodArchive
        flippedArchive[0] ^= 0xFF
        await assertThrowsPackFailure(.archiveDigestMismatch) {
            try await installer.install(manifest: goodManifest, archiveData: flippedArchive)
        }

        // 3. Symlink entry ('2') inside tar archive.
        let symlinkArchive = BrowserIntelligencePackInstaller.buildTarArchive(entries: [
            ("vocab.txt", Data("evil".utf8), UInt8(ascii: "2"))
        ])
        let symlinkManifest = try signManifest(
            signingKey: signingKey, archive: symlinkArchive,
            files: [
                .init(
                    path: "vocab.txt", sha256: BrowserIntelligencePackManifest.sha256Hex(of: Data("evil".utf8)),
                    sizeBytes: 4)
            ])
        await assertThrowsPackFailure(.unsafeArchiveEntry("vocab.txt")) {
            try await installer.install(manifest: symlinkManifest, archiveData: symlinkArchive)
        }

        // 4. Hardlink entry ('1') inside tar archive.
        let hardlinkArchive = BrowserIntelligencePackInstaller.buildTarArchive(entries: [
            ("vocab.txt", Data("evil".utf8), UInt8(ascii: "1"))
        ])
        let hardlinkManifest = try signManifest(
            signingKey: signingKey, archive: hardlinkArchive,
            files: [
                .init(
                    path: "vocab.txt", sha256: BrowserIntelligencePackManifest.sha256Hex(of: Data("evil".utf8)),
                    sizeBytes: 4)
            ])
        await assertThrowsPackFailure(.unsafeArchiveEntry("vocab.txt")) {
            try await installer.install(manifest: hardlinkManifest, archiveData: hardlinkArchive)
        }

        // 5. Path traversal ('../escape.txt') in manifest/archive.
        let traversalData = Data("escape".utf8)
        let traversalArchive = BrowserIntelligencePackInstaller.buildTarArchive(entries: [
            ("../escape.txt", traversalData, UInt8(ascii: "0"))
        ])
        let traversalManifest = try signManifest(
            signingKey: signingKey, archive: traversalArchive,
            files: [
                .init(
                    path: "../escape.txt", sha256: BrowserIntelligencePackManifest.sha256Hex(of: traversalData),
                    sizeBytes: Int64(traversalData.count))
            ])
        await assertThrowsPackFailure(.unsafeArchiveEntry("../escape.txt")) {
            try await installer.install(manifest: traversalManifest, archiveData: traversalArchive)
        }

        // 6. Disallowed non-HTTPS download URL & non-arm64 architecture.
        let httpManifest = try signManifest(
            signingKey: signingKey, archive: goodArchive, files: goodManifest.files,
            downloadURL: URL(string: "http://odebrowser.com/intelligence/pack.tar")!)
        await assertThrowsPackFailure(.disallowedDownloadURL) {
            try await installer.install(manifest: httpManifest, archiveData: goodArchive)
        }

        let x86Manifest = try signManifest(
            signingKey: signingKey, archive: goodArchive, files: goodManifest.files, architecture: "x86_64")
        await assertThrowsPackFailure(.unsupportedArchitecture("x86_64")) {
            try await installer.install(manifest: x86Manifest, archiveData: goodArchive)
        }
    }

    // MARK: - Actions - 2. Encrypted Vector Store & Space Deletion Erasure

    func testSemanticIndexStoreRefusesPrivateAndLockedSpacesAndEncryptsAtRest() async throws {
        let tempRoot = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let keyStore = InMemorySemanticIndexKeyStore()
        let store = BrowserSemanticIndexStore(directory: tempRoot, keyStore: keyStore)
        let privateProfile = UUID()
        let lockedProfile = UUID()
        let normalProfile = UUID()

        let sample = [
            BrowserSemanticIndexEntry(
                key: "https://dashboard.stripe.com/receipts/4021", updatedAt: .now,
                vector: CoreMLSemanticEngine.l2Normalize([0.9, 0.3, 0.1, 0.0]))
        ]

        // Private and locked Spaces must perform zero writes and allocate zero keys.
        await store.upsert(sample, for: privateProfile, isPrivate: true, isLocked: false)
        await store.upsert(sample, for: lockedProfile, isPrivate: false, isLocked: true)
        let privateFile = await store.fileURL(for: privateProfile)
        let lockedFile = await store.fileURL(for: lockedProfile)
        XCTAssertFalse(FileManager.default.fileExists(atPath: privateFile.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: lockedFile.path))
        XCTAssertFalse(keyStore.hasKey(for: privateProfile))
        XCTAssertFalse(keyStore.hasKey(for: lockedProfile))

        // Normal unlocked Space encrypts FP16 vectors with AES-256-GCM at rest.
        await store.upsert(sample, for: normalProfile, isPrivate: false, isLocked: false)
        let normalFile = await store.fileURL(for: normalProfile)
        XCTAssertTrue(FileManager.default.fileExists(atPath: normalFile.path))
        XCTAssertTrue(keyStore.hasKey(for: normalProfile))
        let rawCiphertext = try Data(contentsOf: normalFile)
        XCTAssertNil(
            String(data: rawCiphertext, encoding: .utf8)?.range(of: "stripe.com"),
            "Encrypted .odevec payload must never contain plaintext URLs")

        // Reloading from disk through a fresh store instance decrypts accurately.
        let reloadedStore = BrowserSemanticIndexStore(directory: tempRoot, keyStore: keyStore)
        let queryHits = await reloadedStore.query(
            vector: CoreMLSemanticEngine.l2Normalize([0.9, 0.3, 0.1, 0.0]),
            for: normalProfile, isPrivate: false, isLocked: false)
        XCTAssertGreaterThan(queryHits["https://dashboard.stripe.com/receipts/4021"] ?? 0, 0.99)

        // Cryptographic shredding deletes both file and key.
        await reloadedStore.removeAll(for: normalProfile)
        XCTAssertFalse(FileManager.default.fileExists(atPath: normalFile.path))
        XCTAssertFalse(keyStore.hasKey(for: normalProfile))
    }

    @MainActor
    func testBrowserPageHostDeleteDataShredsSemanticIndexForErasedProfile() async throws {
        let profileID = UUID()
        let spaceID = UUID()
        let sample = [
            BrowserSemanticIndexEntry(
                key: "tab-1", updatedAt: .now, vector: CoreMLSemanticEngine.l2Normalize([1, 0, 0, 0]))
        ]
        await BrowserSemanticIndexStore.shared.upsert(sample, for: profileID, isPrivate: false, isLocked: false)
        let fileURL = await BrowserSemanticIndexStore.shared.fileURL(for: profileID)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))

        let browser = BrowserStore(seed: .preview)
        let host = BrowserPageHost()
        let deletion = SpaceDeletionState(
            id: UUID(), spaceID: spaceID, profileID: profileID, erasedProfileIDs: [profileID],
            successorID: nil, erasing: [profileID])
        try await host.deleteData(for: deletion, on: browser.core, ephemeral: true, release: {})

        XCTAssertFalse(
            FileManager.default.fileExists(atPath: fileURL.path),
            "BrowserPageHost.deleteData must erase the profile's .odevec semantic index")
        let remaining = await BrowserSemanticIndexStore.shared.loadEntries(
            for: profileID, isPrivate: false, isLocked: false)
        XCTAssertTrue(remaining.isEmpty)
    }

    // MARK: - Actions - 3. Lifecycle Idle, Low-Power & Memory-Pressure Eviction

    func testLifecycleEvictsOnIdleTimeoutLowPowerModeAndMemoryPressure() async throws {
        let lowPower = LowPowerFlag()
        let lifecycle = BrowserIntelligencePackLifecycle(
            idleTimeout: .milliseconds(80),
            lowPowerIdleTimeout: .milliseconds(30),
            isLowPowerMode: { lowPower.isEnabled },
            observeSystemEvents: false)

        // 1. Idle eviction reaches 0 loaded models.
        let r1 = MockResidentResource()
        _ = try await lifecycle.acquire(.semanticANE) { r1 }
        let loadedInitially = await lifecycle.isLoaded(.semanticANE)
        XCTAssertTrue(loadedInitially)
        try await Task.sleep(for: .milliseconds(160))
        let loadedAfterIdle = await lifecycle.isLoaded(.semanticANE)
        XCTAssertFalse(loadedAfterIdle)
        XCTAssertEqual(r1.releaseCount, 1)

        // 2. Entering Low Power Mode evicts immediately.
        let r2 = MockResidentResource()
        _ = try await lifecycle.acquire(.semanticANE) { r2 }
        lowPower.isEnabled = true
        await lifecycle.handlePowerStateChange(isLowPower: true)
        let loadedAfterLowPower = await lifecycle.isLoaded(.semanticANE)
        XCTAssertFalse(loadedAfterLowPower)
        XCTAssertEqual(r2.releaseCount, 1)

        // 3. Memory pressure evicts immediately.
        lowPower.isEnabled = false
        let r3 = MockResidentResource()
        _ = try await lifecycle.acquire(.semanticANE) { r3 }
        await lifecycle.handleMemoryPressure()
        let loadedAfterPressure = await lifecycle.isLoaded(.semanticANE)
        XCTAssertFalse(loadedAfterPressure)
        XCTAssertEqual(r3.releaseCount, 1)
    }

    // MARK: - Actions - 4. MCP take_snapshot(goal:) Semantic DOM Pruning

    func testSnapshotPrunerPreservesAncestorsOriginalUIDsAndProtectedRedactions() async {
        let outline = """
            - banner [uid=e1]
             - navigation "Primary" [uid=e2]
              - link "Home" [uid=e3] [href=/]
              - link "Blog" [uid=e4] [href=/blog]
            - main [uid=e5]
             - heading "Account Security" [uid=e6] [level=2]
             - form "Sign in" [uid=e7]
              - textbox "Email" [uid=e8] [value="ada@example.com"]
              - textbox "Password" [uid=e9] [password]
              - textbox "Card Number" [uid=e10] [protected]
              - button "Update Security" [uid=e11]
             - heading "Marketing Newsletter" [uid=e12] [level=2]
             - text "Subscribe for weekly product stories and community announcements."
             - button "Subscribe" [uid=e13]
             - heading "Footer Legal" [uid=e14] [level=2]
             - link "Terms of Service" [uid=e15] [href=/terms]
             - link "Privacy Policy" [uid=e16] [href=/privacy]
            """

        let pruned = await BrowserAgentSnapshotPruner.prune(
            outline: outline,
            goal: "Update account password and security form",
            maxSections: 1,
            scorer: { _, candidates in
                Dictionary(
                    uniqueKeysWithValues: candidates.map { candidate in
                        (candidate.id, candidate.text.localizedCaseInsensitiveContains("Security") ? Float(0.95) : 0.05)
                    })
            })

        XCTAssertEqual(pruned.keptSections, 1)
        XCTAssertGreaterThan(pruned.totalSections, 1)
        // Ancestor `- main [uid=e5]` must be preserved above the pruned subtree.
        XCTAssertTrue(pruned.outline.contains("- main [uid=e5]"))
        // Original uids and protected redaction markers must remain verbatim.
        XCTAssertTrue(pruned.outline.contains("[uid=e9] [password]"))
        XCTAssertTrue(pruned.outline.contains("[uid=e10] [protected]"))
        XCTAssertTrue(pruned.outline.contains("[uid=e11]"))
        // Unrelated sections are pruned out.
        XCTAssertFalse(pruned.outline.contains("Marketing Newsletter"))
        XCTAssertFalse(pruned.outline.contains("Terms of Service"))

        // Tool definition advertises `goal` and `max_sections`.
        let argNames = Set(AgentToolDefinition.takeSnapshot.arguments.map(\.name))
        XCTAssertTrue(argNames.contains("goal"))
        XCTAssertTrue(argNames.contains("max_sections"))
    }

    // MARK: - Actions - 5. @extract, @local Privacy & Progressive Streaming

    @MainActor
    func testLocalSemanticRecallAndExtractNeverCallRemoteClientsAndStreamNonnumericProgressively() async throws {
        let receiptTab = TabState.Seed(
            title: "Receipt #4021 — Stripe",
            url: URL(string: "https://dashboard.stripe.com/receipts/4021"),
            placement: .current)
        let shownTab = TabState.Seed(
            title: "Pricing — Acme",
            url: URL(string: "https://acme.example/pricing"),
            placement: .current)
        var browsing = BrowsingPreferences.seeded
        browsing.followsDefaultSuggestions = false
        browsing.searchSuggestionsEnabled = true
        let space = SpaceState.Seed(
            name: "Work", symbol: "briefcase", accent: .indigo, folders: [], tabs: [shownTab, receiptTab],
            browsingPreferences: browsing)
        let browser = BrowserStore(
            seed: SessionState.Seed(spaces: [space]), showing: space.id, tabs: [space.id: shownTab.id])

        var remoteSuggestionsCalled = 0
        var extractedRequests: [(PaletteExtractFormat, String)] = []
        let commands = BrowserCommandPaletteCommandRegistry(
            commands: [],
            extractPage: { format, focus in
                extractedRequests.append((format, focus))
                return true
            })

        var preferences = AppPreferences.default
        preferences.palette.sources = preferences.palette.sources.map {
            PaletteSourceChoice(source: $0.source, isEnabled: true, limit: $0.limit)
        }
        try browser.core.send(SetAppPreferences(workspaceID: browser.family.workspaceID, preferences: preferences))

        let streamGate = StreamingPrivateAnswerGate()
        let model = BrowserCommandPaletteModel(
            browser: browser,
            space: browser.spaceModel(space.id),
            selectedTabID: shownTab.id,
            initialQuery: "",
            commands: commands,
            lookups: BrowserCommandPaletteLookups(
                suggestionDebounce: .zero,
                fetchSuggestions: { _ in
                    await MainActor.run { remoteSuggestionsCalled += 1 }
                    return ["remote"]
                },
                lookUpDefinition: { _ in nil },
                fetchWebSummary: { _ in nil },
                generativeDebounce: .zero,
                streamGenerativeAnswer: { lookup, onPartial in
                    await streamGate.run(lookup: lookup, onPartial: onPartial)
                },
                semanticMatches: { query, candidates in
                    guard query.contains("payment") else { return [] }
                    return candidates.compactMap { candidate in
                        candidate.text.contains("Stripe")
                            ? PaletteSemanticMatch(recordID: candidate.recordID, place: candidate.place, score: 0.91)
                            : nil
                    }
                }),
            isSourceAvailable: { _ in true },
            selectTab: { _, _ in false },
            openURL: { _, _, _ in false },
            dismiss: {})
        defer { model.stop() }

        // 1. Hybrid semantic @local recall finds Stripe receipt with zero remote calls.
        model.enter(PaletteScope.local)
        model.query = "payment invoice"
        await model.waitForPendingResults()
        XCTAssertTrue(model.items.contains { $0.row.tabID == receiptTab.id })
        XCTAssertEqual(remoteSuggestionsCalled, 0)

        // 2. @extract offers formats privately and dispatches extractPage on activation.
        model.enter(PaletteScope.extract)
        model.query = "json"
        await model.waitForPendingResults()
        let extractRow: PaletteRow = try XCTUnwrap(model.items.first?.row)
        XCTAssertEqual(extractRow.kind, PaletteRowKind.extractPage)
        XCTAssertEqual(extractRow.extractFormat, PaletteExtractFormat.json)
        model.activate(extractRow)
        XCTAssertEqual(extractedRequests.count, 1)
        XCTAssertEqual(extractedRequests.first?.0, .json)
        XCTAssertEqual(remoteSuggestionsCalled, 0)

        // 3. Progressive streaming shows partial text without making it copyable before final validation.
        let streamModel = BrowserCommandPaletteModel(
            browser: browser,
            space: browser.spaceModel(space.id),
            selectedTabID: shownTab.id,
            initialQuery: "",
            commands: commands,
            lookups: BrowserCommandPaletteLookups(
                suggestionDebounce: .zero,
                fetchSuggestions: { _ in [] },
                lookUpDefinition: { _ in nil },
                fetchWebSummary: { _ in nil },
                generativeDebounce: .zero,
                streamGenerativeAnswer: { lookup, onPartial in
                    await streamGate.run(lookup: lookup, onPartial: onPartial)
                }),
            isSourceAvailable: { _ in true },
            selectTab: { _, _ in false },
            openURL: { _, _, _ in false },
            dismiss: {})
        defer { streamModel.stop() }
        streamModel.isFieldFocused = true
        streamModel.query = "why is the sky blue?"
        await streamGate.waitForPartial()
        await Task.yield()
        XCTAssertEqual(streamModel.streamingGenerativeText, "Rayleigh scattering")
        XCTAssertNil(streamModel.tabCopyCandidate, "Streaming partial text must not be copyable before validation")
        await streamGate.finish()
        await streamModel.waitForPendingResults()
        XCTAssertNil(streamModel.streamingGenerativeText)
        let card: BrowserCommandPaletteItem = try XCTUnwrap(
            streamModel.items.first(where: { $0.row.card?.kind == PaletteCardKind.generativeAnswer }))
        XCTAssertEqual(card.row.card?.value, "Rayleigh scattering scatters shorter blue wavelengths.")
    }

    func testDeterministicPageExtractionFormatsSinglePageAndSplitComparison() async {
        let pageA = BrowserPageExtractionInput(
            title: "Starter Plan",
            url: URL(string: "https://acme.example/starter")!,
            markdown: "# Pricing\n- $10/month\n- 100 GB storage")
        let pageB = BrowserPageExtractionInput(
            title: "Pro Plan",
            url: URL(string: "https://beta.example/pro")!,
            markdown: "# Pricing\n- $25/month\n- 1 TB storage")

        let json = BrowserPageExtraction.deterministicExtract(pages: [pageA], format: .json)
        XCTAssertNotNil(try? JSONSerialization.jsonObject(with: Data(json.utf8)))

        let csv = BrowserPageExtraction.deterministicExtract(pages: [pageA], format: .csv)
        XCTAssertTrue(csv.contains("Pricing"))

        let comparison = BrowserPageExtraction.deterministicExtract(
            pages: [pageA, pageB], format: .compareSplitPanes)
        XCTAssertTrue(comparison.contains("| Attribute | Starter Plan | Pro Plan |"))
        XCTAssertTrue(comparison.contains("$10/month"))
        XCTAssertTrue(comparison.contains("$25/month"))
    }

    // MARK: - Actions - 6. Enhanced Pack Seeding, GitHub CDN Hosts & Embedded Local LLM

    func testPackInstallerSeedsBundledPackOnceRespectsRemovalAndAllowsGitHubCDNHosts() async throws {
        // GitHub Release CDN hosts are trusted over HTTPS; HTTP and unknown hosts are refused.
        for host in [
            "odebrowser.com", "cdn.odebrowser.com", "downloads.odebrowser.com",
            "github.com", "objects.githubusercontent.com", "release-assets.githubusercontent.com",
        ] {
            let httpsURL = try XCTUnwrap(URL(string: "https://\(host)/intelligence/enhanced-local-ai.tar"))
            let httpURL = try XCTUnwrap(URL(string: "http://\(host)/intelligence/enhanced-local-ai.tar"))
            XCTAssertTrue(BrowserIntelligencePackManifest.isAllowedDownloadURL(httpsURL), host)
            XCTAssertFalse(BrowserIntelligencePackManifest.isAllowedDownloadURL(httpURL), host)
        }
        XCTAssertFalse(
            BrowserIntelligencePackManifest.isAllowedDownloadURL(
                try XCTUnwrap(URL(string: "https://untrusted.example/pack.tar"))))

        let tempRoot = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempRoot) }
        let seedDir = tempRoot.appendingPathComponent("SeedPacks", isDirectory: true)
        try FileManager.default.createDirectory(at: seedDir, withIntermediateDirectories: true)

        let signingKey = Curve25519.Signing.PrivateKey()
        let (manifest, archive) = try makeSignedPack(
            signingKey: signingKey, packID: .enhancedLocalAI, includeLLM: true)
        try JSONEncoder().encode(manifest).write(to: seedDir.appendingPathComponent("manifest-v1.json"))
        try archive.write(to: seedDir.appendingPathComponent("enhanced-local-ai.tar"))

        let suiteName = "ode.seed.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let installer = makeInstaller(root: tempRoot, publicKey: signingKey.publicKey)
        let firstSeeded = await installer.seedBundledPackIfNeeded(seedDirectory: seedDir, defaultsSuiteName: suiteName)
        XCTAssertTrue(firstSeeded)
        let llmURL = await installer.installedLLMURL()
        XCTAssertNotNil(llmURL)
        XCTAssertTrue(defaults.bool(forKey: BrowserIntelligencePreference.enabledKey))
        XCTAssertEqual(
            defaults.string(forKey: BrowserIntelligencePreference.providerKey),
            BrowserIntelligencePreference.Choice.enhancedLocal.name)

        // Removing the pack records the seeded hash so a subsequent launch does not force-reinstall.
        try await installer.removeUnifiedPack()
        let secondSeeded = await installer.seedBundledPackIfNeeded(seedDirectory: seedDir, defaultsSuiteName: suiteName)
        XCTAssertFalse(secondSeeded)
        let llmAfterRemove = await installer.installedLLMURL()
        XCTAssertNil(llmAfterRemove)

        // Respect explicit enabledKey = false on a fresh seed.
        let optOutSuite = "ode.seed.optout.\(UUID().uuidString)"
        let optOutDefaults = try XCTUnwrap(UserDefaults(suiteName: optOutSuite))
        defer { optOutDefaults.removePersistentDomain(forName: optOutSuite) }
        optOutDefaults.set(false, forKey: BrowserIntelligencePreference.enabledKey)
        let optOutSeeded = await installer.seedBundledPackIfNeeded(
            seedDirectory: seedDir, defaultsSuiteName: optOutSuite)
        XCTAssertTrue(optOutSeeded)
        XCTAssertFalse(optOutDefaults.bool(forKey: BrowserIntelligencePreference.enabledKey))
    }

    func testPackInstallerStreamsArchiveDirectlyFromFileURLAcrossChunkBoundaries() async throws {
        let tempRoot = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let signingKey = Curve25519.Signing.PrivateKey()
        let installer = makeInstaller(root: tempRoot, publicKey: signingKey.publicKey)

        // Include a >2 MiB payload so streaming SHA-256 and tar copy cross multiple 1 MiB chunks.
        let modelBytes = Data("mock-mlpackage-bytes".utf8)
        let vocabBytes = Data("[PAD]\n[UNK]\n".utf8)
        let multiChunkLLMBytes = Data(repeating: 0x5A, count: 2_300_000)
        let archive = BrowserIntelligencePackInstaller.buildTarArchive(entries: [
            ("semantic.mlpackage/Manifest.json", modelBytes, UInt8(ascii: "0")),
            ("vocab.txt", vocabBytes, UInt8(ascii: "0")),
            ("web-synthesis.gguf", multiChunkLLMBytes, UInt8(ascii: "0")),
        ])
        let manifest = try signManifest(
            signingKey: signingKey,
            archive: archive,
            files: [
                .init(
                    path: "semantic.mlpackage/Manifest.json",
                    sha256: BrowserIntelligencePackManifest.sha256Hex(of: modelBytes),
                    sizeBytes: Int64(modelBytes.count)),
                .init(
                    path: "vocab.txt",
                    sha256: BrowserIntelligencePackManifest.sha256Hex(of: vocabBytes),
                    sizeBytes: Int64(vocabBytes.count)),
                .init(
                    path: "web-synthesis.gguf",
                    sha256: BrowserIntelligencePackManifest.sha256Hex(of: multiChunkLLMBytes),
                    sizeBytes: Int64(multiChunkLLMBytes.count)),
            ],
            packID: .enhancedLocalAI)

        let archiveURL = tempRoot.appendingPathComponent("streamed-pack.tar")
        try archive.write(to: archiveURL)

        let receipt = try await installer.install(manifest: manifest, archiveFileURL: archiveURL)
        XCTAssertEqual(receipt.packID, .enhancedLocalAI)
        XCTAssertEqual(receipt.llmRelativePath, "web-synthesis.gguf")
        let installedLLMURL = await installer.installedLLMURL(for: .enhancedLocalAI)
        let installedLLM = try XCTUnwrap(installedLLMURL)
        let installedData = try Data(contentsOf: installedLLM)
        XCTAssertEqual(installedData, multiChunkLLMBytes)
        let attributes = try FileManager.default.attributesOfItem(atPath: installedLLM.path)
        let permissions = (attributes[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(permissions, 0o600)

        // Flipping one byte on disk must be rejected by streaming archive digest verification.
        var tampered = archive
        tampered[tampered.count - 513] ^= 0xFF
        let tamperedURL = tempRoot.appendingPathComponent("tampered-pack.tar")
        try tampered.write(to: tamperedURL)
        await assertThrowsPackFailure(.archiveDigestMismatch) {
            try await installer.install(manifest: manifest, archiveFileURL: tamperedURL)
        }
    }

    func testEmbeddedLocalLLMRunnerEnforcesBearerAuthStreamsAndEvictsChildProcess() async throws {
        let tempRoot = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let mockHelperURL = try writeMockLocalLLMHelper(in: tempRoot)
        let mockGGUFURL = tempRoot.appendingPathComponent("web-synthesis.gguf")
        try Data("mock-gguf".utf8).write(to: mockGGUFURL)

        let lifecycle = BrowserIntelligencePackLifecycle(
            idleTimeout: .milliseconds(250),
            lowPowerIdleTimeout: .milliseconds(100),
            isLowPowerMode: { false },
            observeSystemEvents: false)
        let runner = EmbeddedLocalLLMRunner(
            lifecycle: lifecycle,
            helperURLProvider: { mockHelperURL },
            modelURLProvider: { mockGGUFURL },
            startupTimeout: .seconds(10),
            observeTermination: false)
        let provider = EmbeddedLocalLLMProvider(runner: runner)

        let availability = await provider.availability()
        XCTAssertTrue(availability.isAvailable)
        XCTAssertTrue(availability.summary.contains("32K"))

        let reply = try await provider.complete(instructions: "Be concise.", prompt: "Summarize pricing.")
        XCTAssertEqual(reply, "BEARER_OK:Summarize pricing.")
        let runningAfterComplete = await runner.isRunning()
        XCTAssertTrue(runningAfterComplete)

        var streamed = ""
        for try await chunk in provider.stream(instructions: "Stream.", prompt: "Hello") {
            streamed += chunk
        }
        XCTAssertEqual(streamed, "Chunk1 Chunk2")

        // Idle timeout evicts the resident child process back to 0 MB.
        try await Task.sleep(for: .milliseconds(500))
        let runningAfterIdle = await runner.isRunning()
        XCTAssertFalse(runningAfterIdle)
    }

    func testPageExtractionSupports32KBudgetAndSelectsHighSignalTailChunks() async {
        let filler = (1...20).map { index in
            "## Background Section \(index)\n" + String(repeating: "General company overview text. ", count: 55)
        }.joined(separator: "\n\n")
        let tail = "## Quantum Warranty Pricing\n- Enterprise plan costs $49/seat with 5-year battery warranty."
        let fullMarkdown = filler + "\n\n" + tail
        XCTAssertGreaterThan(fullMarkdown.count, 30_000)

        let page = BrowserPageExtractionInput(
            title: "Hardware Specification",
            url: URL(string: "https://hardware.example/specs")!,
            markdown: fullMarkdown)

        // 1. With tight budget, semantic chunk selection retains the high-signal tail instead of chopping it off.
        let captured = CapturedPromptProvider()
        _ = await BrowserPageExtraction.extract(
            pages: [page],
            format: .brief,
            focus: "Quantum Warranty Pricing",
            using: captured,
            promptBudget: 2_000,
            sectionScorer: { _, candidates in
                Dictionary(
                    uniqueKeysWithValues: candidates.map { candidate in
                        (candidate.id, candidate.text.contains("Quantum Warranty") ? Float(0.98) : 0.05)
                    })
            })
        let tightPrompt = await captured.lastPrompt ?? ""
        XCTAssertTrue(tightPrompt.contains("Quantum Warranty Pricing"))
        XCTAssertTrue(tightPrompt.contains("$49/seat"))

        // 2. With 32K enhanced budget (24,000 chars), far more than the compact 4,800-char window is passed.
        let enhancedCapture = CapturedPromptProvider()
        _ = await BrowserPageExtraction.extract(
            pages: [page],
            format: .brief,
            focus: "Quantum Warranty Pricing",
            using: enhancedCapture,
            promptBudget: BrowserPageExtraction.enhancedPromptCharacterBudget,
            sectionScorer: { _, candidates in
                Dictionary(
                    uniqueKeysWithValues: candidates.map { candidate in
                        (candidate.id, candidate.text.contains("Quantum Warranty") ? Float(0.98) : 0.2)
                    })
            })
        let enhancedPrompt = await enhancedCapture.lastPrompt ?? ""
        XCTAssertGreaterThan(enhancedPrompt.count, 16_000)
        XCTAssertTrue(enhancedPrompt.contains("Quantum Warranty Pricing"))
    }

    func testSemanticIndexStoreRichSnippetIndexingAndSelectiveDeletion() async throws {
        let tempRoot = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempRoot) }
        let keyStore = InMemorySemanticIndexKeyStore()
        let store = BrowserSemanticIndexStore(directory: tempRoot, keyStore: keyStore)
        let profileID = UUID()

        await store.indexPageSnippet(
            url: "https://docs.stripe.com/webhooks#verify",
            title: "Verifying events",
            snippet: "Validate webhook signatures using HMAC SHA-256 signing secrets.",
            for: profileID, isPrivate: false, isLocked: false)
        await store.indexPageSnippet(
            url: "https://other.example/notes",
            title: "Meeting Notes",
            snippet: "Quarterly roadmap review and hiring goals.",
            for: profileID, isPrivate: false, isLocked: false)
        await store.indexPageSnippet(
            url: "https://private.example/secret",
            title: "Private Secret",
            snippet: "Never indexed.",
            for: profileID, isPrivate: true, isLocked: false)

        let afterIndex = await store.loadEntries(for: profileID, isPrivate: false, isLocked: false)
        XCTAssertNotNil(afterIndex["https://docs.stripe.com/webhooks"])
        XCTAssertNotNil(afterIndex["https://other.example/notes"])
        XCTAssertNil(afterIndex["https://private.example/secret"])

        await store.remove(url: "https://docs.stripe.com/webhooks#other-fragment", for: profileID)
        let afterURLRemove = await store.loadEntries(for: profileID, isPrivate: false, isLocked: false)
        XCTAssertNil(afterURLRemove["https://docs.stripe.com/webhooks"])
        XCTAssertNotNil(afterURLRemove["https://other.example/notes"])

        await store.remove(matchingHost: "other.example", for: profileID)
        let afterHostRemove = await store.loadEntries(for: profileID, isPrivate: false, isLocked: false)
        XCTAssertTrue(afterHostRemove.isEmpty)
    }

    // MARK: - Actions - Fixtures

    private func writeMockLocalLLMHelper(in directory: URL) throws -> URL {
        let script = """
            #!/usr/bin/env python3
            import argparse, json
            from http.server import BaseHTTPRequestHandler, HTTPServer

            parser = argparse.ArgumentParser()
            parser.add_argument("--host", required=True)
            parser.add_argument("--port", type=int, required=True)
            parser.add_argument("--api-key", required=True)
            parser.add_argument("-m", required=True)
            parser.add_argument("--ctx-size", type=int)
            parser.add_argument("-ngl", type=int)
            parser.add_argument("--parallel", type=int)
            parser.add_argument("--no-webui", action="store_true")
            args = parser.parse_args()
            expected_auth = f"Bearer {args.api_key}"

            class Handler(BaseHTTPRequestHandler):
                def log_message(self, *a):
                    pass
                def _authorized(self):
                    return self.headers.get("Authorization") == expected_auth
                def do_GET(self):
                    if not self._authorized():
                        self.send_response(401)
                        self.end_headers()
                        return
                    if self.path == "/health":
                        self.send_response(200)
                        self.end_headers()
                        self.wfile.write(b'{"status":"ok"}')
                        return
                    self.send_response(404)
                    self.end_headers()
                def do_POST(self):
                    if not self._authorized():
                        self.send_response(401)
                        self.end_headers()
                        return
                    length = int(self.headers.get("Content-Length", "0"))
                    body = json.loads(self.rfile.read(length).decode("utf-8"))
                    prompt = body["messages"][-1]["content"]
                    if body.get("stream"):
                        self.send_response(200)
                        self.send_header("Content-Type", "text/event-stream")
                        self.end_headers()
                        for part in ["Chunk1 ", "Chunk2"]:
                            payload = json.dumps({"choices": [{"delta": {"content": part}}]})
                            self.wfile.write(f"data: {payload}\\n\\n".encode("utf-8"))
                        self.wfile.write(b"data: [DONE]\\n\\n")
                        self.wfile.flush()
                        return
                    reply = json.dumps({"choices": [{"message": {"content": f"BEARER_OK:{prompt}"}}]}).encode("utf-8")
                    self.send_response(200)
                    self.send_header("Content-Type", "application/json")
                    self.send_header("Content-Length", str(len(reply)))
                    self.end_headers()
                    self.wfile.write(reply)

            HTTPServer((args.host, args.port), Handler).serve_forever()
            """
        let url = directory.appendingPathComponent("ode-local-llm")
        try Data(script.utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    private func makeTempDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ode-pack-tests-\(UUID().uuidString.lowercased())", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func makeInstaller(
        root: URL,
        publicKey: Curve25519.Signing.PublicKey,
        lifecycle: BrowserIntelligencePackLifecycle = BrowserIntelligencePackLifecycle(observeSystemEvents: false)
    ) -> BrowserIntelligencePackInstaller {
        BrowserIntelligencePackInstaller(
            baseDirectory: root,
            publicKey: publicKey,
            lifecycle: lifecycle,
            modelCompiler: { sourceURL in
                let compiled = sourceURL.deletingLastPathComponent()
                    .appendingPathComponent("compiled-\(UUID().uuidString.lowercased()).mlmodelc", isDirectory: true)
                try FileManager.default.createDirectory(at: compiled, withIntermediateDirectories: true)
                try Data("compiled-ane".utf8).write(to: compiled.appendingPathComponent("coremldata.bin"))
                return compiled
            })
    }

    private func makeSignedPack(
        signingKey: Curve25519.Signing.PrivateKey,
        packID: BrowserIntelligencePackID = .semanticANE,
        includeLLM: Bool = false
    ) throws -> (BrowserIntelligencePackManifest, Data) {
        let modelBytes = Data("mock-mlpackage-bytes".utf8)
        let vocabBytes = Data("[PAD]\n[UNK]\n[CLS]\n[SEP]\npayment\ninvoice\n".utf8)
        var entries: [(String, Data, UInt8)] = [
            (packID.modelFilename, modelBytes, UInt8(ascii: "0")),
            (packID.vocabularyFilename, vocabBytes, UInt8(ascii: "0")),
        ]
        var files: [BrowserIntelligencePackManifest.FileEntry] = [
            .init(
                path: packID.modelFilename,
                sha256: BrowserIntelligencePackManifest.sha256Hex(of: modelBytes),
                sizeBytes: Int64(modelBytes.count)),
            .init(
                path: packID.vocabularyFilename,
                sha256: BrowserIntelligencePackManifest.sha256Hex(of: vocabBytes),
                sizeBytes: Int64(vocabBytes.count)),
        ]
        if includeLLM, let llmName = packID.llmFilename {
            let llmBytes = Data("mock-gguf-weights".utf8)
            entries.append((llmName, llmBytes, UInt8(ascii: "0")))
            files.append(
                .init(
                    path: llmName,
                    sha256: BrowserIntelligencePackManifest.sha256Hex(of: llmBytes),
                    sizeBytes: Int64(llmBytes.count)))
        }
        let archive = BrowserIntelligencePackInstaller.buildTarArchive(entries: entries)
        let manifest = try signManifest(signingKey: signingKey, archive: archive, files: files, packID: packID)
        return (manifest, archive)
    }

    private func signManifest(
        signingKey: Curve25519.Signing.PrivateKey,
        archive: Data,
        files: [BrowserIntelligencePackManifest.FileEntry],
        packID: BrowserIntelligencePackID = .semanticANE,
        downloadURL: URL = URL(string: "https://odebrowser.com/intelligence/semantic-ane-1.0.0.tar")!,
        architecture: String = "arm64"
    ) throws -> BrowserIntelligencePackManifest {
        let unsigned = BrowserIntelligencePackManifest(
            version: "1.0.0",
            minOSVersion: "26.0",
            architecture: architecture,
            packID: packID,
            downloadURL: downloadURL,
            archiveSHA256: BrowserIntelligencePackManifest.sha256Hex(of: archive),
            sizeBytes: Int64(archive.count),
            files: files,
            signature: "")
        let sig = try signingKey.signature(for: unsigned.canonicalSigningPayload()).base64EncodedString()
        return BrowserIntelligencePackManifest(
            version: unsigned.version,
            minOSVersion: unsigned.minOSVersion,
            architecture: unsigned.architecture,
            packID: unsigned.packID,
            downloadURL: unsigned.downloadURL,
            archiveSHA256: unsigned.archiveSHA256,
            sizeBytes: unsigned.sizeBytes,
            files: unsigned.files,
            signature: sig)
    }

    private func assertThrowsPackFailure(
        _ expected: BrowserIntelligencePackFailure,
        file: StaticString = #filePath,
        line: UInt = #line,
        operation: () async throws -> Any
    ) async {
        do {
            _ = try await operation()
            XCTFail("Expected \(expected) but succeeded", file: file, line: line)
        } catch let failure as BrowserIntelligencePackFailure {
            XCTAssertEqual(failure, expected, file: file, line: line)
        } catch {
            XCTFail("Unexpected error \(error), expected \(expected)", file: file, line: line)
        }
    }
}

private actor StreamingPrivateAnswerGate {
    private var partialContinuation: CheckedContinuation<Void, Never>?
    private var finishContinuation: CheckedContinuation<Void, Never>?
    private var emittedPartial = false

    func run(
        lookup: PaletteGenerativeLookup,
        onPartial: @Sendable (String) async -> Void
    ) async -> PaletteGenerativeResult {
        await onPartial("Rayleigh scattering")
        emittedPartial = true
        partialContinuation?.resume()
        partialContinuation = nil
        await withCheckedContinuation { continuation in
            finishContinuation = continuation
        }
        return PaletteGenerativeResult(
            lookup: lookup, text: "Rayleigh scattering scatters shorter blue wavelengths.", status: .answered)
    }

    func waitForPartial() async {
        guard !emittedPartial else { return }
        await withCheckedContinuation { continuation in
            partialContinuation = continuation
        }
    }

    func finish() {
        finishContinuation?.resume()
        finishContinuation = nil
    }
}

private actor CapturedPromptProvider: BrowserIntelligenceProvider {
    private(set) var lastPrompt: String?

    func availability() async -> BrowserIntelligenceAvailability {
        BrowserIntelligenceAvailability(isAvailable: true, summary: "Mock")
    }

    func complete(instructions: String, prompt: String) async throws -> String {
        lastPrompt = prompt
        return "# Extracted Summary\n- Captured \(prompt.count) chars"
    }
}
