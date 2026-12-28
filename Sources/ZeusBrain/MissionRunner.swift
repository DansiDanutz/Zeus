import Foundation
import ZeusCore
import ZeusDesktop

/// Persistent multi-day mission driver with zero-LLM Mail reply wakeups.
public final class MissionRunner: @unchecked Sendable {
    public typealias SessionLauncher = @Sendable (MissionRecord, MissionMandate?, [MailMessage]) async -> MissionStepOutcome

    private let store: SQLiteMissionStore
    private let mandateStore: MandateStore
    private let mail: (any MailMessaging)?
    private let mailPollIntervalSeconds: Double
    private let sessionLauncher: SessionLauncher

    public init(
        store: SQLiteMissionStore,
        mandateStore: MandateStore = MandateStore(),
        mail: (any MailMessaging)? = AppleMail(),
        mailPollIntervalSeconds: Double = 300,
        sessionLauncher: @escaping SessionLauncher
    ) {
        self.store = store
        self.mandateStore = mandateStore
        self.mail = mail
        self.mailPollIntervalSeconds = max(1, mailPollIntervalSeconds)
        self.sessionLauncher = sessionLauncher
    }

    public func tick(now: Date = Date()) async -> [MissionTickResult] {
        var results: [MissionTickResult] = []
        for mission in store.dueMissions(now: now) {
            if let result = await runMission(id: mission.id, now: now) {
                results.append(result)
            }
        }
        return results
    }

    public func runMission(id: String, now: Date = Date()) async -> MissionTickResult? {
        guard var mission = store.get(id: id), mission.phase.isActive else { return nil }
        let previousPhase = mission.phase
        let mandate = mission.mandateID.flatMap { mandateStore.mandate(id: $0) }
        var newMessages: [MailMessage] = []

        if mission.phase == .awaitingReply,
           let mail,
           (mission.watchMailQuery != nil || mission.watchMailSender != nil) {
            let fetched = (try? await mail.listMessages(
                mailbox: "INBOX",
                query: mission.watchMailQuery,
                sender: mission.watchMailSender,
                unreadOnly: false,
                limit: 15
            )) ?? []
            let seen = Set(mission.lastSeenMailIDs)
            newMessages = fetched.filter { !seen.contains($0.id) }
            if newMessages.isEmpty {
                mission.nextCheckAt = now.addingTimeInterval(mailPollIntervalSeconds)
                mission.updatedAt = now
                try? store.update(mission)
                return MissionTickResult(
                    missionID: mission.id,
                    previousPhase: previousPhase,
                    newPhase: mission.phase,
                    ranSession: false,
                    newMailCount: 0,
                    summary: "No new reply yet; scheduled next check."
                )
            }
            mission.lastSeenMailIDs += newMessages.map(\.id)
            mission.phase = .negotiating
            mission.updatedAt = now
            try? store.update(mission)
            try? store.appendEvent(
                id: mission.id,
                phase: .negotiating,
                kind: "mail_wakeup",
                summary: "Woke on \(newMessages.count) new message(s): \(newMessages.map(\.subject).joined(separator: ", "))",
                now: now
            )
        }

        let outcome = await sessionLauncher(mission, mandate, newMessages)
        mission.phase = outcome.nextPhase
        if let notes = outcome.notes { mission.notes = notes }
        if let candidatesJSON = outcome.candidatesJSON { mission.candidatesJSON = candidatesJSON }
        if let watchQuery = outcome.watchMailQuery { mission.watchMailQuery = watchQuery }
        if let watchSender = outcome.watchMailSender { mission.watchMailSender = watchSender }
        mission.sessionsRun += 1
        mission.updatedAt = now
        if outcome.nextPhase.isTerminal || outcome.nextPhase == .paused {
            mission.nextCheckAt = nil
        } else if let after = outcome.nextCheckAfterSeconds {
            mission.nextCheckAt = now.addingTimeInterval(max(0, after))
        } else if outcome.nextPhase == .awaitingReply {
            mission.nextCheckAt = now.addingTimeInterval(mailPollIntervalSeconds)
        } else {
            mission.nextCheckAt = nil
        }
        try? store.update(mission)
        try? store.appendEvent(id: mission.id, phase: outcome.nextPhase, kind: "session", summary: outcome.summary, now: now)

        if outcome.spendRecorded > 0, let mandateID = mission.mandateID {
            _ = try? mandateStore.recordSpend(id: mandateID, amount: outcome.spendRecorded)
        }

        return MissionTickResult(
            missionID: mission.id,
            previousPhase: previousPhase,
            newPhase: outcome.nextPhase,
            ranSession: true,
            newMailCount: newMessages.count,
            summary: outcome.summary
        )
    }

    public static func buildResumptionGoal(
        for mission: MissionRecord,
        mandate: MissionMandate?,
        newMessages: [MailMessage]
    ) -> String {
        var parts = [
            "Mission: \(mission.title) [phase: \(mission.phase.rawValue)]",
            "Goal: \(mission.goal)",
        ]
        if let mandate {
            parts.append(mandate.plannerSection())
        }
        if !mission.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            parts.append("Prior notes:\n\(mission.notes)")
        }
        if !mission.candidatesJSON.isEmpty && mission.candidatesJSON != "[]" {
            parts.append("Prior candidates JSON:\n\(mission.candidatesJSON)")
        }
        if !newMessages.isEmpty {
            let formatted = newMessages.map {
                "- id:\($0.id) From: \($0.sender) | Subject: \($0.subject)\n  \($0.body.prefix(1_000))"
            }.joined(separator: "\n")
            parts.append("New incoming email replies:\n\(formatted)")
        }
        return parts.joined(separator: "\n\n")
    }

    public static func defaultSessionLauncher(config: ZeusConfig, fake: Bool = false) -> SessionLauncher {
        { mission, mandate, newMessages in
            var runConfig = config
            if mandate != nil {
                runConfig.executorPolicyMode = true
                runConfig.enableOrchestrator = true
            }
            let goal = buildResumptionGoal(for: mission, mandate: mandate, newMessages: newMessages)
            if !fake {
                runConfig = ProviderFactory.choice(for: goal, config: runConfig).config
            }
            let planner = fake ? DemoScriptedClient() : ProviderFactory.makeClient(config: runConfig)
            let capturer: ScreenCapturing = fake ? SyntheticScreenCapture() : ScreenCaptureKitDriver()
            let driver: DesktopInputDriver = (fake || runConfig.reviewMode == .dryRun)
                ? DryRunInputDriver()
                : CoreGraphicsInputDriver(mouseSpeed: runConfig.mouseSpeed)
            let needsVault = runConfig.allowVaultAutofill || mandate?.allows(.vaultFill) == true
            let session = AgentSession(
                goal: goal,
                config: runConfig,
                planner: planner,
                capturer: capturer,
                inputDriver: driver,
                longestTask: runConfig.unlimitedMissionLimits ? TaskLimits.unlimitedDuration : TaskLimits.longestTask,
                blindVault: needsVault ? KeychainBlindVault() : nil,
                activeMandate: mandate,
                mandateStore: MandateStore(),
                escalationPlannerProvider: fake ? nil : ProviderFactory.escalation(for: runConfig),
                refusalFallbackProvider: fake ? nil : ProviderFactory.refusalFallback(for: runConfig),
                modelResults: fake ? nil : ModelResultStore()
            )
            let result = await session.run()
            switch result {
            case let .success(summary):
                let nextPhase: MissionPhase = mission.phase == .awaitingReply ? .negotiating : .completed
                return MissionStepOutcome(nextPhase: nextPhase, summary: summary, notes: summary)
            case let .failure(error):
                return MissionStepOutcome(nextPhase: .failed, summary: error.localizedDescription)
            }
        }
    }
}
