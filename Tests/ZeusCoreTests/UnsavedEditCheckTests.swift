import Foundation
import Synchronization
import Testing
@testable import ZeusBrain
import ZeusCore
import ZeusDesktop

/// Types an event, says it is finished, and clicks beside the box when it is told that the box is open.
private final class SchedulingPlanner: VisionPlannerClient {
    let hints = Mutex([String]())
    let boxIsOpen = Mutex(true)
    let types: Bool
    let closesBox: Bool

    init(types: Bool, closesBox: Bool) {
        self.types = types
        self.closesBox = closesBox
    }

    func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
        let hint = request.recoveryHint ?? ""
        hints.withLock { $0.append(hint) }
        let call: ToolCallPayload
        if request.step == 1, types {
            call = ToolCallPayload(name: "type_text", argumentsJSON: #"{"text":"Dentist","submit":false}"#)
        } else if closesBox, hint.contains("still open for editing") {
            boxIsOpen.withLock { $0 = false }
            call = ToolCallPayload(name: "left_click", argumentsJSON: #"{"x":500,"y":60}"#)
        } else {
            call = ToolCallPayload(name: "done", argumentsJSON: #"{"summary":"The dentist appointment is at 15:00."}"#)
        }
        return PlannerResponse(toolCalls: [call], assistantText: nil, modelUsed: "mock", latencyMs: 1)
    }

    func ping() async throws -> PingResult {
        PingResult(ok: true, provider: .deepseek, model: "mock", latencyMs: 1, message: "OK")
    }
}

@Suite("An event or reminder counts only once its app has saved it")
struct UnsavedEditCheckTests {
    @Test func anOpenBoxIsClosedBeforeTheTaskEnds() async throws {
        let (hints, result) = try await run("Add a dentist appointment on 12 January")
        #expect(hints.count(where: { $0.contains("still open for editing") }) == 1)
        #expect(throws: Never.self) { try result.get() }
    }

    @Test func anEventThatStaysUnsavedIsNotReportedAsDone() async throws {
        let (_, result) = try await run("Add a dentist appointment on 12 January", closesBox: false)
        #expect { try result.get() } throws: { "\($0)".contains("not saved the event") }
    }

    @Test func aTypedEventIsCheckedEvenWhenAnAnswerIsWantedToo() async throws {
        let (hints, _) = try await run("Add a dentist appointment on 12 January and tell me which day that is")
        #expect(hints.contains { $0.contains("still open for editing") })
    }

    @Test func aReminderIsCheckedToo() async throws {
        let (hints, _) = try await run("Remind me to call the accountant at 9", app: "com.apple.reminders")
        #expect(hints.contains { $0.contains("Reminders has not saved the reminder") })
    }

    @Test func anAdmittedMistakeIsNoticed() {
        #expect(AnswerSummary.admitsUnaskedChange("Saved. Note: the third line was also changed by the replace-all; it needs reverting."))
        #expect(AnswerSummary.admitsUnaskedChange("The second file was accidentally deleted."))
        #expect(AnswerSummary.admitsUnaskedChange("The second file was accidentally deleted without being asked."))
        #expect(AnswerSummary.admitsUnaskedChange("The third row was accidentally changed, which you did not request."))
        #expect(!AnswerSummary.admitsUnaskedChange("The second folder was also renamed as requested."))
        #expect(!AnswerSummary.admitsUnaskedChange("Nothing was accidentally changed."))
        #expect(!AnswerSummary.admitsUnaskedChange("Changed Monday to Tuesday in both places and saved. The third line is as it was."))
    }

    @Test func onlyLookingAtAnEventEndsAtOnce() async throws {
        let (hints, result) = try await run("When is my dentist appointment?", types: false)
        #expect(!hints.contains { $0.contains("still open for editing") })
        #expect(throws: Never.self) { try result.get() }
    }

    @Test func textThatWasNeverSentIsNoEdit() async throws {
        let (hints, _) = try await run("When is my dentist appointment?", keyboardReaches: false)
        #expect(hints.count > 1)
        #expect(!hints.contains { $0.contains("still open for editing") })
    }

    @Test func otherAppsAndAHiddenCalendarAreNotRead() async throws {
        let (other, _) = try await run("Add a dentist appointment on 12 January", app: "com.apple.Notes")
        let (hidden, _) = try await run("Add a dentist appointment on 12 January", hidden: ["com.apple.iCal"])
        #expect(!(other + hidden).contains { $0.contains("still open for editing") })
    }

    private func run(_ goal: String, types: Bool = true, closesBox: Bool = true, app: String = "com.apple.iCal",
                     hidden: [String] = [], keyboardReaches: Bool = true) async throws -> (hints: [String], result: Result<String, Error>) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var config = ZeusConfig()
        config.interactionMode = .act
        config.reviewMode = .never
        config.selfLearningEnabled = false
        config.maxSteps = 8
        config.privacyBlackoutBundleIDs = hidden
        config.autoCleanupOpenedWindows = false
        let planner = SchedulingPlanner(types: types, closesBox: closesBox)
        let session = AgentSession(
            goal: goal, config: config, planner: planner,
            capturer: SyntheticScreenCapture(), inputDriver: DryRunInputDriver(),
            auditLogger: AuditLogger(logURL: root.appendingPathComponent("audit.jsonl")),
            contextProvider: { _ in
                AccessibilitySnapshot(windowContext: WindowContextSnapshot(
                    frontmostAppName: "App", frontmostBundleID: app, frontmostPID: 7), elements: [])
            }, ocrProvider: { _, _ in [] }, sessionsDirectory: root.appendingPathComponent("sessions"),
            unsavedEditReader: { bundleID, _ in bundleID == app && planner.boxIsOpen.withLock { $0 } }, savedEntryReader: { _ in ["Dentist. Starts on 12 January 2027 at 15:00 and ends at 16:00."] },
            confirmationHandler: { _ in true }, screenLockChecker: { false }, keyboardFocusEnsurer: { _ in keyboardReaches }
        )
        async let outcome = session.run()
        for await event in session.events {
            if case .paused = event { await session.resume() }
        }
        let result = await outcome
        return (planner.hints.withLock { $0 }, result.mapError { $0 as Error })
    }
}
