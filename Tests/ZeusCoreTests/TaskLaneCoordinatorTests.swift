import Foundation
import Testing
@testable import ZeusBrain
@testable import ZeusCore
@testable import ZeusDesktop
@testable import ZeusUI

@Suite("Task lane coordinator")
@MainActor
struct TaskLaneCoordinatorTests {
    /// Stands in for the screen: the two prompt slots the coordinator queries and clears.
    @MainActor
    private final class Screen {
        let coordinator = TaskLaneCoordinator()
        var confirmationVisible = false
        var reviewVisible = false
        var liveConfirmation = false
        var laneCounts: [Int] = []
        var stateChanges = 0
        var replayed: [(session: AgentSession, step: Int)] = []

        init() {
            coordinator.hooks = TaskLaneCoordinator.Hooks(
                stateDidChange: { [weak self] in self?.stateChanges += 1 },
                laneCountDidChange: { [weak self] in self?.laneCounts.append($0) },
                hasPendingPrompt: { [weak self] in
                    self?.confirmationVisible == true || self?.reviewVisible == true
                },
                hasLiveConfirmation: { [weak self] in self?.liveConfirmation == true },
                dismissConfirmation: { [weak self] in
                    self?.coordinator.takeConfirmationOwner()
                    self?.confirmationVisible = false
                },
                dismissReview: { [weak self] in self?.reviewVisible = false },
                replayConfirmation: { [weak self] event, session in
                    guard let self, case let .awaitingConfirmation(step, _, _, _, _) = event else { return }
                    self.replayed.append((session, step))
                    self.ask(step: step, from: session)
                }
            )
        }

        func ask(step: Int, from session: AgentSession) {
            let event = SessionEvent.awaitingConfirmation(
                step: step,
                action: .click(target: .elementID(1), button: .left, clicks: 1),
                reason: "step \(step)",
                logicalX: nil,
                logicalY: nil
            )
            if coordinator.admitConfirmation(event, from: session) { confirmationVisible = true }
        }

        func answer() {
            coordinator.takeConfirmationOwner()
            confirmationVisible = false
            coordinator.presentNextConfirmation()
        }

        @discardableResult
        func addLane(_ id: String, stream: Bool = false) -> AgentSession {
            let session = AgentSession(
                goal: id,
                config: ZeusConfig(),
                planner: DemoScriptedClient(),
                capturer: SyntheticScreenCapture(),
                inputDriver: DryRunInputDriver()
            )
            coordinator.addLane(id: id, lane: .init(session: session, task: Task {}, useLiveStream: stream))
            return session
        }
    }

    private func pausedByTakeover(_ screen: Screen, now: ContinuousClock.Instant) -> [String] {
        guard let exemption = screen.coordinator.takeoverExemption(now: now) else { return [] }
        _ = screen.coordinator.pauseUnrelatedLanes(exemption)
        return screen.coordinator.lanes.keys.filter { screen.coordinator.isLanePaused(id: $0) }.sorted()
    }

    @Test("adding and removing lanes reports the count and state changes")
    func addRemove() {
        let screen = Screen()
        screen.addLane("a")
        screen.addLane("b")
        let changes = screen.stateChanges

        #expect(screen.coordinator.removeLane(id: "a") != nil)
        #expect(screen.coordinator.removeLane(id: "a") == nil)
        #expect(screen.coordinator.lanes.keys.sorted() == ["b"])
        #expect(screen.stateChanges > changes)
        #expect(screen.coordinator.removeAllLanes().count == 1)
        #expect(screen.coordinator.lanes.isEmpty)
        #expect(screen.laneCounts.prefix(3) == [1, 2, 1])
        #expect(screen.laneCounts.last == 0)
    }

    @Test("aggregate pause is recomputed as lanes pause, resume, and leave")
    func aggregatePause() {
        let screen = Screen()
        #expect(screen.coordinator.setAllLanesPaused(true).isEmpty)
        #expect(!screen.coordinator.aggregateIsPaused)
        let a = screen.addLane("a")
        let b = screen.addLane("b")

        screen.coordinator.markPaused(session: b)
        #expect(!screen.coordinator.aggregateIsPaused)
        #expect(screen.coordinator.hasUnpausedLane)

        screen.coordinator.markPaused(session: a)
        #expect(screen.coordinator.aggregateIsPaused)
        screen.coordinator.markResumed(session: a)
        #expect(!screen.coordinator.aggregateIsPaused)

        screen.coordinator.removeLane(id: "a")
        #expect(screen.coordinator.aggregateIsPaused)

        #expect(screen.coordinator.setAllLanesPaused(false).count == 1)
        #expect(!screen.coordinator.aggregateIsPaused)
    }

    @Test("the prompt owner stays running while a concurrent lane pauses")
    func promptOwnerExempt() {
        let screen = Screen()
        let a = screen.addLane("a")
        screen.addLane("b")
        screen.ask(step: 1, from: a)

        #expect(screen.coordinator.hasUnrelatedActiveLanes(screen.coordinator.promptExemption))
        #expect(pausedByTakeover(screen, now: .now) == ["b"])
        #expect(!screen.coordinator.hasUnrelatedActiveLanes(screen.coordinator.promptExemption))
    }

    @Test("a lone lane survives an ownerless prompt unless Live Voice is asking")
    func ownerlessPrompt() {
        let screen = Screen()
        screen.addLane("a")
        screen.confirmationVisible = true
        #expect(pausedByTakeover(screen, now: .now).isEmpty)

        screen.liveConfirmation = true
        #expect(pausedByTakeover(screen, now: .now) == ["a"])
    }

    @Test("takeover grace exempts the approved lane for 350 ms only")
    func graceExpiry() {
        let screen = Screen()
        let a = screen.addLane("a")
        screen.addLane("b")
        screen.ask(step: 1, from: a)
        let now = ContinuousClock.now
        screen.coordinator.grantConfirmationGrace(now: now)
        screen.answer()

        let inside = screen.coordinator.takeoverExemption(now: now.advanced(by: .milliseconds(349)))
        #expect(inside == .init(sessionID: ObjectIdentifier(a), live: false, exemptAllIfNoOwnerAndSingleLane: false))
        #expect(screen.coordinator.takeoverExemption(now: now.advanced(by: .milliseconds(350))) == nil)
        #expect(pausedByTakeover(screen, now: now.advanced(by: .milliseconds(100))) == ["b"])
    }

    @Test("emergency stop clears grace, prompts, queue, and lanes")
    func emergencyStopClears() {
        let screen = Screen()
        let a = screen.addLane("a")
        let b = screen.addLane("b")
        screen.ask(step: 1, from: a)
        screen.ask(step: 2, from: b)
        let now = ContinuousClock.now
        screen.coordinator.grantConfirmationGrace(now: now)
        _ = screen.coordinator.setAllLanesPaused(true)

        let stopped = screen.coordinator.clearForEmergencyStop()

        #expect(stopped.keys.sorted() == ["a", "b"])
        #expect(screen.coordinator.lanes.isEmpty)
        #expect(!screen.coordinator.isLanePaused(id: "a"))
        #expect(screen.coordinator.queuedConfirmations.isEmpty)
        #expect(screen.coordinator.confirmationOwner == nil)
        #expect(!screen.confirmationVisible)
        #expect(screen.replayed.isEmpty)
        #expect(screen.coordinator.takeoverExemption(now: now) == nil)
    }

    @Test("queued confirmations are presented first in, first out")
    func queueOrdering() {
        let screen = Screen()
        let a = screen.addLane("a")
        let b = screen.addLane("b")
        let c = screen.addLane("c")
        screen.ask(step: 1, from: a)
        screen.ask(step: 2, from: b)
        screen.ask(step: 3, from: c)
        #expect(screen.coordinator.confirmationOwner === a)
        #expect(screen.coordinator.queuedConfirmations.count == 2)

        screen.answer()
        #expect(screen.coordinator.confirmationOwner === b)
        screen.answer()
        #expect(screen.coordinator.confirmationOwner === c)
        #expect(screen.replayed.map(\.step) == [2, 3])
    }

    @Test("discarding a lane's prompts drops its queue entries and promotes the next")
    func discardPrompts() {
        let screen = Screen()
        let a = screen.addLane("a")
        let b = screen.addLane("b")
        let c = screen.addLane("c")
        screen.ask(step: 1, from: a)
        screen.ask(step: 2, from: b)
        screen.ask(step: 3, from: c)

        screen.coordinator.discardPrompts(for: b)
        #expect(screen.coordinator.confirmationOwner === a)
        screen.coordinator.discardPrompts(for: a)
        #expect(screen.coordinator.confirmationOwner === c)
        #expect(screen.replayed.map(\.step) == [3])
    }

    @Test("a timed review is owned when the slot is free and never queued")
    func reviewAdmission() {
        let screen = Screen()
        let a = screen.addLane("a")
        let b = screen.addLane("b")

        #expect(screen.coordinator.admitReview(from: a))
        screen.reviewVisible = true
        #expect(screen.coordinator.reviewOwner === a)
        #expect(!screen.coordinator.admitReview(from: b))
        #expect(screen.coordinator.queuedConfirmations.isEmpty)

        screen.coordinator.discardPrompts(for: a)
        #expect(screen.coordinator.reviewOwner == nil)
        #expect(!screen.reviewVisible)
    }
}
