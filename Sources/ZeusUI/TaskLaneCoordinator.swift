import ZeusBrain

/// Bookkeeping for concurrent task lanes: which lanes run, which are paused, who owns the
/// visible prompt, which confirmations wait behind it, and who a human takeover must pause.
///
/// Holds no UI, voice, or timer state. The owner supplies what is on screen through `Hooks`
/// and performs every side effect (pausing sessions, resolving confirmations) itself.
@MainActor
final class TaskLaneCoordinator {
    struct Lane {
        let session: AgentSession
        let task: Task<Void, Never>
        let useLiveStream: Bool
    }

    struct Hooks {
        /// Lanes, pause state, or prompt ownership changed.
        var stateDidChange: @MainActor () -> Void = {}
        var laneCountDidChange: @MainActor (Int) -> Void = { _ in }
        var hasPendingPrompt: @MainActor () -> Bool = { false }
        var hasLiveConfirmation: @MainActor () -> Bool = { false }
        /// Take the visible confirmation card down.
        var dismissConfirmation: @MainActor () -> Void = {}
        /// Cancel the review countdown and take the review card down.
        var dismissReview: @MainActor () -> Void = {}
        /// Deliver a queued confirmation now that the prompt slot is free.
        var replayConfirmation: @MainActor (SessionEvent, AgentSession) -> Void = { _, _ in }
    }

    /// Lanes a human takeover must leave alone.
    struct TakeoverExemption: Equatable {
        let sessionID: ObjectIdentifier?
        /// The exempt prompt belongs to Live Voice rather than a task lane.
        let live: Bool
        let exemptAllIfNoOwnerAndSingleLane: Bool
    }

    static let maxConcurrentLanes = 3

    var hooks = Hooks()

    private(set) var lanes: [String: Lane] = [:] {
        didSet {
            hooks.laneCountDidChange(lanes.count)
            hooks.stateDidChange()
        }
    }
    private var policy = LanePromptPolicy()
    private var pausedLaneIDs: Set<String> {
        get { policy.pausedLaneIDs }
        set {
            policy.pausedLaneIDs = newValue
            hooks.stateDidChange()
        }
    }
    private(set) var confirmationOwner: AgentSession? {
        didSet { hooks.stateDidChange() }
    }
    private(set) var reviewOwner: AgentSession? {
        didSet { hooks.stateDidChange() }
    }
    private(set) var queuedConfirmations: [(session: AgentSession, event: SessionEvent)] = []

    // MARK: Lanes

    /// A newly added lane always starts unpaused.
    func addLane(id: String, lane: Lane) {
        lanes[id] = lane
        pausedLaneIDs.remove(id)
    }

    @discardableResult
    func removeLane(id: String) -> Lane? {
        let removed = lanes.removeValue(forKey: id)
        pausedLaneIDs.remove(id)
        return removed
    }

    /// Returns the removed lanes so the caller can stop them.
    @discardableResult
    func removeAllLanes() -> [String: Lane] {
        let removed = lanes
        lanes.removeAll()
        pausedLaneIDs.removeAll()
        return removed
    }

    private func laneID(for session: AgentSession) -> String? {
        lanes.first { $0.value.session === session }?.key
    }

    // MARK: Pause tracking

    var aggregateIsPaused: Bool {
        LanePromptPolicy.aggregateIsPaused(activeLaneIDs: lanes.keys, pausedLaneIDs: pausedLaneIDs)
    }

    var hasUnpausedLane: Bool {
        lanes.keys.contains { !pausedLaneIDs.contains($0) }
    }

    func isLanePaused(id: String) -> Bool {
        pausedLaneIDs.contains(id)
    }

    /// Marks the given sessions running again, leaving out any that ended or were already resumed.
    func resumePausedLanes(of sessions: [AgentSession]) -> [AgentSession] {
        let ids = pausedLaneIDs.filter { id in sessions.contains { $0 === lanes[id]?.session } }
        pausedLaneIDs.subtract(ids)
        return ids.compactMap { lanes[$0]?.session }
    }

    /// Returns the sessions to pause or resume; empty when there are no lanes.
    func setAllLanesPaused(_ paused: Bool) -> [AgentSession] {
        let sessions = lanes.values.map(\.session)
        guard !sessions.isEmpty else { return [] }
        if paused {
            pausedLaneIDs.formUnion(lanes.keys)
        } else {
            pausedLaneIDs.removeAll()
        }
        return sessions
    }

    func markPaused(session: AgentSession) {
        guard let id = laneID(for: session) else { return }
        pausedLaneIDs.insert(id)
    }

    func markResumed(session: AgentSession) {
        guard let id = laneID(for: session) else { return }
        pausedLaneIDs.remove(id)
    }

    // MARK: Human takeover

    var promptOwner: AgentSession? {
        confirmationOwner ?? reviewOwner
    }

    /// The exemption for the visible prompt, ignoring any grace window.
    var promptExemption: TakeoverExemption {
        TakeoverExemption(
            sessionID: promptOwner.map(ObjectIdentifier.init),
            live: hooks.hasLiveConfirmation() || promptOwner == nil,
            exemptAllIfNoOwnerAndSingleLane: true
        )
    }

    /// A visible prompt takes precedence over the post-approval grace window.
    /// `nil` means nobody is exempt.
    func takeoverExemption(now: ContinuousClock.Instant) -> TakeoverExemption? {
        if hooks.hasPendingPrompt() { return promptExemption }
        return policy.activeGraceOwner(now: now).map {
            TakeoverExemption(sessionID: $0.sessionID, live: $0.live, exemptAllIfNoOwnerAndSingleLane: false)
        }
    }

    func hasUnrelatedActiveLanes(_ exemption: TakeoverExemption) -> Bool {
        !unrelatedLaneIDs(exemption).isEmpty
    }

    /// Marks every unrelated running lane paused and returns their sessions.
    func pauseUnrelatedLanes(_ exemption: TakeoverExemption) -> [AgentSession] {
        let ids = unrelatedLaneIDs(exemption)
        guard !ids.isEmpty else { return [] }
        let sessions = ids.compactMap { lanes[$0]?.session }
        pausedLaneIDs.formUnion(ids)
        return sessions
    }

    private func unrelatedLaneIDs(_ exemption: TakeoverExemption) -> [String] {
        LanePromptPolicy.unrelatedActiveLaneIDs(
            lanes: lanes.map { .init(id: $0.key, sessionID: ObjectIdentifier($0.value.session)) },
            pausedLaneIDs: pausedLaneIDs,
            exemptSessionID: exemption.sessionID,
            exemptAllIfNoOwnerAndSingleLane: exemption.exemptAllIfNoOwnerAndSingleLane,
            hasLiveConfirmation: hooks.hasLiveConfirmation()
        )
    }

    /// Call before the confirmation owner is cleared by the approval.
    func grantConfirmationGrace(now: ContinuousClock.Instant = .now) {
        policy.grantTakeoverGrace(
            ownerSessionID: confirmationOwner.map(ObjectIdentifier.init),
            live: hooks.hasLiveConfirmation() || promptOwner == nil,
            now: now
        )
    }

    /// Call before the review owner is taken by the approval.
    func grantReviewGrace(now: ContinuousClock.Instant = .now) {
        policy.grantTakeoverGrace(
            ownerSessionID: reviewOwner.map(ObjectIdentifier.init), live: false, now: now
        )
    }

    func clearTakeoverGrace() {
        policy.clearTakeoverGrace()
    }

    // MARK: Prompt ownership and queue

    /// Claims the prompt slot for `session`, or queues the confirmation behind the visible
    /// prompt. Returns `true` when the caller should present it now.
    func admitConfirmation(_ event: SessionEvent, from session: AgentSession) -> Bool {
        guard !hooks.hasPendingPrompt() else {
            queuedConfirmations.append((session, event))
            return false
        }
        confirmationOwner = session
        return true
    }

    /// A timed review is never queued. Returns `false` when the caller must deny it.
    func admitReview(from session: AgentSession) -> Bool {
        guard !hooks.hasPendingPrompt() else { return false }
        reviewOwner = session
        return true
    }

    func setConfirmationOwner(_ session: AgentSession?) {
        confirmationOwner = session
    }

    /// Releases the confirmation owner and returns who it was.
    @discardableResult
    func takeConfirmationOwner() -> AgentSession? {
        let owner = confirmationOwner
        confirmationOwner = nil
        return owner
    }

    /// Releases the review owner and returns who it was.
    @discardableResult
    func takeReviewOwner() -> AgentSession? {
        let owner = reviewOwner
        reviewOwner = nil
        return owner
    }

    func presentNextConfirmation() {
        guard !hooks.hasPendingPrompt(), !queuedConfirmations.isEmpty else { return }
        let next = queuedConfirmations.removeFirst()
        hooks.replayConfirmation(next.event, next.session)
    }

    /// Drops everything `session` has on screen or queued, then promotes the next prompt.
    func discardPrompts(for session: AgentSession) {
        queuedConfirmations.removeAll { $0.session === session }
        if confirmationOwner === session { hooks.dismissConfirmation() }
        if reviewOwner === session {
            hooks.dismissReview()
            reviewOwner = nil
        }
        presentNextConfirmation()
    }

    func resetPrompts() {
        queuedConfirmations.removeAll()
        reviewOwner = nil
        hooks.dismissReview()
        hooks.dismissConfirmation()
    }

    // MARK: Emergency stop

    /// Forgets grace, prompts, and lanes. Returns the lanes the caller must stop.
    func clearForEmergencyStop() -> [String: Lane] {
        clearTakeoverGrace()
        resetPrompts()
        return removeAllLanes()
    }
}
