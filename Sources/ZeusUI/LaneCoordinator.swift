import ZeusCore

/// Pause and takeover-grace bookkeeping for concurrent lanes, free of UI and I/O so the
/// safety invariants can be tested directly.
struct LanePromptPolicy: Sendable {
    /// Who answered the last prompt, and therefore stays exempt during the grace window.
    struct GraceOwner: Sendable, Equatable {
        let sessionID: ObjectIdentifier?
        let live: Bool
    }

    struct Lane: Sendable, Equatable {
        let id: String
        let sessionID: ObjectIdentifier
    }

    /// Synthetic input from the approved action must not read as a human takeover.
    static let takeoverGraceDuration: Duration = .milliseconds(350)

    var pausedLaneIDs: Set<String> = []
    private(set) var takeoverGraceDeadline: ContinuousClock.Instant?
    private(set) var takeoverGraceOwner: GraceOwner?

    mutating func grantTakeoverGrace(ownerSessionID: ObjectIdentifier?, live: Bool, now: ContinuousClock.Instant) {
        takeoverGraceOwner = GraceOwner(sessionID: ownerSessionID, live: live)
        takeoverGraceDeadline = now + Self.takeoverGraceDuration
    }

    mutating func clearTakeoverGrace() {
        takeoverGraceDeadline = nil
        takeoverGraceOwner = nil
    }

    /// The exempt owner while the grace window is open, `nil` once it has passed.
    func activeGraceOwner(now: ContinuousClock.Instant) -> GraceOwner? {
        guard let deadline = takeoverGraceDeadline, now < deadline else { return nil }
        return takeoverGraceOwner
    }

    /// The app is paused only when there are lanes and every one of them is paused.
    static func aggregateIsPaused(activeLaneIDs: some Collection<String>, pausedLaneIDs: Set<String>) -> Bool {
        !activeLaneIDs.isEmpty && activeLaneIDs.allSatisfy { pausedLaneIDs.contains($0) }
    }

    /// Lanes a takeover must still pause: running lanes that do not own the prompt.
    /// With no session owner and a single lane, that lane is assumed to be the asker.
    static func unrelatedActiveLaneIDs(
        lanes: [Lane],
        pausedLaneIDs: Set<String>,
        exemptSessionID: ObjectIdentifier?,
        exemptAllIfNoOwnerAndSingleLane: Bool,
        hasLiveConfirmation: Bool
    ) -> [String] {
        if exemptSessionID == nil && exemptAllIfNoOwnerAndSingleLane && !hasLiveConfirmation && lanes.count <= 1 {
            return []
        }
        return lanes
            .filter { !pausedLaneIDs.contains($0.id) && $0.sessionID != exemptSessionID }
            .map(\.id)
    }

    static func shouldActivateTakeoverGuard(
        isRunning: Bool,
        isPaused: Bool,
        isLiveVoiceMode: Bool,
        hasLiveCoordinator: Bool,
        isLiveCoordinatorActing: Bool = false,
        isGlideScrolling: Bool = false,
        interactionMode: InteractionMode,
        reviewMode: ReviewMode,
        hasPendingPrompt: Bool = false,
        hasUnrelatedActiveProducers: Bool = false
    ) -> Bool {
        if hasPendingPrompt { return hasUnrelatedActiveProducers }
        return (isRunning && !isPaused)
            || isGlideScrolling
            || (isLiveVoiceMode && hasLiveCoordinator && isLiveCoordinatorActing
                && interactionMode == .act && reviewMode != .dryRun)
    }
}
