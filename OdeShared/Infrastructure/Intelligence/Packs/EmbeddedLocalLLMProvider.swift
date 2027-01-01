import Foundation

/// On-device 32K local model provider backed by `EmbeddedLocalLLMRunner`.
///
/// Runs `ode-local-llm` strictly on `127.0.0.1` on demand and evicts it after
/// 60 seconds of inactivity (or immediately on Low Power Mode / memory
/// pressure), keeping idle RAM/GPU/CPU at 0.
struct EmbeddedLocalLLMProvider: BrowserIntelligenceProvider {
    // MARK: - Variables

    private let runner: EmbeddedLocalLLMRunner

    // MARK: - Initializers

    init(runner: EmbeddedLocalLLMRunner = .shared) {
        self.runner = runner
    }

    // MARK: - Actions - Availability

    func availability() async -> BrowserIntelligenceAvailability {
        #if os(macOS)
            guard await runner.isModelInstalled() else {
                return BrowserIntelligenceAvailability(
                    isAvailable: false,
                    summary: String(
                        localized: "Install the Enhanced Local AI Pack below to use Ode’s 32K local model."))
            }
            guard runner.isHelperAvailable() else {
                return BrowserIntelligenceAvailability(
                    isAvailable: false,
                    summary: String(localized: "Ode’s local model runtime isn’t bundled in this build."))
            }
            return BrowserIntelligenceAvailability(
                isAvailable: true,
                summary: String(localized: "Ready on Apple Silicon (32K context, 0 MB idle RAM)"))
        #else
            return BrowserIntelligenceAvailability(
                isAvailable: false,
                summary: String(localized: "Ode’s 32K local model runs on Mac."))
        #endif
    }

    // MARK: - Actions - Completion

    func complete(instructions: String, prompt: String) async throws -> String {
        try await runner.complete(instructions: instructions, prompt: prompt)
    }

    func stream(instructions: String, prompt: String) -> AsyncThrowingStream<String, any Error> {
        runner.stream(instructions: instructions, prompt: prompt)
    }
}
