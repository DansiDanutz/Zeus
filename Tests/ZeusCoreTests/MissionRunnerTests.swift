import Foundation
import Synchronization
import Testing
@testable import ZeusBrain
@testable import ZeusCore
@testable import ZeusDesktop
@testable import ZeusUI

private final class Inbox: MailMessaging {
    let messages = Mutex<[MailMessage]>([])
    let isBroken = Mutex(false)
    /// Called while Mail is looking.
    let onLook = Mutex<(@Sendable () -> Void)?>(nil)

    func add(_ id: String, from sender: String = "seller@cars.example", isRead: Bool = false, receivedAt: Date? = nil) {
        messages.withLock { $0.append(MailMessage(id: id, mailbox: "INBOX", sender: sender, to: [], subject: "Passat", date: "", receivedAt: receivedAt, isRead: isRead, body: "Text \(id)")) }
    }

    func listMessages(mailbox: String, query: String?, sender: String?, unreadOnly: Bool, limit: Int) async throws -> [MailMessage] {
        onLook.withLock { $0 }?()
        if isBroken.withLock({ $0 }) { throw NativeFailure.refused("Mail is not reachable.") }
        return messages.withLock { all in all.filter { message in sender.map { message.sender.contains($0) } ?? true } }
    }

    func access() -> NativeAccess { .allowed }
    func requestAccess() async -> NativeAccess { .allowed }
    func create(_ draft: MailDraft) async throws -> String { "" }
    func update(_ id: String, to draft: MailDraft, adding attachments: [String]) async throws {}
    func draft(_ id: String) async throws -> MailDraft? { nil }
    func readMessage(id: String, mailbox: String?) async throws -> MailMessage? { nil }
    func replyMessage(id: String, body: String, replyAll: Bool, sendNow: Bool, attachments: [String]) async throws -> String { "" }
    func sendMessage(_ draft: MailDraft) async throws -> String { "" }
    func sendDraft(id: String) async throws -> String { "" }
    func sentMessages(subject: String, to: [String]) async throws -> Set<String> { [] }
}

@Suite("Missions over several days")
struct MissionRunnerTests {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("zeus-missions-\(UUID().uuidString)")
    private let store: SQLiteMissionStore
    private let mandates: MandateStore
    private let inbox = Inbox()
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    init() throws {
        store = try SQLiteMissionStore(url: folder.appendingPathComponent("missions.sqlite3"))
        mandates = MandateStore(url: folder.appendingPathComponent("mandates.json"))
    }

    private func mission(phase: MissionPhase = .searching, mandate: String? = nil, sender: String? = nil) throws -> MissionRecord {
        let mission = MissionRecord(title: "Car", goal: "Buy a car", mandateID: mandate, phase: phase, watchMailSender: sender)
        try store.create(mission)
        return mission
    }

    /// A mandate for mail alone gives no leave to buy, also when nobody is there.
    @Test func aMissionKeepsToWhatItsMandateAllows() async {
        let mandate = MissionMandate(title: "Mail", criteria: "", allowedCapabilities: [.email])
        let session = MissionRunner.makeSession(for: MissionRecord(title: "Mail", goal: "Answer the seller"), mandate: mandate, newMessages: [], config: ZeusConfig(), fake: true)
        #expect(await session.effectiveMandateCapabilities == [.email])
        #expect(await session.effectiveExecutorPolicyMode)
    }

    private func runner(_ launcher: @escaping MissionRunner.SessionLauncher) -> MissionRunner {
        MissionRunner(store: store, mandateStore: mandates, mail: inbox, mailPollIntervalSeconds: 60, sessionLauncher: launcher)
    }

    private func outcome(_ text: String, kind: TaskOutcome.Kind = .change, status: TaskOutcome.Status = .finished, phase: MissionPhase = .searching) -> MissionStepOutcome {
        let result: Result<String, Error> = status == .finished ? .success(text) : .failure(AgentSessionError.stopped(text))
        return MissionStepOutcome(result: result, outcome: TaskOutcome(status: status, kind: kind, summary: text), phase: phase)
    }

    // MARK: - What a session says

    @Test func aSessionThatWaitsForAnAnswerKeepsTheMissionAlive() {
        let next = outcome("Offered 4650 EUR.\n[MISSION waiting sender=\"seller@cars.example\" query=\"Passat\"]")
        #expect(next.nextPhase == .awaitingReply && next.watchMailSender == "seller@cars.example" && next.watchMailQuery == "Passat")
        #expect(next.summary == "Offered 4650 EUR." && !next.isFailure)
        let unfinished = outcome("The task is not finished. [MISSION waiting sender=\"a@b.c\"]", status: .incomplete)
        #expect(unfinished.nextPhase == .awaitingReply && !unfinished.isFailure)
    }

    @Test func otherEndsOfASession() {
        #expect(outcome("Bought it.").nextPhase == .completed)
        #expect(outcome("Bought it. [MISSION completed]").nextPhase == .completed)
        let later = outcome("Nothing good yet. [MISSION later hours=\"12\"]")
        #expect(later.nextPhase == .searching && later.nextCheckAfterSeconds == 43_200)
        #expect(outcome("Which colour?", kind: .question).nextPhase == .paused)
        #expect(outcome("Stopped by user", status: .cancelled).nextPhase == .paused)
        let failed = outcome("No connection", status: .failed, phase: .negotiating)
        #expect(failed.isFailure && failed.nextPhase == .negotiating)
        #expect(outcome("[MISSION completed]", status: .failed).isFailure)
    }

    @Test func theGoalTellsHowToGoOn() throws {
        let goal = MissionRunner.buildResumptionGoal(for: try mission(), mandate: nil, newMessages: [])
        #expect(goal.contains("[MISSION waiting") && goal.contains("[MISSION later") && goal.contains("[MISSION completed]"))
    }

    // MARK: - Going on

    @Test func aFailureIsTriedAgainLaterAndNotForever() async throws {
        let mission = try mission(phase: .negotiating)
        let runner = runner { mission, _, _ in MissionStepOutcome(nextPhase: mission.phase, summary: "No connection", isFailure: true) }
        var now = start
        for attempt in 1...MissionRunner.mostFailures {
            #expect(store.dueMissions(now: now).count == 1, "attempt \(attempt)")
            _ = await runner.tick(now: now)
            let saved = try #require(store.get(id: mission.id))
            #expect(saved.phase == (attempt == MissionRunner.mostFailures ? .failed : .negotiating))
            guard let next = saved.nextCheckAt else { break }
            #expect(next > now && store.dueMissions(now: now).isEmpty)
            now = next
        }
        #expect(store.get(id: mission.id)?.sessionsRun == MissionRunner.mostFailures)
    }

    @Test func aReplyIsNotLostWhenItsSessionFails() async throws {
        let mission = try mission(phase: .awaitingReply, sender: "seller")
        inbox.add("7")
        let seen = Mutex<[[String]]>([])
        let runner = runner { mission, _, replies in
            let isFirst = seen.withLock { all in all.append(replies.map(\.id)); return all.count == 1 }
            return isFirst ? MissionStepOutcome(nextPhase: mission.phase, summary: "No connection", isFailure: true)
                : MissionStepOutcome(nextPhase: .awaitingReply, summary: "Answered")
        }
        _ = await runner.runMission(id: mission.id, now: start)
        _ = await runner.runMission(id: mission.id, now: start.addingTimeInterval(3_600))
        let third = await runner.runMission(id: mission.id, now: start.addingTimeInterval(7_200))
        #expect(seen.withLock { $0 } == [["7"], ["7"]])
        #expect(third?.ranSession == false)
    }

    @Test func aReplyIsNotLostWhenAnotherTaskComesFirst() async throws {
        let mission = try mission(phase: .awaitingReply, sender: "seller")
        inbox.add("7", isRead: true)
        let seen = Mutex<[[String]]>([])
        let runner = runner { mission, _, replies in
            let isFirst = seen.withLock { all in all.append(replies.map(\.id)); return all.count == 1 }
            return isFirst ? MissionStepOutcome(nextPhase: mission.phase, summary: "Put off", nextCheckAfterSeconds: 300, wasPutOff: true)
                : MissionStepOutcome(nextPhase: .completed, summary: "Bought")
        }
        let first = await runner.runMission(id: mission.id, now: start)
        #expect(first?.ranSession == false && store.get(id: mission.id)?.sessionsRun == 0)
        #expect(store.dueMissions(now: start.addingTimeInterval(299)).isEmpty)
        _ = await runner.runMission(id: mission.id, now: start.addingTimeInterval(300))
        #expect(seen.withLock { $0 } == [["7"], ["7"]])
    }

    @Test func mailReadBeforeTheWaitIsNoAnswer() async throws {
        let mission = try mission()
        inbox.add("1", isRead: true)
        let calls = Mutex(0)
        let runner = runner { _, _, _ in
            calls.withLock { $0 += 1 }
            return MissionStepOutcome(nextPhase: .awaitingReply, summary: "Asked", watchMailSender: "seller", replacesWatch: true)
        }
        _ = await runner.runMission(id: mission.id, now: start)
        let quiet = await runner.runMission(id: mission.id, now: start.addingTimeInterval(120))
        #expect(quiet?.ranSession == false && calls.withLock { $0 } == 1)
        inbox.add("2")
        let woken = await runner.runMission(id: mission.id, now: start.addingTimeInterval(240))
        #expect(woken?.newMailCount == 1 && calls.withLock { $0 } == 2)
    }

    @Test func mailThatCannotBeReadIsSaidOnceAndTriedAgain() async throws {
        let mission = try mission(phase: .awaitingReply, sender: "seller")
        inbox.isBroken.withLock { $0 = true }
        let runner = runner { _, _, _ in MissionStepOutcome(nextPhase: .completed, summary: "Done") }
        for hour in 0..<3 { _ = await runner.runMission(id: mission.id, now: start.addingTimeInterval(Double(hour) * 3_600)) }
        let saved = try #require(store.get(id: mission.id))
        #expect(saved.phase == .awaitingReply && saved.nextCheckAt != nil && saved.sessionsRun == 0)
        #expect(saved.history.count { $0.kind == "mail_error" } == 1)
    }

    @Test func waitingWithoutMailDoesNotAskAModelEveryFewMinutes() async throws {
        let mission = try mission()
        _ = await runner { _, _, _ in MissionStepOutcome(nextPhase: .awaitingReply, summary: "Waiting for a call") }.runMission(id: mission.id, now: start)
        let next = try #require(store.get(id: mission.id)?.nextCheckAt)
        #expect(next.timeIntervalSince(start) >= 3_600)
    }

    /// The person reads it at once, and Zeus has not seen it.
    @Test func aReplyThatComesDuringTheSessionIsDelivered() async throws {
        let mission = try mission(), inbox = inbox, start = start
        inbox.add("1", isRead: true, receivedAt: start.addingTimeInterval(-3_600))
        let seen = Mutex<[[String]]>([])
        let runner = runner { _, _, replies in
            if seen.withLock({ all in all.append(replies.map(\.id)); return all.count == 1 }) { inbox.add("2", isRead: true, receivedAt: start.addingTimeInterval(40)) }
            return MissionStepOutcome(nextPhase: .awaitingReply, summary: "Asked", watchMailSender: "seller", replacesWatch: true)
        }
        _ = await runner.runMission(id: mission.id, now: start)
        _ = await runner.runMission(id: mission.id, now: start.addingTimeInterval(120))
        #expect(seen.withLock { $0 } == [[], ["2"]])
    }

    @Test(arguments: [TaskOutcome.Kind.question, .change])
    func aReplyIsNotLostWhenItsSessionIsStopped(_ kind: TaskOutcome.Kind) async throws {
        let mission = try mission(phase: .awaitingReply, sender: "seller")
        inbox.add("7")
        let stopped = outcome("Which colour?", kind: kind, status: kind == .question ? .finished : .cancelled, phase: .awaitingReply)
        let seen = Mutex<[[String]]>([])
        let runner = runner { _, _, replies in
            seen.withLock { $0.append(replies.map(\.id)) }
            return stopped
        }
        _ = await runner.runMission(id: mission.id, now: start)
        let paused = try #require(store.get(id: mission.id))
        #expect(paused.phase == .paused && paused.lastSeenMailIDs.isEmpty && paused.notes.contains("id 7 from seller"))
        try store.transition(id: mission.id, to: .awaitingReply, note: "Go on")
        _ = await runner.runMission(id: mission.id, now: start.addingTimeInterval(60))
        #expect(seen.withLock { $0 } == [["7"], ["7"]])
    }

    @Test func mailSaysHowLongAgoItCame() {
        #expect(AppleMail.receivedAt(age: NSAppleEventDescriptor(int32: 90), now: start) == start.addingTimeInterval(-90))
        #expect(AppleMail.receivedAt(age: NSAppleEventDescriptor(double: 90), now: start) == start.addingTimeInterval(-90))
        #expect(AppleMail.receivedAt(age: NSAppleEventDescriptor(string: ""), now: start) == nil)
    }

    // MARK: - One at a time, and the person decides

    /// Both listed it as due. The second comes when the first is done with it.
    @Test func whatAnotherScheduleHasDoneIsNotDoneAgain() async throws {
        let mission = try mission()
        let calls = Mutex(0)
        let runner = runner { _, _, _ in
            calls.withLock { $0 += 1 }
            return MissionStepOutcome(nextPhase: .searching, summary: "Nothing yet", nextCheckAfterSeconds: 86_400)
        }
        #expect(await runner.runMission(id: mission.id, now: start, onlyIfDue: true) != nil)
        #expect(await runner.runMission(id: mission.id, now: start, onlyIfDue: true) == nil)
        #expect(calls.withLock { $0 } == 1)
        // A person who asks for a step gets one.
        #expect(await runner.runMission(id: mission.id, now: start) != nil)
    }

    @Test(arguments: [nil, MissionPhase.paused, .cancelled])
    func whatThePersonDecidesWhileMailLooksCounts(_ phase: MissionPhase?) async throws {
        let mission = try mission(phase: .awaitingReply, sender: "seller"), store = store
        inbox.onLook.withLock { look in
            look = {
                if let phase { _ = try? store.transition(id: mission.id, to: phase, note: "By hand") } else { _ = try? store.remove(id: mission.id) }
            }
        }
        _ = await runner { _, _, _ in MissionStepOutcome(nextPhase: .completed, summary: "Done") }.runMission(id: mission.id, now: start)
        #expect(store.get(id: mission.id)?.phase == phase)
    }

    @Test func aClaimHoldsUntilItsOwnerGivesItBack() throws {
        let mission = try mission()
        let claim = try #require(store.claim(id: mission.id, now: start))
        #expect(store.claim(id: mission.id, now: start.addingTimeInterval(3 * 86_400)) == nil, "A session may take days")
        store.release(id: mission.id, claim: "somebody else's")
        #expect(store.claim(id: mission.id, now: start) == nil)
        store.release(id: mission.id, claim: claim)
        #expect(store.claim(id: mission.id, now: start) != nil)
        #expect(SQLiteMissionStore.startOfProcess(getpid()) != nil && SQLiteMissionStore.startOfProcess(0) == nil)
    }

    @Test func theSameMissionNeverRunsTwiceAtOnce() async throws {
        let mission = try mission()
        let other = try SQLiteMissionStore(url: store.url)
        let calls = Mutex(0)
        let launcher: MissionRunner.SessionLauncher = { _, _, _ in
            calls.withLock { $0 += 1 }
            try? await Task.sleep(for: .milliseconds(300))
            return MissionStepOutcome(nextPhase: .negotiating, summary: "Sent an offer")
        }
        let first = runner(launcher), second = MissionRunner(store: other, mandateStore: mandates, mail: nil, sessionLauncher: launcher)
        async let one = first.runMission(id: mission.id, now: start)
        async let two = second.runMission(id: mission.id, now: start)
        let results = await [one, two].compactMap { $0 }
        #expect(results.count == 1 && calls.withLock { $0 } == 1)
        #expect(await first.runMission(id: mission.id, now: start) != nil)
    }

    @Test(arguments: [MissionPhase.cancelled, .paused])
    func whatThePersonDecidesMeanwhileCounts(_ phase: MissionPhase) async throws {
        let mission = try mission(), store = store
        let result = await runner { mission, _, _ in
            _ = try? store.transition(id: mission.id, to: phase, note: "By hand")
            return MissionStepOutcome(nextPhase: .negotiating, summary: "Sent an offer")
        }.runMission(id: mission.id, now: start)
        #expect(result?.newPhase == phase)
        let saved = try #require(store.get(id: mission.id))
        #expect(saved.phase == phase && saved.nextCheckAt == nil && saved.history.contains { $0.summary == "Sent an offer" })
    }

    @Test func aMissionDeletedMeanwhileStaysDeleted() async throws {
        let mission = try mission(), store = store
        _ = await runner { mission, _, _ in
            _ = try? store.remove(id: mission.id)
            return MissionStepOutcome(nextPhase: .negotiating, summary: "Sent an offer")
        }.runMission(id: mission.id, now: start)
        #expect(store.get(id: mission.id) == nil)
    }

    @Test func withoutItsMandateItPauses() async throws {
        var mandate = MissionMandate(title: "Car", criteria: "", maxSpend: 100, currency: "EUR", allowedCapabilities: MandateCapability.allFullAutonomy)
        mandate.active = false
        try mandates.save(mandate)
        let mission = try mission(mandate: mandate.id)
        let result = await runner { _, _, _ in MissionStepOutcome(nextPhase: .completed, summary: "Done") }.runMission(id: mission.id, now: start)
        #expect(result?.newPhase == .paused && result?.ranSession == false)
    }

    // MARK: - In the app

    @MainActor @Test func theAppTellsHowTheSessionOfAMissionEnded() async {
        let controller = AppController()
        let end = await withCheckedContinuation { continuation in
            controller.startSession(goal: "Demo step", useFakeDemo: true, mission: MissionRun(goal: "Demo", mandate: nil, continuation: continuation))
        }
        guard case let .finished(result, outcome) = end else { Issue.record("It did not finish"); return }
        #expect((try? result.get()) != nil && outcome?.isSuccess == true)
        #expect(controller.missionRuns.isEmpty)
    }

    @MainActor @Test func anotherTaskOnlyPutsAMissionOff() async {
        let controller = AppController()
        controller.config.allowConcurrentLanes = false
        let end = await withCheckedContinuation { continuation in
            controller.startSession(goal: "Demo step", useFakeDemo: true, mission: MissionRun(goal: "Demo", mandate: nil, continuation: continuation))
            controller.startSession(goal: "Another demo step", useFakeDemo: true)
        }
        if case .replaced = end {} else { Issue.record("It was not put off") }
        controller.emergencyStop()
    }

    @Test func aMissionIsStartedWithItsWord() {
        #expect(AppController.missionGoal(in: "Mission: find a VW Passat") == "find a VW Passat")
        #expect(AppController.missionGoal(in: "new mission, buy a ticket\nunder 200") == "buy a ticket\nunder 200")
        #expect(AppController.missionGoal(in: "Open Mission Control") == nil)
        #expect(AppController.missionGoal(in: "mission:") == nil)
    }
}
