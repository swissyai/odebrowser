import Darwin
import Foundation
import Security

#if os(macOS)
    import AppKit
#endif

/// On-demand, zero-idle-RAM local Metal LLM runner wrapping `ode-local-llm`
/// (`Contents/Helpers/ode-local-llm`).
///
/// The helper process is spawned only when a completion or stream is requested,
/// bound strictly to `127.0.0.1` on an ephemeral port with a fresh per-launch
/// 32-byte bearer token kept only in memory, and evicted by
/// `BrowserIntelligencePackLifecycle` after 60 seconds of inactivity, on Low
/// Power Mode, on OS memory pressure, or when Ode quits.
actor EmbeddedLocalLLMRunner {
    // MARK: - Types

    enum Failure: LocalizedError, Equatable, Sendable {
        case unsupportedPlatform
        case helperUnavailable
        case modelNotInstalled
        case portAllocationFailed
        case tokenGenerationFailed
        case launchFailed(String)
        case startupTimedOut
        case unexpectedStatus(Int)
        case unreadableAnswer

        var errorDescription: String? {
            switch self {
            case .unsupportedPlatform:
                String(localized: "Ode’s embedded local model runs on macOS.")
            case .helperUnavailable:
                String(localized: "Ode’s local model runtime isn’t bundled in this build.")
            case .modelNotInstalled:
                String(localized: "Install the Enhanced Local AI Pack to use Ode’s 32K local model.")
            case .portAllocationFailed:
                String(localized: "Couldn’t allocate a local port for Ode’s model runtime.")
            case .tokenGenerationFailed:
                String(localized: "Couldn’t generate a session token for Ode’s model runtime.")
            case .launchFailed(let detail):
                String(localized: "Couldn’t start Ode’s local model runtime (\(detail)).")
            case .startupTimedOut:
                String(localized: "Ode’s local model runtime didn’t become ready in time.")
            case .unexpectedStatus(let status):
                String(localized: "Ode’s local model runtime answered with status \(status).")
            case .unreadableAnswer:
                String(localized: "Ode’s local model runtime answer couldn’t be read.")
            }
        }
    }

    private struct ChatRequest: Encodable {
        struct Message: Encodable {
            let role: String
            let content: String
        }

        let model: String
        let messages: [Message]
        let stream: Bool
        let temperature: Double
    }

    private struct ChatResponse: Decodable {
        struct Choice: Decodable {
            struct Message: Decodable {
                let content: String
            }

            let message: Message
        }

        let choices: [Choice]
    }

    private struct ChatStreamChunk: Decodable {
        struct Choice: Decodable {
            struct Delta: Decodable {
                let content: String?
            }

            let delta: Delta?
        }

        let choices: [Choice]
    }

    private final class RedirectRefusal: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest
        ) async -> URLRequest? {
            nil
        }
    }

    #if os(macOS)
        /// Holds one live `ode-local-llm` child process and terminates it with
        /// `SIGTERM` (and a 1-second `SIGKILL` fallback) upon eviction or quit.
        final class ResidentProcess: BrowserIntelligenceResidentResource, @unchecked Sendable {
            // MARK: - Variables

            let port: UInt16
            let token: String
            private let process: Process
            private let lock = NSLock()
            private var released = false

            var isRunning: Bool {
                lock.withLock { !released && process.isRunning }
            }

            var processIdentifier: pid_t {
                process.processIdentifier
            }

            // MARK: - Initializers

            init(process: Process, port: UInt16, token: String) {
                self.process = process
                self.port = port
                self.token = token
            }

            deinit {
                release()
            }

            // MARK: - Actions - Lifecycle

            func release() {
                let pidToStop: pid_t? = lock.withLock {
                    guard !released else { return nil }
                    released = true
                    guard process.isRunning else { return nil }
                    let pid = process.processIdentifier
                    process.terminate()
                    return pid
                }
                guard let pid = pidToStop, pid > 0 else { return }
                let proc = process
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + .seconds(1)) {
                    if proc.isRunning {
                        _ = Darwin.kill(pid, SIGKILL)
                    }
                }
            }
        }
    #endif

    // MARK: - Static Variables

    static let shared = EmbeddedLocalLLMRunner()
    static let helperRelativePath = "Contents/Helpers/ode-local-llm"
    static let defaultContextSize = 16_384
    static let defaultGPULayers = 99
    static let defaultParallelSlots = 1
    static let defaultStartupTimeout: Duration = .seconds(20)
    static let defaultRequestTimeout: TimeInterval = 90
    static let defaultTemperature = 0.2

    private static let redirectRefusal = RedirectRefusal()

    // MARK: - Variables

    private let installer: BrowserIntelligencePackInstaller
    private let lifecycle: BrowserIntelligencePackLifecycle
    private let helperURLProvider: @Sendable () -> URL?
    private let modelURLProvider: (@Sendable () async -> URL?)?
    private let startupTimeout: Duration
    private let requestTimeout: TimeInterval
    private let session: URLSession
    private var terminationObserver: (any NSObjectProtocol)?

    // MARK: - Initializers

    init(
        installer: BrowserIntelligencePackInstaller = .shared,
        lifecycle: BrowserIntelligencePackLifecycle = .shared,
        helperURLProvider: @escaping @Sendable () -> URL? = EmbeddedLocalLLMRunner.defaultHelperURL,
        modelURLProvider: (@Sendable () async -> URL?)? = nil,
        startupTimeout: Duration = defaultStartupTimeout,
        requestTimeout: TimeInterval = defaultRequestTimeout,
        observeTermination: Bool = true
    ) {
        self.installer = installer
        self.lifecycle = lifecycle
        self.helperURLProvider = helperURLProvider
        self.modelURLProvider = modelURLProvider
        self.startupTimeout = startupTimeout
        self.requestTimeout = requestTimeout
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = requestTimeout
        configuration.timeoutIntervalForResource = requestTimeout
        self.session = URLSession(configuration: configuration)
        if observeTermination {
            Task { await self.startTerminationObserver() }
        }
    }

    isolated deinit {
        if let observer = terminationObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    // MARK: - Actions - Availability

    nonisolated static func defaultHelperURL() -> URL? {
        #if os(macOS)
            return Bundle.main.bundleURL.appendingPathComponent(helperRelativePath)
        #else
            return nil
        #endif
    }

    nonisolated func isHelperAvailable() -> Bool {
        #if os(macOS)
            guard let url = helperURLProvider() else { return false }
            return FileManager.default.isExecutableFile(atPath: url.path)
        #else
            return false
        #endif
    }

    func isModelInstalled() async -> Bool {
        await resolveModelURL() != nil
    }

    func isAvailable() async -> Bool {
        guard isHelperAvailable() else { return false }
        return await isModelInstalled()
    }

    func isRunning() async -> Bool {
        for packID in BrowserIntelligencePackID.all {
            if await lifecycle.isLoaded(packID, slot: BrowserIntelligencePackLifecycle.localLLMSlot) {
                return true
            }
        }
        return false
    }

    /// Evicts any running `ode-local-llm` child process immediately.
    func evictNow() async {
        for packID in BrowserIntelligencePackID.all {
            await lifecycle.evict(packID, slot: BrowserIntelligencePackLifecycle.localLLMSlot)
        }
    }

    // MARK: - Actions - Completion

    func complete(instructions: String, prompt: String) async throws -> String {
        #if os(macOS)
            let resident = try await acquireProcess()
            let request = try chatRequest(
                port: resident.port, token: resident.token, instructions: instructions, prompt: prompt, stream: false)
            let (data, response) = try await session.data(for: request, delegate: Self.redirectRefusal)
            guard let status = (response as? HTTPURLResponse)?.statusCode else { throw Failure.unreadableAnswer }
            guard (200...299).contains(status) else { throw Failure.unexpectedStatus(status) }
            let decoded = try? JSONDecoder().decode(ChatResponse.self, from: data)
            guard let content = decoded?.choices.first?.message.content else { throw Failure.unreadableAnswer }
            return content
        #else
            throw Failure.unsupportedPlatform
        #endif
    }

    nonisolated func stream(instructions: String, prompt: String) -> AsyncThrowingStream<String, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    #if os(macOS)
                        try await self.performStream(
                            instructions: instructions, prompt: prompt, continuation: continuation)
                    #else
                        throw Failure.unsupportedPlatform
                    #endif
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    #if os(macOS)
        private func performStream(
            instructions: String,
            prompt: String,
            continuation: AsyncThrowingStream<String, any Error>.Continuation
        ) async throws {
            let resident = try await acquireProcess()
            let request = try chatRequest(
                port: resident.port, token: resident.token, instructions: instructions, prompt: prompt, stream: true)
            let (bytes, response) = try await session.bytes(for: request, delegate: Self.redirectRefusal)
            guard let status = (response as? HTTPURLResponse)?.statusCode else { throw Failure.unreadableAnswer }
            guard (200...299).contains(status) else { throw Failure.unexpectedStatus(status) }
            for try await line in bytes.lines {
                try Task.checkCancellation()
                guard let chunk = Self.streamDelta(from: line) else { continue }
                if chunk.isDone { break }
                if !chunk.text.isEmpty { continuation.yield(chunk.text) }
            }
            continuation.finish()
        }
    #endif

    // MARK: - Actions - Process Management

    private func resolveModelURL() async -> URL? {
        if let modelURLProvider {
            return await modelURLProvider()
        }
        return await installer.installedLLMURL()
    }

    private func resolvePackID() async -> BrowserIntelligencePackID {
        if await installer.installedLLMURL(for: .enhancedLocalAI) != nil {
            return .enhancedLocalAI
        }
        return .semanticANE
    }

    #if os(macOS)
        private func acquireProcess() async throws -> ResidentProcess {
            guard let helperURL = helperURLProvider(), FileManager.default.isExecutableFile(atPath: helperURL.path)
            else {
                throw Failure.helperUnavailable
            }
            guard let modelURL = await resolveModelURL(), FileManager.default.fileExists(atPath: modelURL.path) else {
                throw Failure.modelNotInstalled
            }
            let packID = await resolvePackID()
            let resident: ResidentProcess = try await lifecycle.acquire(
                packID,
                slot: BrowserIntelligencePackLifecycle.localLLMSlot,
                loader: { [session, startupTimeout] in
                    try await Self.spawnAndWaitForReady(
                        helperURL: helperURL,
                        modelURL: modelURL,
                        session: session,
                        startupTimeout: startupTimeout)
                })
            if !resident.isRunning {
                await lifecycle.evict(packID, slot: BrowserIntelligencePackLifecycle.localLLMSlot)
                return try await lifecycle.acquire(
                    packID,
                    slot: BrowserIntelligencePackLifecycle.localLLMSlot,
                    loader: { [session, startupTimeout] in
                        try await Self.spawnAndWaitForReady(
                            helperURL: helperURL,
                            modelURL: modelURL,
                            session: session,
                            startupTimeout: startupTimeout)
                    })
            }
            return resident
        }

        private static func spawnAndWaitForReady(
            helperURL: URL,
            modelURL: URL,
            session: URLSession,
            startupTimeout: Duration
        ) async throws -> ResidentProcess {
            let port = try allocateLoopbackPort()
            let token = try generateBearerToken()
            let process = Process()
            process.executableURL = helperURL
            process.arguments = [
                "--host", "127.0.0.1",
                "--port", String(port),
                "--api-key", token,
                "-m", modelURL.path,
                "--ctx-size", String(defaultContextSize),
                "-ngl", String(defaultGPULayers),
                "--parallel", String(defaultParallelSlots),
                "--no-webui",
            ]
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            do {
                try process.run()
            } catch {
                throw Failure.launchFailed(error.localizedDescription)
            }
            let resident = ResidentProcess(process: process, port: port, token: token)
            do {
                try await waitForHealth(resident: resident, session: session, timeout: startupTimeout)
                return resident
            } catch {
                resident.release()
                throw error
            }
        }

        private static func waitForHealth(
            resident: ResidentProcess,
            session: URLSession,
            timeout: Duration
        ) async throws {
            let deadline = ContinuousClock.now + timeout
            guard let url = URL(string: "http://127.0.0.1:\(resident.port)/health") else {
                throw Failure.portAllocationFailed
            }
            var request = URLRequest(url: url, timeoutInterval: 2)
            request.setValue("Bearer \(resident.token)", forHTTPHeaderField: "Authorization")
            while ContinuousClock.now < deadline {
                try Task.checkCancellation()
                guard resident.isRunning else { throw Failure.launchFailed("process exited during startup") }
                if let (_, response) = try? await session.data(for: request, delegate: redirectRefusal),
                    (response as? HTTPURLResponse)?.statusCode == 200
                {
                    return
                }
                try await Task.sleep(for: .milliseconds(100))
            }
            throw Failure.startupTimedOut
        }

        private static func allocateLoopbackPort() throws -> UInt16 {
            let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
            guard fd >= 0 else { throw Failure.portAllocationFailed }
            defer { Darwin.close(fd) }

            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = 0
            addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

            let bound = withUnsafePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    Darwin.bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            guard bound == 0 else { throw Failure.portAllocationFailed }

            var resolved = sockaddr_in()
            var length = socklen_t(MemoryLayout<sockaddr_in>.size)
            let named = withUnsafeMutablePointer(to: &resolved) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    Darwin.getsockname(fd, sockPtr, &length)
                }
            }
            guard named == 0 else { throw Failure.portAllocationFailed }
            return UInt16(bigEndian: resolved.sin_port)
        }

        private static func generateBearerToken() throws -> String {
            var bytes = [UInt8](repeating: 0, count: 32)
            guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
                throw Failure.tokenGenerationFailed
            }
            return bytes.map { String(format: "%02x", $0) }.joined()
        }
    #endif

    private func startTerminationObserver() {
        #if os(macOS)
            terminationObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.willTerminateNotification, object: nil, queue: nil
            ) { [weak self] _ in
                guard let self else { return }
                Task { await self.evictNow() }
            }
        #endif
    }

    // MARK: - Actions - Requests

    private func chatRequest(
        port: UInt16,
        token: String,
        instructions: String,
        prompt: String,
        stream: Bool
    ) throws -> URLRequest {
        guard let url = URL(string: "http://127.0.0.1:\(port)/v1/chat/completions") else {
            throw Failure.portAllocationFailed
        }
        let body = ChatRequest(
            model: "local",
            messages: [
                ChatRequest.Message(role: "system", content: instructions),
                ChatRequest.Message(role: "user", content: prompt),
            ],
            stream: stream,
            temperature: Self.defaultTemperature)
        var request = URLRequest(url: url, timeoutInterval: requestTimeout)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(stream ? "text/event-stream" : "application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONEncoder().encode(body)
        return request
    }

    private static func streamDelta(from line: String) -> (text: String, isDone: Bool)? {
        guard line.hasPrefix("data:") else { return nil }
        let payload = line.dropFirst("data:".count).trimmingCharacters(in: .whitespaces)
        if payload == "[DONE]" { return ("", true) }
        guard let decoded = try? JSONDecoder().decode(ChatStreamChunk.self, from: Data(payload.utf8)),
            let delta = decoded.choices.first?.delta?.content
        else { return nil }
        return (delta, false)
    }
}
