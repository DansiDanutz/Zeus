import Foundation
import Synchronization
import Testing
@testable import ZeusBrain
import ZeusCore
import ZeusDesktop

/// Opens a draft, then says it is finished every time it is asked.
private final class DraftingPlanner: VisionPlannerClient {
    let hints = Mutex([String]())

    func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
        hints.withLock { $0.append(request.recoveryHint ?? "") }
        let call = request.step == 1
            ? ToolCallPayload(name: "hotkey", argumentsJSON: #"{"keys":["cmd","n"]}"#)
            : ToolCallPayload(name: "done", argumentsJSON: #"{"summary":"Draft to finance@example.test saved, not sent."}"#)
        return PlannerResponse(toolCalls: [call], assistantText: nil, modelUsed: "mock", latencyMs: 1)
    }

    func ping() async throws -> PingResult {
        PingResult(ok: true, provider: .deepseek, model: "mock", latencyMs: 1, message: "OK")
    }
}

@Suite("The Mail draft goes to the person who was asked for")
struct MailDraftCheckTests {
    private static let goal = #"Create a draft email to finance@example.test with subject "October exceptions". List the exceptions."#

    private func problem(_ to: [String], cc: [String] = [], subject: String = "October exceptions", goal: String = goal,
                         corrections: [String] = [], isFinished: Bool = true) -> MailDraftCheck.Problem? {
        MailDraftCheck.problem(in: MailDraftFields(to: to, cc: cc, subject: subject), goal: goal, corrections: corrections, isFinished: isFinished)
    }

    @Test func aFittingDraftIsFine() {
        #expect(problem(["finance@example.test"]) == nil)
        #expect(problem(["Finance@Example.test"], subject: " October  exceptions") == nil)
        #expect(problem([], subject: "", isFinished: false) == nil)
        #expect(problem(["Maria Pop"], subject: "Hi", goal: "Draft email to Maria Pop") == nil)
        #expect(problem(["Maria Pop"], goal: "Draft email to Maria Pop (maria@example.test)") == nil)
        #expect(problem(["a@x.test", "b@x.test"], goal: "Draft email to a@x.test and b@x.test") == nil)
        #expect(problem(["a@x.test"], cc: ["Boss"], goal: "Draft email to a@x.test, cc my boss") == nil)
    }

    @Test func aSuggestionInsteadOfTheAddressIsNoticed() throws {
        let found = try #require(problem(["David Ai"], isFinished: false))
        #expect(found.message.contains("shows \"David Ai\""))
        #expect(!found.isCertain, "It may be how Mail shows the contact with that address")
        #expect(found.note.contains("David Ai"))
        #expect(problem(["other@example.test"])?.isCertain == true)
        #expect(problem(["finance@example.test", "David Ai"])?.isCertain == true)
    }

    @Test func textInTheWrongFieldIsNoticed() {
        #expect(problem(["David Ai"], cc: ["finance@example.test"])?.isCertain == true)
        #expect(problem(["finance@example.test"], cc: ["October exceptions"], subject: "INV-1")?.message.contains("Cc field") == true)
        #expect(problem(["finance@example.test"], subject: "INV-1043")?.message.contains("subject") == true)
        #expect(problem([])?.message.contains("not addressed") == true)
        // A copy to oneself can be a setting in Mail.
        #expect(problem(["finance@example.test"], cc: ["Me"]) == nil)
    }

    @Test func theLatestRecipientCounts() {
        #expect(problem(["boss@example.test"], corrections: ["No, send it to boss@example.test"]) == nil)
        #expect(problem(["finance@example.test"], corrections: ["No, send it to boss@example.test"])?.isCertain == true)
        #expect(problem(["finance@example.test", "Boss"], corrections: ["Send it to boss@example.test too"]) == nil)
        #expect(problem(["finance@example.test"], subject: "New", corrections: ["Make the subject New"]) == nil)
    }

    @Test func anAddressInTheBodyIsNoRecipient() {
        let goal = "Create a draft email to finance@example.test. In the body ask them to reply to me@example.test."
        #expect(problem(["finance@example.test"], goal: goal) == nil)
        #expect(problem(["me@example.test"], goal: goal)?.isCertain == true)
        // Which of these are recipients cannot be told, so nothing is corrected.
        #expect(problem(["x@y.test"], goal: "Draft email to a@x.test saying that b@x.test has left") == nil)
        #expect(problem(["a@x.test", "Boss"], goal: "Read the note for a@x.test") == nil)
    }

    @Test func everyNamedRecipientCounts() {
        let goal = "Create a draft email to Alice <alice@example.test> and Bob Pop <bob@example.test>"
        #expect(problem(["alice@example.test", "bob@example.test"], goal: goal) == nil)
        #expect(problem(["Alice", "Bob Pop"], goal: goal) == nil)
        #expect(problem(["alice@example.test"], goal: goal)?.message.contains("bob@example.test") == true)
        #expect(problem(["a@x.test"], cc: ["b@x.test"], goal: "Draft email to a@x.test, cc b@x.test") == nil)
    }

    @Test func aNameThatMayBeRightDoesNotHideAWrongSubject() {
        #expect(problem(["David Ai"], subject: "WRONG")?.isCertain == true)
        #expect(problem(["David Ai"], subject: "WRONG")?.message.contains("subject") == true)
    }

    @Test func onlyWholeAddressesWaitForSuggestions() {
        #expect(MailDraftCheck.isAddress("finance@example.test"))
        #expect(!MailDraftCheck.isAddress("Write to finance@example.test"))
        #expect(!MailDraftCheck.isAddress("October"))
    }

    @Test func aWrongRecipientIsNeverReportedAsSaved() async throws {
        let (hints, result) = try await run(MailDraftFields(to: ["other@example.test"], subject: "October exceptions"))
        #expect(hints.first?.contains("other@example.test") == true)
        #expect { try result.get() } throws: { "\($0)".contains("other@example.test") }
    }

    @Test func aNameThatMayBeRightIsMentioned() async throws {
        let (hints, result) = try await run(MailDraftFields(to: ["David Ai"], subject: "October exceptions"))
        #expect(hints.count(where: { $0.contains("David Ai") }) == 1)
        #expect(try result.get().contains("check that this is finance@example.test"))
    }

    @Test func aRightDraftEndsAtOnce() async throws {
        let (hints, result) = try await run(MailDraftFields(to: ["finance@example.test"], subject: "October exceptions"))
        #expect(hints.count == 2)
        #expect(throws: Never.self) { try result.get() }
    }

    private func run(_ draft: MailDraftFields) async throws -> (hints: [String], result: Result<String, Error>) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var config = ZeusConfig()
        config.interactionMode = .act
        config.reviewMode = .never
        config.selfLearningEnabled = false
        config.maxSteps = 8
        config.autoCleanupOpenedWindows = false
        let planner = DraftingPlanner()
        let session = AgentSession(
            goal: Self.goal, config: config, planner: planner,
            capturer: SyntheticScreenCapture(), inputDriver: DryRunInputDriver(),
            auditLogger: AuditLogger(logURL: root.appendingPathComponent("audit.jsonl")),
            contextProvider: { _ in
                AccessibilitySnapshot(windowContext: WindowContextSnapshot(
                    frontmostAppName: "Mail", frontmostBundleID: "com.apple.mail", frontmostPID: 7), elements: [])
            }, ocrProvider: { _, _ in [] }, sessionsDirectory: root.appendingPathComponent("sessions"),
            mailDraftReader: { _ in draft }, confirmationHandler: { _ in true }, screenLockChecker: { false }, keyboardFocusEnsurer: { _ in true }
        )
        async let outcome = session.run()
        for await event in session.events {
            if case .paused = event { await session.resume() }
        }
        let result = await outcome
        return (planner.hints.withLock { $0 }, result.mapError { $0 as Error })
    }
}
