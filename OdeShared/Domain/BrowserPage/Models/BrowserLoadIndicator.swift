import Foundation

/// The line a page draws along its top edge while it loads, worked out from
/// the engine's own loading state alone: it waits `appearDelay` before it
/// shows, so a quick load shows nothing; while the load runs it follows the
/// engine's progress and creeps on toward `creepCeiling`, so it never stands
/// still; and once the engine stops it closes within `closeDuration`, running
/// to the end when the load finished and fading where it stands when the load
/// failed or was stopped. Nothing keeps it after it closes.
struct BrowserLoadIndicator: Equatable, Sendable {
    // MARK: - Types

    /// How a load ended.
    enum Ending: Equatable, Sendable {
        /// The document finished loading.
        case finished
        /// The load failed with an error the page shows.
        case failed
        /// The load stopped without a document or an error: the person or the
        /// app stopped it, it became a download, or something cancelled it.
        case cancelled

        /// How a load the engine reported `failure` for ended: a failure the
        /// page shows, or nil for an interruption that is none.
        init(failure: PageFailure?) {
            self = failure == nil ? .cancelled : .failed
        }
    }

    /// What the line does now.
    enum Phase: Equatable, Sendable {
        /// Nothing is loading, or a load is too young to show.
        case idle
        /// A load began at `since` and has not run `appearDelay` yet.
        case waiting(since: TimeInterval)
        /// A load that began at `since` is showing.
        case loading(since: TimeInterval)
        /// The load ended as `ending` at `at`, with the line standing at `from`.
        case closing(ending: Ending, at: TimeInterval, from: Double)
    }

    /// What one frame draws.
    struct Frame: Equatable, Sendable {
        static let hidden = Frame(fraction: 0, opacity: 0, highlight: nil)

        /// How far along the edge the line reaches, from 0 to 1.
        var fraction: Double
        var opacity: Double
        /// Where the travelling highlight's middle stands along the line, from
        /// 0 to 1 of its length, or nil when none travels.
        var highlight: Double?

        var isVisible: Bool { opacity > 0 && fraction > 0 }
    }

    // MARK: - Static Variables

    /// A load shorter than this shows nothing.
    static let appearDelay: TimeInterval = 0.25
    /// The longest the line takes to leave once the engine stops.
    static let closeDuration: TimeInterval = 0.2
    /// Of `closeDuration`, how long a finished load takes to reach the end
    /// before it fades.
    static let finishRun: TimeInterval = 0.12
    /// How long the line takes to come in.
    static let fadeIn: TimeInterval = 0.15
    /// How far creeping alone takes the line.
    static let creepCeiling = 0.9
    /// How quickly creeping closes the gap to `creepCeiling`: a third of it
    /// in this many seconds.
    static let creepPace: TimeInterval = 1.6
    /// How long the highlight takes to travel the line once.
    static let highlightPeriod: TimeInterval = 1.1
    /// The steps the line takes in Reduce Motion, as shares of the edge.
    static let reducedMotionStep = 0.25

    // MARK: - Variables

    private(set) var phase = Phase.idle
    /// The furthest the engine reported this load had come.
    private(set) var progress = 0.0

    /// Whether the line may draw anything now or later in this load. A close
    /// stays active until `settle(at:)` sees it has run its course; until then
    /// the page keeps drawing frames for it.
    var isActive: Bool { phase != .idle }

    /// When the close under way has run its course, or nil when none is.
    var closeEnds: TimeInterval? {
        guard case .closing(_, let at, _) = phase else { return nil }
        return at + Self.closeDuration
    }

    // MARK: - Mutators

    /// The engine began loading at `time`. A load that begins while the last
    /// one's line is still leaving shows at once, without waiting again.
    mutating func started(at time: TimeInterval) {
        switch phase {
        case .waiting, .loading: return
        case .closing(_, _, let from) where from > 0:
            phase = .loading(since: time - Self.appearDelay - Self.fadeIn)
        default:
            phase = .waiting(since: time)
        }
        progress = 0
    }

    /// The engine reports the load has come `value` of the way.
    mutating func progressed(_ value: Double) {
        guard isActive else { return }
        progress = max(progress, min(max(value, 0), 1))
    }

    /// The engine stopped loading at `time`, the load ending as `ending`.
    /// A load that never showed leaves nothing behind.
    mutating func ended(_ ending: Ending, at time: TimeInterval, reduceMotion: Bool = false) {
        switch phase {
        case .idle, .closing:
            return
        case .waiting(let since) where time - since < Self.appearDelay:
            phase = .idle
        case .waiting, .loading:
            let from = frame(at: time, reduceMotion: reduceMotion).fraction
            phase = from > 0 ? .closing(ending: ending, at: time, from: from) : .idle
        }
    }

    /// Returns to idle once the close under way has run `closeDuration` by
    /// `time`, so nothing goes on drawing after the line has gone. A load that
    /// started since is left as it is.
    mutating func settle(at time: TimeInterval) {
        guard let closeEnds, time >= closeEnds - 1e-6 else { return }
        phase = .idle
        progress = 0
    }

    // MARK: - Actions - Drawing

    /// What the line draws at `time`. Once a close has run `closeDuration`,
    /// or before a load has run `appearDelay`, it draws nothing.
    func frame(at time: TimeInterval, reduceMotion: Bool = false) -> Frame {
        switch phase {
        case .idle:
            return .hidden
        case .waiting(let since):
            guard time - since >= Self.appearDelay else { return .hidden }
            return loadingFrame(shownFor: time - since - Self.appearDelay, reduceMotion: reduceMotion)
        case .loading(let since):
            return loadingFrame(shownFor: max(0, time - since - Self.appearDelay), reduceMotion: reduceMotion)
        case .closing(let ending, let at, let from):
            let elapsed = time - at
            // A microsecond's grace keeps clock arithmetic from drawing one
            // frame past the close.
            guard from > 0, elapsed < Self.closeDuration - 1e-6 else { return .hidden }
            if ending == .finished && !reduceMotion {
                let run = min(1, max(0, elapsed / Self.finishRun))
                let fade = max(0, elapsed - Self.finishRun) / (Self.closeDuration - Self.finishRun)
                return Frame(fraction: from + (1 - from) * run, opacity: 1 - min(1, fade), highlight: nil)
            }
            let fraction = ending == .finished ? 1 : from
            return Frame(fraction: fraction, opacity: 1 - min(1, elapsed / Self.closeDuration), highlight: nil)
        }
    }

    /// The line `shown` seconds after it appeared: the engine's progress or,
    /// beyond it, how far creeping has taken it, with the highlight's place.
    private func loadingFrame(shownFor shown: TimeInterval, reduceMotion: Bool) -> Frame {
        let opacity = min(1, shown / Self.fadeIn)
        if reduceMotion {
            let stepped = max(
                Self.reducedMotionStep, (progress / Self.reducedMotionStep).rounded(.down) * Self.reducedMotionStep)
            return Frame(fraction: min(1, stepped), opacity: opacity, highlight: nil)
        }
        let crept = Self.creepCeiling * (1 - pow(2.0 / 3.0, shown / Self.creepPace))
        let fraction = min(1, max(progress, crept, 0.02))
        let highlight = (shown / Self.highlightPeriod).truncatingRemainder(dividingBy: 1)
        return Frame(fraction: fraction, opacity: opacity, highlight: highlight)
    }
}
