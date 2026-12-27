import Foundation
import Testing
@testable import ZeusBrain
@testable import ZeusCore
@testable import ZeusDesktop

/// Writes an amount, or asks first once it is told to check.
private actor QuotePlanner: VisionPlannerClient {
    private(set) var hints: [String] = []
    private let asksWhenReminded: Bool
    private let writes: Bool
    /// One for each time it calls `done`; the last one is repeated.
    private var answers: [String]
    private let asksFirst: Bool
    private let pastes: Bool
    init(asksWhenReminded: Bool, writes: Bool, answers: [String], asksFirst: Bool, pastes: Bool) {
        (self.asksFirst, self.pastes) = (asksFirst, pastes)
        (self.asksWhenReminded, self.writes, self.answers) = (asksWhenReminded, writes, answers)
    }

    func ping() async throws -> PingResult { throw CancellationError() }

    func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
        if let hint = request.recoveryHint { hints.append(hint) }
        let reminded = hints.contains { $0.contains("ask_user") }
        let name: String, arguments: [String: Any]
        if asksFirst, request.step == 1 {
            (name, arguments) = ("ask_user", ["question": "Should I read the files now?"])
        } else if reminded, asksWhenReminded {
            (name, arguments) = ("ask_user", ["question": "Quote A or Quote B?"])
        } else if writes, request.step <= (reminded ? 2 : 1) {
            (name, arguments) = pastes ? ("paste", ["text": "Use vendor Alpha > /tmp/out/invoice.md"]) : ("type_text", ["text": "echo 'EUR 1,250.00' > /tmp/out/invoice.md", "submit": true])
        } else {
            (name, arguments) = ("done", ["summary": answers.count > 1 ? answers.removeFirst() : answers[0]])
        }
        let data = try JSONSerialization.data(withJSONObject: arguments)
        return PlannerResponse(toolCalls: [ToolCallPayload(name: name, argumentsJSON: String(decoding: data, as: UTF8.self))],
                               assistantText: nil, modelUsed: "test", latencyMs: 1)
    }
}

@Suite struct GuessCheckTests {
    private func run(goal: String, asks: Bool, writes: Bool = true, maxSteps: Int = 6, answers: [String] = ["The amount is EUR 1,250.00."], asksFirst: Bool = false, pastes: Bool = false) async throws -> (typed: [String], outcome: String?, reminders: Int, summary: String?) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        var config = ZeusConfig()
        config.provider = .demo
        config.interactionMode = .act
        config.reviewMode = .never
        config.allowDestructiveInNeverMode = true
        config.fastCommandRoutingEnabled = false
        config.selfLearningEnabled = false
        config.useStreamingCommands = false
        config.decision2Enabled = false
        config.enableLocalROIGrounder = false
        config.enableVisualActionVerifier = false
        config.speedProfile = .fastest
        config.maxSteps = maxSteps
        let driver = DryRunInputDriver()
        let planner = QuotePlanner(asksWhenReminded: asks, writes: writes, answers: answers, asksFirst: asksFirst, pastes: pastes)
        let session = AgentSession(
            goal: goal, config: config, planner: planner, capturer: SyntheticScreenCapture(), inputDriver: driver,
            auditLogger: AuditLogger(logURL: dir.appendingPathComponent("audit.jsonl")),
            contextProvider: { _ in
                AccessibilitySnapshot(windowContext: AccessibilityInspector.windowContext(
                    appName: "Terminal", bundleID: "com.apple.Terminal", windowTitle: "zsh", focusedRole: "AXTextArea",
                    focusedSubrole: "", focusedValue: { "me@mac ~ % " }
                ), elements: [])
            },
            ocrProvider: { _, _ in [] }, sessionsDirectory: dir, screenLockChecker: { false }
        )
        _ = await session.run(autoDenyConfirmations: true)
        return (await driver.recordedOperations, await session.lastTranscript?.outcome,
                await planner.hints.filter { $0.contains("not to guess") }.count, await session.lastTranscript?.finalSummary)
    }

    @Test(arguments: [false, true]) func asksInsteadOfWritingAGuess(pastes: Bool) async throws {
        let result = try await run(goal: "Pay the studio the right amount. Don't guess.", asks: true, pastes: pastes)
        #expect(result.typed.isEmpty)
        #expect(result.outcome == "asked_user")
    }

    @Test func asksInsteadOfReportingAGuess() async throws {
        let result = try await run(goal: "Which amount do I owe? Don\u{2019}t guess.", asks: true, writes: false)
        #expect(result.outcome == "asked_user")
    }

    @Test func aSettledChoiceIsWrittenAfterOneReminder() async throws {
        let result = try await run(goal: "Enter the right amount for the studio. Don't guess.", asks: false)
        #expect(result.typed.count == 1)
        #expect(result.outcome == "completed")
        #expect(result.reminders == 1)
    }

    /// No step is left to follow a reminder, so it must not make a finished task look failed.
    @Test(arguments: [("Which amount do I owe? Don't guess.", "The amount is EUR 1,250.00."), ("What is the capital?", "Displayed the answer."), ("What is 2 + 3?", "Displayed 5.")])
    func theLastStepIsNotFailedByAReminder(goal: String, answer: String) async throws {
        let result = try await run(goal: goal, asks: true, writes: false, maxSteps: 1, answers: [answer])
        #expect(result.outcome == "completed")
    }

    @Test func anEmptyClaimIsReplacedByTheAnswer() async throws {
        let claim = "Showed only the 3 exceptions."
        let told = try await run(goal: "Show me only the exceptions.", asks: false, writes: false, answers: [claim, claim, "INV-1043, INV-2077 and INV-2078"])
        #expect(told.outcome == "completed")
        #expect(told.summary?.contains("INV-2077") == true)
        let never = try await run(goal: "Read /usr/share/dict. Show me only the exceptions.", asks: false, writes: false, answers: [claim])
        #expect(never.outcome != "completed")
        // Nothing was asked for but the action itself, so the claim is no reason to call the task failed.
        let shown = try await run(goal: "Open /usr/share/dict and display it.", asks: false, writes: false, answers: ["Displayed the folder."])
        #expect(shown.outcome == "completed")
    }

    /// The person had said which files to use, so there was nothing to ask yet.
    @Test(arguments: [("Read /usr/share/dict and tell me what is in it.", "completed"), ("Tell me what is in it.", "asked_user"),
                      ("The list is in /usr/share/dict. Do not read it.", "asked_user"), ("Read /tmp/no-such-folder-here/x.txt.", "asked_user")])
    func namedFilesAreReadBeforeAQuestion(goal: String, outcome: String) async throws {
        let result = try await run(goal: goal, asks: false, writes: false, answers: ["Finished"], asksFirst: true)
        #expect(result.outcome == outcome)
    }

    @Test func otherTasksAreNotHeldUp() async throws {
        let result = try await run(goal: "Put the studio's amount in the invoice.", asks: true)
        #expect(result.typed.count == 1)
        #expect(result.outcome == "completed")
    }

    @Test(arguments: [("Don't guess.", true), ("Pay it without guessing", true), ("No guesswork please", true),
                      ("Ask me if you're unsure.", true), ("Guess the number", false), ("Email the guest list", false)])
    func recognisesTheRequest(goal: String, expected: Bool) { #expect(GuessCheck.applies(to: goal) == expected) }

    @Test(arguments: [("ls -la inputs 2>&1", false), ("cat a.md 2>/dev/null", false), ("cd in && shasum -a 256 a.md", false),
                      ("printf 'x' > out.md", true), ("echo x | tee out.md", true), ("cp a.md out.md", true), ("sed -i '' s/a/b/ f", true)])
    func tellsWritingFromReadingInTerminal(command: String, expected: Bool) {
        #expect(GuessCheck.writesResult(.typeText(text: command, submit: true), inTerminal: true) == expected)
    }

    @Test func aPathTypedInAnOpenDialogIsNotAResult() {
        #expect(!GuessCheck.writesResult(.typeText(text: "/Users/me/quote.md", submit: true), inTerminal: false))
        #expect(GuessCheck.writesResult(.typeText(text: "EUR 1,250.00", submit: false), inTerminal: false))
        #expect(GuessCheck.writesResult(.paste(text: "EUR 1,250.00"), inTerminal: false))
        #expect(!GuessCheck.writesResult(.paste(text: "/Users/me/quote.md"), inTerminal: false))
        #expect(GuessCheck.writesResult(.say(text: "Use vendor Alpha."), inTerminal: false))
        #expect(GuessCheck.writesResult(.say(text: "You owe 1,250 euros."), inTerminal: false))
        #expect(!GuessCheck.writesResult(.say(text: "Reading the quotes now."), inTerminal: false))
    }

    @Test func aLongSearchIsRemindedTwice() {
        #expect((1...20).filter { GuessCheck.isWandering(step: $0, openedAt: 2) } == [5, 9])
        #expect(!GuessCheck.isWandering(step: 3, openedAt: nil))
    }
}
