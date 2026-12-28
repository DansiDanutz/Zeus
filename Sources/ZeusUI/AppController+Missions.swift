import Foundation
import ZeusBrain
import ZeusCore
import ZeusDesktop

/// One session that a mission waits for.
@MainActor
public final class MissionRun {
    enum End: Sendable {
        case finished(Result<String, Error>, TaskOutcome?)
        /// Another task took its place, which says nothing about the mission.
        case replaced
    }

    let goal: String
    let mandate: MissionMandate?
    private var continuation: CheckedContinuation<End, Never>?

    init(goal: String, mandate: MissionMandate?, continuation: CheckedContinuation<End, Never>) {
        (self.goal, self.mandate, self.continuation) = (goal, mandate, continuation)
    }

    func end(_ end: End) {
        continuation?.resume(returning: end)
        continuation = nil
    }
}

/// Missions run like any other task: Zeus shows what it does, and Esc stops it.
extension AppController {
    private nonisolated static let missionLookSeconds = 60
    private nonisolated static let replacedRetrySeconds: Double = 300

    public func startMissionLoop() {
        missionLoop?.cancel()
        missionLoop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.runDueMissions()
                try? await Task.sleep(for: .seconds(Self.missionLookSeconds))
            }
        }
    }

    private var isFreeForMissions: Bool {
        !isRunning && !isPaused && !isListeningVoice && !isLiveVoiceMode && pendingQuestion == nil && config.provider != .demo && config.interactionMode == .act
    }

    func runDueMissions() async {
        guard isFreeForMissions, FileManager.default.fileExists(atPath: SQLiteMissionStore.defaultURL.path) else { return }
        do {
            let store = try SQLiteMissionStore()
            let runner = MissionRunner(store: store) { [weak self] mission, mandate, replies in
                await self?.run(mission, mandate, replies) ?? Self.notNow(mission)
            }
            for mission in store.dueMissions() where isFreeForMissions {
                guard let result = await runner.runMission(id: mission.id, onlyIfDue: true), result.ranSession else { continue }
                appendLog("Mission \"\(mission.title)\": \(result.newPhase.rawValue) — \(result.summary)")
            }
        } catch { appendLog("Missions could not be read: \(error.localizedDescription)") }
    }

    private nonisolated static func notNow(_ mission: MissionRecord) -> MissionStepOutcome {
        MissionStepOutcome(nextPhase: mission.phase, summary: "Put off: another task came first.", nextCheckAfterSeconds: replacedRetrySeconds, wasPutOff: true)
    }

    private func run(_ mission: MissionRecord, _ mandate: MissionMandate?, _ replies: [MailMessage]) async -> MissionStepOutcome {
        guard isFreeForMissions else { return Self.notNow(mission) }
        let goal = MissionRunner.buildResumptionGoal(for: mission, mandate: mandate, newMessages: replies)
        appendLog("Mission: \(mission.title)")
        let end = await withCheckedContinuation { continuation in
            startSession(goal: goal, mission: MissionRun(goal: mission.goal, mandate: mandate, continuation: continuation))
        }
        switch end {
        case .replaced: return Self.notNow(mission)
        case let .finished(result, outcome): return MissionStepOutcome(result: result, outcome: outcome, phase: mission.phase)
        }
    }

    /// "Mission: find and buy a used car" is worked on until it is done, also over days.
    func startMission(from prompt: String) -> Bool {
        guard config.provider != .demo, let goal = Self.missionGoal(in: prompt) else { return false }
        do {
            let title = String(goal.prefix(60)), mandate = config.autoMatchMandates ? MandateStore().match(goal: goal) : nil
            try SQLiteMissionStore().create(MissionRecord(
                title: title, goal: goal, mandateID: mandate?.id, history: [MissionEvent(phase: .searching, kind: "created", summary: "Mission created.")]
            ))
            appendLog("Mission created: \(title)")
            Task { await runDueMissions() }
            return true
        } catch {
            appendLog("The mission could not be saved: \(error.localizedDescription)")
            return false
        }
    }

    nonisolated static func missionGoal(in prompt: String) -> String? {
        guard let match = prompt.wholeMatch(of: /\s*(?:new |start a )?mission\s*[:,\-–]\s*(\S.*)/.ignoresCase().dotMatchesNewlines()) else { return nil }
        return match.1.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
