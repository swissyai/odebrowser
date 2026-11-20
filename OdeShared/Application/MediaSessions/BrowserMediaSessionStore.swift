import Foundation
import Observation

@MainActor
protocol BrowserMediaSessionCommandEndpoint: AnyObject {
    func performMediaSessionAction(
        _ action: MediaSessionAction,
        documentIdentifier: String
    )

    func setMediaSessionMuted(
        _ muted: Bool,
        documentIdentifier: String
    )
}

struct BrowserMediaSessionPageEvent: Equatable, Sendable {
    let documentIdentifier: String
    let sequence: UInt64
    let location: String
    let isInvalidated: Bool
    let hasActiveSession: Bool
    let title: String?
    let artist: String?
    let album: String?
    let artworkData: Data?
    let playbackState: BrowserMediaSessionPlaybackState
    let isAudible: Bool
    let isMuted: Bool
    let availableActions: Set<MediaSessionAction>
    /// Where playback stands, when the page says.
    var position: BrowserMediaSessionPosition? = nil
    /// Whether the playing element is a video, where the page plays one; nil
    /// for a session no element plays, or an engine that does not say.
    var isVideo: Bool? = nil
    /// Whether the person started or controlled what plays, with a click, tap
    /// or key on it since it loaded; nil for an engine that does not say.
    var isEngaged: Bool? = nil
    /// Whether the page bridge omitted unchanged artwork bytes since the prior
    /// report for this document.
    var artworkUnchanged: Bool = false
}

/// Where a session's playback stands: how far in, how long it is, and how
/// fast it advances (0 while paused), as of when the page said so.
struct BrowserMediaSessionPosition: Equatable, Sendable {
    /// The longest a position may claim, which a live stream's sentinel
    /// durations exceed.
    static let maximumDuration: TimeInterval = 7 * 24 * 60 * 60

    let elapsed: TimeInterval
    let duration: TimeInterval
    let rate: Double
    let reportedAt: Date

    /// How far in playback is at `date`, moving on at `rate` since the page
    /// said, held to the duration.
    func elapsed(at date: Date) -> TimeInterval {
        min(max(elapsed + max(0, date.timeIntervalSince(reportedAt)) * rate, 0), duration)
    }

    /// How much of the whole has played at `date`, from 0 to 1.
    func fraction(at date: Date) -> Double {
        duration > 0 ? elapsed(at: date) / duration : 0
    }

    /// The position a page message describes, or nil for a missing, live or
    /// malformed one.
    static func decode(_ value: Any?, at date: Date) -> BrowserMediaSessionPosition? {
        guard let value = value as? [String: Any],
            let duration = (value["duration"] as? NSNumber)?.doubleValue, duration.isFinite, duration > 0,
            duration <= maximumDuration,
            let elapsed = (value["elapsed"] as? NSNumber)?.doubleValue, elapsed.isFinite,
            let rate = (value["rate"] as? NSNumber)?.doubleValue, rate.isFinite, rate >= 0, rate <= 16
        else { return nil }
        return BrowserMediaSessionPosition(
            elapsed: min(max(elapsed, 0), duration), duration: duration, rate: rate, reportedAt: date)
    }
}

enum BrowserMediaSessionPageEventDecoder {
    static let maximumTextLength = 512
    static let maximumDocumentIdentifierLength = 128
    static let maximumLocationLength = 4_096
    /// Preserve standards-provided artwork bytes whenever they fit the bounded
    /// native payload. Only a larger page resource is rasterized by the bridge.
    static let maximumArtworkInputBytes = 8 * 1_024 * 1_024
    static let maximumArtworkBytes = 4 * 1_024 * 1_024
    static let maximumArtworkDataURLCharacters = 5_600_128
    static let maximumArtworkSourceCharacters = 11_200_256
    static let maximumOversizeArtworkPixelSize = 2_048

    static func decode(_ body: Any, at date: Date = Date()) -> BrowserMediaSessionPageEvent? {
        guard let body = body as? [String: Any],
            (body["version"] as? Int) == 1,
            let documentIdentifier = boundedString(
                body["documentIdentifier"],
                maximum: maximumDocumentIdentifierLength
            ),
            let sequenceNumber = body["sequence"] as? NSNumber,
            let location = boundedString(
                body["location"],
                maximum: maximumLocationLength
            )
        else { return nil }

        let actions = Set(
            (body["actions"] as? [String] ?? []).compactMap(
                MediaSessionAction.init(pageName:)
            )
        )
        let playbackState =
            BrowserMediaSessionPlaybackState(
                rawValue: body["playbackState"] as? String ?? ""
            ) ?? .none
        let artworkUnchanged = body["artworkUnchanged"] as? Bool == true && body["artworkDataURL"] == nil
        let decodedArtwork =
            artworkUnchanged
            ? nil
            : artworkData(fromDataURL: body["artworkDataURL"] as? String)
        return BrowserMediaSessionPageEvent(
            documentIdentifier: documentIdentifier,
            sequence: sequenceNumber.uint64Value,
            location: location,
            isInvalidated: body["invalidated"] as? Bool == true,
            hasActiveSession: body["active"] as? Bool == true,
            title: boundedString(body["title"], maximum: maximumTextLength),
            artist: boundedString(body["artist"], maximum: maximumTextLength),
            album: boundedString(body["album"], maximum: maximumTextLength),
            artworkData: decodedArtwork,
            playbackState: playbackState,
            isAudible: body["audible"] as? Bool == true,
            isMuted: body["muted"] as? Bool == true,
            availableActions: actions,
            position: BrowserMediaSessionPosition.decode(body["position"], at: date),
            isVideo: (body["kind"] as? String).flatMap { ["video": true, "audio": false][$0] },
            isEngaged: body["engaged"] as? Bool == true,
            artworkUnchanged: artworkUnchanged
        )
    }

    static func artworkData(fromDataURL dataURL: String?) -> Data? {
        guard let dataURL,
            dataURL.count <= maximumArtworkDataURLCharacters,
            dataURL.hasPrefix("data:image/png;base64,")
                || dataURL.hasPrefix("data:image/jpeg;base64,")
                || dataURL.hasPrefix("data:image/webp;base64,")
        else { return nil }
        guard let comma = dataURL.firstIndex(of: ",") else { return nil }
        let encoded = String(dataURL[dataURL.index(after: comma)...])
        guard let data = Data(base64Encoded: encoded),
            data.count <= maximumArtworkBytes
        else { return nil }
        return data
    }

    private static func boundedString(
        _ value: Any?,
        maximum: Int
    ) -> String? {
        guard let value = value as? String else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= maximum else { return nil }
        return trimmed
    }
}

@Observable
@MainActor
final class BrowserMediaSessionStore: BrowserSidebarWidgetEventSource {
    private final class WeakEndpoint {
        weak var value: (any BrowserMediaSessionCommandEndpoint)?

        init(_ value: any BrowserMediaSessionCommandEndpoint) {
            self.value = value
        }
    }

    fileprivate struct TabAudioStatus: Equatable {
        let playbackState: BrowserMediaSessionPlaybackState
        let isAudible: Bool
        let isMuted: Bool
    }

    @Observable
    @MainActor
    fileprivate final class TabStatusSlot {
        var status: TabAudioStatus?
        @ObservationIgnored var snapshot: BrowserMediaSessionSnapshot?
    }

    fileprivate struct ArbitrationKey: Equatable {
        let id: BrowserMediaSessionID
        let ordinal: UInt64
        let playbackState: BrowserMediaSessionPlaybackState
        let isAudible: Bool
    }

    let kindID = BrowserSidebarWidgetKindID.nowPlaying
    /// Published sessions in the core's display order.
    private(set) var sessions: [BrowserMediaSessionSnapshot] = []

    @ObservationIgnored private var snapshotsByID: [BrowserMediaSessionID: BrowserMediaSessionSnapshot] = [:]
    @ObservationIgnored private var cachedArtworkByID: [BrowserMediaSessionID: Data] = [:]
    @ObservationIgnored private var endpointsByID: [BrowserMediaSessionID: WeakEndpoint] = [:]
    @ObservationIgnored private var ownersByID: [BrowserMediaSessionID: BrowserTabRuntimeAssignment] = [:]
    @ObservationIgnored private var lastSequenceByID: [BrowserMediaSessionID: UInt64] = [:]
    @ObservationIgnored private var sequenceOrder: [BrowserMediaSessionID] = []
    @ObservationIgnored private var retiredIDs: Set<BrowserMediaSessionID> = []
    @ObservationIgnored private var ordinalByID: [BrowserMediaSessionID: UInt64] = [:]
    @ObservationIgnored private var nextOrdinal: UInt64 = 1
    @ObservationIgnored private var subscribers: [UUID: AsyncStream<[BrowserSidebarWidgetInstance]>.Continuation] = [:]
    @ObservationIgnored
    private var sessionSubscribers: [UUID: AsyncStream<[BrowserMediaSessionSnapshot]>.Continuation] = [:]
    /// Sessions the reader has hidden. The session itself keeps running and keeps
    /// reporting; only its card is withheld until the tab plays again.
    @ObservationIgnored private var dismissedIDs: Set<BrowserMediaSessionID> = []
    @ObservationIgnored private var publishedInstances: [BrowserSidebarWidgetInstance] = []
    @ObservationIgnored private var tabStatusSlots: [BrowserTabRuntimeAssignment: TabStatusSlot] = [:]
    @ObservationIgnored private var lastArbitration:
        (keys: [ArbitrationKey], orderedIDs: [BrowserMediaSessionID], nowPlayingID: BrowserMediaSessionID?)?
    #if DEBUG
        @ObservationIgnored private(set) var reportCoreCallCountForTesting = 0
        @ObservationIgnored private(set) var arbitrationCoreCallCountForTesting = 0
    #endif

    /// Applies one page report. Which reports count, what they do to the
    /// session, the ordinal it is shown by, the remembered-identity window and
    /// when a hidden card returns are the core's `media.session_event` rule;
    /// the store keeps endpoints, owners, metadata and artwork. A report the
    /// core does not accept, or cannot answer for, changes nothing.
    func receive(
        _ event: BrowserMediaSessionPageEvent,
        owner: BrowserTabRuntimeAssignment,
        fallbackTitle: String?,
        endpoint: any BrowserMediaSessionCommandEndpoint
    ) {
        let id = BrowserMediaSessionID(
            tabID: owner.tabID,
            documentIdentifier: event.documentIdentifier
        )
        if isMateriallyUnchanged(event, id: id, owner: owner, fallbackTitle: fallbackTitle) {
            lastSequenceByID[id] = event.sequence
            endpointsByID[id] = WeakEndpoint(endpoint)
            return
        }
        guard let decision = decision(for: event, id: id) else { return }
        recordSequence(event.sequence, for: id, evictingOldest: decision.evictOldest)
        endpointsByID[id] = WeakEndpoint(endpoint)
        ownersByID[id] = owner
        decision.disposition.settle(
            BrowserMediaSessionReport(
                id: id, event: event, owner: owner, fallbackTitle: fallbackTitle, decision: decision),
            on: self
        )
    }

    private func isMateriallyUnchanged(
        _ event: BrowserMediaSessionPageEvent,
        id: BrowserMediaSessionID,
        owner: BrowserTabRuntimeAssignment,
        fallbackTitle: String?
    ) -> Bool {
        guard !retiredIDs.contains(id),
            let lastSequence = lastSequenceByID[id],
            event.sequence > lastSequence,
            !event.isInvalidated,
            event.hasActiveSession,
            ownersByID[id] == owner,
            let existing = snapshotsByID[id]
        else { return false }
        return existing.ownerTitle == Self.boundedFallbackTitle(fallbackTitle)
            && existing.title == event.title
            && existing.artist == event.artist
            && existing.album == event.album
            && (event.artworkUnchanged || existing.artworkData == event.artworkData)
            && existing.playbackState == event.playbackState
            && existing.isAudible == event.isAudible
            && existing.isMuted == event.isMuted
            && existing.availableActions == event.availableActions
            && existing.location == event.location
            && existing.isVideo == event.isVideo
            && existing.isEngaged == event.isEngaged
            && Self.positionsAreEquivalent(existing.position, event.position)
    }

    private static func positionsAreEquivalent(
        _ lhs: BrowserMediaSessionPosition?,
        _ rhs: BrowserMediaSessionPosition?
    ) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil):
            return true
        case (let lhs?, let rhs?):
            guard lhs.duration == rhs.duration, lhs.rate == rhs.rate else { return false }
            if lhs.rate == 0 {
                return abs(lhs.elapsed - rhs.elapsed) < 0.05
            }
            return abs(rhs.elapsed - lhs.elapsed(at: rhs.reportedAt)) < 0.5
        default:
            return false
        }
    }

    /// The core's decision for one report against what the store remembers
    /// of its session. Nil when the report is stale, from a retired document,
    /// or the core cannot answer; the store then keeps its state exactly as it
    /// is. Only ordering, lifecycle and control facts cross.
    private func decision(
        for event: BrowserMediaSessionPageEvent, id: BrowserMediaSessionID
    ) -> MediaSessionEventDecision? {
        #if DEBUG
            reportCoreCallCountForTesting += 1
        #endif
        let question = MediaSessionReport(
            event: MediaSessionEvent(
                sequence: event.sequence, isInvalidated: event.isInvalidated, hasActiveSession: event.hasActiveSession,
                playback: event.playbackState.core, isMuted: event.isMuted,
                actions: Array(event.availableActions)),
            identity: MediaSessionIdentity(
                isRetired: retiredIDs.contains(id), lastSequence: lastSequenceByID[id], ordinal: ordinalByID[id],
                isDismissed: dismissedIDs.contains(id), previousPlayback: snapshotsByID[id]?.playbackState.core),
            retainedIdentities: lastSequenceByID.count, nextOrdinal: nextOrdinal)
        guard let decision = try? OdeCore.answer(question), decision.accepted, decision.evictOldest >= 0 else {
            return nil
        }
        return decision
    }

    func invalidate(
        owner: BrowserTabRuntimeAssignment,
        endpoint: any BrowserMediaSessionCommandEndpoint
    ) {
        let endpointID = ObjectIdentifier(endpoint)
        let matching = ownersByID.keys.filter { id in
            guard ownersByID[id] == owner,
                let existing = endpointsByID[id]?.value
            else { return false }
            return ObjectIdentifier(existing) == endpointID
        }
        guard !matching.isEmpty else { return }
        for id in matching { retire(id) }
        publishIfChanged()
    }

    func invalidate(endpoint: any BrowserMediaSessionCommandEndpoint) {
        let endpointID = ObjectIdentifier(endpoint)
        let matching: [BrowserMediaSessionID] = endpointsByID.compactMap {
            id,
            weakEndpoint -> BrowserMediaSessionID? in
            guard let existing = weakEndpoint.value,
                ObjectIdentifier(existing) == endpointID
            else { return nil }
            return id
        }
        guard !matching.isEmpty else { return }
        for id in matching { retire(id) }
        publishIfChanged()
    }

    func events() -> AsyncStream<[BrowserSidebarWidgetInstance]> {
        let subscriberID = UUID()
        let (stream, continuation) = AsyncStream<[BrowserSidebarWidgetInstance]>.makeStream(
            bufferingPolicy: .bufferingNewest(1))
        subscribers[subscriberID] = continuation
        continuation.onTermination = { @Sendable [weak self] _ in
            Task { @MainActor [weak self] in
                self?.subscribers.removeValue(forKey: subscriberID)
            }
        }
        continuation.yield(widgetInstances)
        return stream
    }

    /// The authoritative page-session stream. Platform adapters consume this
    /// rather than observing widget visibility, because hiding a card must not
    /// erase the page's actual media session.
    func sessionEvents() -> AsyncStream<[BrowserMediaSessionSnapshot]> {
        let subscriberID = UUID()
        let (stream, continuation) = AsyncStream<[BrowserMediaSessionSnapshot]>.makeStream(
            bufferingPolicy: .bufferingNewest(1)
        )
        sessionSubscribers[subscriberID] = continuation
        continuation.onTermination = { @Sendable [weak self] _ in
            Task { @MainActor [weak self] in
                self?.sessionSubscribers.removeValue(forKey: subscriberID)
            }
        }
        continuation.yield(sessions)
        return stream
    }

    func perform(
        _ action: BrowserSidebarWidgetAction,
        on instanceID: BrowserSidebarWidgetID
    ) {
        guard instanceID.kindID == kindID,
            let snapshot = snapshotsByID.values.first(where: {
                $0.id.id == instanceID.instanceID
            })
        else { return }
        action.perform(on: self, session: snapshot)
    }

    /// The session the tab's page publishes, or nil while it publishes none.
    /// The core keeps one session per tab, and hiding its card does not hide
    /// it. Reading it observes only that tab's audio status slot.
    func session(of owner: BrowserTabRuntimeAssignment) -> BrowserMediaSessionSnapshot? {
        let slot = tabStatusSlot(for: owner)
        _ = slot.status
        return slot.snapshot
    }

    func cachedNowPlayingSession(in candidateSessions: [BrowserMediaSessionSnapshot]) -> (
        matched: Bool, session: BrowserMediaSessionSnapshot?
    ) {
        guard let lastArbitration else { return (false, nil) }
        guard Self.arbitrationKeys(for: candidateSessions) == lastArbitration.keys else {
            return (false, nil)
        }
        let owner = lastArbitration.nowPlayingID.flatMap { id in
            candidateSessions.first { $0.id == id }
        }
        return (true, owner)
    }

    /// Mutes or unmutes the tab's session, where Ode has observed its
    /// playback.
    func setMuted(_ muted: Bool, of owner: BrowserTabRuntimeAssignment) {
        guard let session = session(of: owner) else { return }
        setMuted(muted, session)
    }

    /// Asks the page to mute or unmute the session, where Ode has observed
    /// its playback.
    private func setMuted(_ muted: Bool, _ snapshot: BrowserMediaSessionSnapshot) {
        guard Self.exposesMuteControl(snapshot),
            let endpoint = endpointsByID[snapshot.id]?.value
        else { return }
        endpoint.setMediaSessionMuted(muted, documentIdentifier: snapshot.id.documentIdentifier)
    }

    /// Muting addresses page media elements directly, so the control belongs to
    /// any session whose playback Ode has actually observed — not to the set of
    /// Media Session action handlers the page happens to register.
    private static func exposesMuteControl(
        _ snapshot: BrowserMediaSessionSnapshot
    ) -> Bool {
        snapshot.playbackState != .none
    }

    /// What the sidebar deck currently shows: every observed session except the
    /// ones the reader has hidden.
    var widgetInstances: [BrowserSidebarWidgetInstance] {
        sessions.compactMap { snapshot in
            guard !dismissedIDs.contains(snapshot.id) else { return nil }
            var actions: Set<BrowserSidebarWidgetAction> = [
                .activateOwner,
                .dismissMediaSession,
            ]
            if Self.exposesMuteControl(snapshot) {
                actions.insert(.toggleMute)
            }
            actions.formUnion(snapshot.availableActions.map(BrowserSidebarWidgetAction.mediaSession))
            return BrowserSidebarWidgetInstance(
                id: BrowserSidebarWidgetID(
                    kindID: kindID,
                    instanceID: snapshot.id.id
                ),
                scope: .profile(snapshot.owner.profileID),
                orderingOrdinal: snapshot.orderingOrdinal,
                presentation: .nowPlaying(snapshot),
                availableActions: actions
            )
        }
    }

    private func retire(_ id: BrowserMediaSessionID) {
        snapshotsByID[id] = nil
        cachedArtworkByID[id] = nil
        endpointsByID[id] = nil
        ownersByID[id] = nil
        ordinalByID[id] = nil
        dismissedIDs.remove(id)
        retiredIDs.insert(id)
    }

    private func recordSequence(
        _ sequence: UInt64,
        for id: BrowserMediaSessionID,
        evictingOldest requested: Int
    ) {
        if lastSequenceByID[id] == nil { sequenceOrder.append(id) }
        lastSequenceByID[id] = sequence
        let overflow = min(requested, max(sequenceOrder.count - 1, 0))
        guard overflow > 0 else { return }
        for expiredID in sequenceOrder.prefix(overflow) {
            lastSequenceByID[expiredID] = nil
            retiredIDs.remove(expiredID)
            if snapshotsByID[expiredID] == nil {
                cachedArtworkByID[expiredID] = nil
                endpointsByID[expiredID] = nil
                ownersByID[expiredID] = nil
                ordinalByID[expiredID] = nil
                dismissedIDs.remove(expiredID)
            }
        }
        sequenceOrder.removeFirst(overflow)
    }

    private func tabStatusSlot(for owner: BrowserTabRuntimeAssignment) -> TabStatusSlot {
        if let existing = tabStatusSlots[owner] {
            return existing
        }
        let created = TabStatusSlot()
        tabStatusSlots[owner] = created
        return created
    }

    private func syncTabStatusSlots() {
        var snapshotByOwner: [BrowserTabRuntimeAssignment: BrowserMediaSessionSnapshot] = [:]
        for session in sessions where snapshotByOwner[session.owner] == nil {
            snapshotByOwner[session.owner] = session
        }
        for owner in snapshotByOwner.keys {
            _ = tabStatusSlot(for: owner)
        }
        for (owner, slot) in tabStatusSlots {
            let snapshot = snapshotByOwner[owner]
            slot.snapshot = snapshot
            let nextStatus = snapshot.map {
                TabAudioStatus(
                    playbackState: $0.playbackState,
                    isAudible: $0.isAudible,
                    isMuted: $0.isMuted
                )
            }
            if slot.status != nextStatus {
                slot.status = nextStatus
            }
        }
    }

    private static func arbitrationKeys(for sessions: [BrowserMediaSessionSnapshot]) -> [ArbitrationKey] {
        sessions.map {
            ArbitrationKey(
                id: $0.id,
                ordinal: $0.orderingOrdinal,
                playbackState: $0.playbackState,
                isAudible: $0.isAudible
            )
        }.sorted { ($0.ordinal, $0.id.id) < ($1.ordinal, $1.id.id) }
    }

    /// `sessions` stays the truth of what Ode observes; the widget stream is
    /// what a dismissal withholds. They are therefore published against separate
    /// guards, so hiding a card still reaches subscribers.
    ///
    /// The order is the core's `media.arbitrate` rule. Without an answer the
    /// published order stands: surviving sessions keep their places and new
    /// ones follow in the order they arrived.
    private func publishIfChanged() {
        let current = Array(snapshotsByID.values)
        let keys = Self.arbitrationKeys(for: current)
        let next: [BrowserMediaSessionSnapshot]
        if current.isEmpty {
            next = []
            lastArbitration = (keys: [], orderedIDs: [], nowPlayingID: nil)
        } else if let lastArbitration, lastArbitration.keys == keys {
            next = lastArbitration.orderedIDs.compactMap { snapshotsByID[$0] }
        } else {
            #if DEBUG
                arbitrationCoreCallCountForTesting += 1
            #endif
            if let arbitration = MediaSessionOrder.arbitration(of: current) {
                next = arbitration.order
                lastArbitration = (
                    keys: keys,
                    orderedIDs: arbitration.order.map(\.id),
                    nowPlayingID: arbitration.nowPlaying?.id
                )
            } else {
                lastArbitration = nil
                let placed = sessions.compactMap { snapshotsByID[$0.id] }
                let placedIDs = Set(placed.map(\.id))
                let arrivals = current.filter { !placedIDs.contains($0.id) }
                    .sorted { $0.orderingOrdinal < $1.orderingOrdinal }
                next = placed + arrivals
            }
        }
        if next != sessions {
            sessions = next
            syncTabStatusSlots()
            for continuation in sessionSubscribers.values {
                continuation.yield(next)
            }
        } else {
            syncTabStatusSlots()
        }
        let instances = widgetInstances
        guard instances != publishedInstances else { return }
        publishedInstances = instances
        for continuation in subscribers.values {
            continuation.yield(instances)
        }
    }

    private static func boundedFallbackTitle(_ title: String?) -> String? {
        guard let title else { return nil }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
            trimmed.count <= BrowserMediaSessionPageEventDecoder.maximumTextLength
        else { return nil }
        return trimmed
    }
}

extension BrowserMediaSessionStore: BrowserNowPlayingActionPerformer {
    func dismissCard(of session: BrowserMediaSessionSnapshot) {
        // Hiding a card is Ode's own state, so it does not need the page to
        // still be reachable.
        guard dismissedIDs.insert(session.id).inserted else { return }
        publishIfChanged()
    }

    func toggleMute(of session: BrowserMediaSessionSnapshot) {
        setMuted(!session.isMuted, session)
    }

    func perform(_ action: MediaSessionAction, on session: BrowserMediaSessionSnapshot) {
        guard let endpoint = endpointsByID[session.id]?.value,
            session.availableActions.contains(action)
        else { return }
        endpoint.performMediaSessionAction(
            action,
            documentIdentifier: session.id.documentIdentifier
        )
    }
}

extension BrowserMediaSessionStore: BrowserMediaSessionDispositionPerformer {
    func retireSession(_ report: BrowserMediaSessionReport) {
        retire(report.id)
        publishIfChanged()
    }

    func clearSession(_ report: BrowserMediaSessionReport) {
        snapshotsByID[report.id] = nil
        publishIfChanged()
    }

    func publishSession(_ report: BrowserMediaSessionReport) {
        let id = report.id
        let event = report.event
        let decision = report.decision
        if decision.supersedesTabSiblings {
            let superseded = ownersByID.keys.filter {
                $0.tabID == report.owner.tabID && $0 != id
            }
            for supersededID in superseded { retire(supersededID) }
        }

        guard let ordinal = decision.ordinal else { return }
        ordinalByID[id] = ordinal
        nextOrdinal = decision.nextOrdinal
        if decision.clearsDismissal {
            dismissedIDs.remove(id)
        }
        let resolvedArtworkData: Data?
        if event.artworkUnchanged {
            resolvedArtworkData = snapshotsByID[id]?.artworkData ?? cachedArtworkByID[id]
        } else {
            resolvedArtworkData = event.artworkData
            cachedArtworkByID[id] = event.artworkData
        }
        snapshotsByID[id] = BrowserMediaSessionSnapshot(
            id: id,
            owner: report.owner,
            ownerTitle: Self.boundedFallbackTitle(report.fallbackTitle),
            title: event.title,
            artist: event.artist,
            album: event.album,
            artworkData: resolvedArtworkData,
            playbackState: event.playbackState,
            isAudible: event.isAudible,
            isMuted: event.isMuted,
            availableActions: event.availableActions,
            orderingOrdinal: ordinal,
            position: event.position,
            location: event.location,
            isVideo: event.isVideo,
            isEngaged: event.isEngaged
        )
        publishIfChanged()
    }
}
