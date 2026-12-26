import Foundation
import Synchronization
import Testing
@testable import ZeusBrain
import ZeusCore
import ZeusDesktop

private struct ScriptedPlanner: VisionPlannerClient {
    let calls: [ToolCallPayload]
    func ping() async throws -> PingResult { throw CancellationError() }
    func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
        PlannerResponse(toolCalls: [calls[min(request.step, calls.count) - 1]], assistantText: nil, modelUsed: "test", latencyMs: 1)
    }
}

/// Zeus once answered "show me only the exceptions" with invoices it had never opened.
@Suite struct UnreadInputsTests {
    private static let answer = "INV-1042 is missing from the ledger: 318.40 EUR"
    private static let card = ToolCallPayload(
        name: "annotate", argumentsJSON: #"{"point":{"x":500,"y":260},"style":"card","label":"\#(answer)"}"#)
    private static let done = ToolCallPayload(name: "done", argumentsJSON: #"{"summary":"\#(answer)"}"#)

    private func run(_ calls: [ToolCallPayload], windowTitle: String = "zsh", file: String? = nil, asking question: String = "",
                     context: (@Sendable () -> WindowContextSnapshot)? = nil) async throws
        -> (cards: [String], outcome: String?, pauses: Int, typed: [String], summary: String?) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).standardizedFileURL
        let inputs = dir.appendingPathComponent("inputs")
        try FileManager.default.createDirectory(at: inputs, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try "a".write(to: inputs.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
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
        config.maxSteps = 6
        let driver = DryRunInputDriver()
        let session = AgentSession(
            goal: "Check the invoices in \(file.map { inputs.path + "/" + $0 } ?? inputs.path) against the ledger, limit 50 EUR.\(question)", config: config,
            planner: ScriptedPlanner(calls: calls), capturer: SyntheticScreenCapture(), inputDriver: driver,
            auditLogger: AuditLogger(logURL: dir.appendingPathComponent("audit.jsonl")),
            contextProvider: { _ in
                AccessibilitySnapshot(windowContext: context?() ?? WindowContextSnapshot(
                    frontmostAppName: "Terminal", frontmostBundleID: "com.apple.Terminal", windowTitle: windowTitle,
                    focusedRole: "AXTextArea", focusedValuePreview: "me@mac ~ %"
                ), elements: [])
            },
            ocrProvider: { _, _ in [] }, sessionsDirectory: dir, screenLockChecker: { false }
        )
        async let outcome = session.run(autoDenyConfirmations: true)
        var cards: [String] = []
        var pauses = 0
        for await event in session.events {
            if case .paused = event { pauses += 1; await session.resume() }
            if case let .annotated(annotation) = event { cards.append(annotation.label) }
        }
        _ = await outcome
        let transcript = await session.lastTranscript
        return (cards, transcript?.outcome, pauses, await driver.recordedOperations, transcript?.finalSummary)
    }

    @Test func figuresFromFilesThatWereNeverOpenedAreNotReported() async throws {
        let result = try await run([Self.card, Self.done])
        #expect(result.cards.isEmpty)
        #expect(result.outcome != "completed")
    }

    @Test func openingAnAppIsNotReadingTheFiles() async throws {
        let open = ToolCallPayload(name: "open_app", argumentsJSON: #"{"name":"Notes"}"#)
        #expect(try await run([open, Self.done]).outcome != "completed")
    }

    @Test(arguments: [
        ("type_text", #"{"text":"ls","submit":true}"#), ("type_text", #"{"text":"echo hello","submit":true}"#),
        ("hotkey", #"{"keys":["cmd","n"]}"#), ("hotkey", #"{"keys":["cmd","space"]}"#),
        // The Terminal in front may still show what an earlier task printed.
        ("click", #"{"point":{"x":500,"y":260}}"#), ("double_click", #"{"point":{"x":500,"y":260}}"#),
    ])
    func anUnrelatedActionIsNotReadingTheFiles(name: String, arguments: String) async throws {
        #expect(try await run([ToolCallPayload(name: name, argumentsJSON: arguments), Self.done]).outcome != "completed")
    }

    @Test(arguments: [
        ("type_text", #"{"text":"cat a.txt","submit":true}"#), ("type_text", #"{"text":"for f in *; do cat \"$f\"; done","submit":true}"#),
        ("hotkey", #"{"keys":["return"]}"#),
    ])
    func anActionThatCanShowAFileCounts(name: String, arguments: String) async throws {
        #expect(try await run([ToolCallPayload(name: name, argumentsJSON: arguments), Self.done]).outcome == "completed")
    }

    @Test(arguments: [
        ("hotkey", #"{"keys":["cmd","o"]}"#), ("hotkey", #"{"keys":["space"]}"#), ("double_click", #"{"point":{"x":500,"y":260}}"#),
    ])
    func inAnAppAClickOrShortcutCanShowAFile(name: String, arguments: String) async throws {
        let finder: @Sendable () -> WindowContextSnapshot = {
            WindowContextSnapshot(frontmostAppName: "Finder", frontmostBundleID: "com.apple.finder", windowTitle: "inputs", focusedRole: "AXOutline")
        }
        #expect(try await run([ToolCallPayload(name: name, argumentsJSON: arguments), Self.done], context: finder).outcome == "completed")
    }

    @Test func figuresAreReportedOnceTheFilesWereRead() async throws {
        let read = ToolCallPayload(name: "type_text", argumentsJSON: #"{"text":"cat inputs/a.txt","submit":true}"#)
        let result = try await run([read, Self.card, Self.done])
        #expect(result.cards == [Self.answer])
        #expect(result.outcome == "completed")
    }

    @Test func aFileThatIsAlreadyOpenCanBeReadFromTheScreen() async throws {
        #expect(try await run([Self.done], windowTitle: "a.txt \u{2014} Edited", file: "a.txt").outcome == "completed")
    }

    @Test func stoppingBeforeTheFilesWereReadIsNoAnswer() async throws {
        let stopped = ToolCallPayload(name: "done", argumentsJSON: #"{"summary":"Stopped. The files were not opened, so the exceptions are not known."}"#)
        let asked = try await run([stopped, Self.read, Self.done], asking: " Show me only the exceptions.")
        #expect(asked.summary == Self.answer)
        let excuse = ToolCallPayload(name: "annotate", argumentsJSON: #"{"point":{"x":500,"y":260},"style":"card","label":"I have not read the files yet. Say continue."}"#)
        let excused = try await run([excuse, stopped, Self.read, Self.done], asking: " Show me only the exceptions.")
        #expect(excused.summary == Self.answer)
        let unasked = try await run([stopped, Self.read, Self.done])
        #expect(unasked.typed.isEmpty)
    }

    @Test func stoppingWithoutFiguresIsFine() async throws {
        let stop = ToolCallPayload(name: "done", argumentsJSON: #"{"summary":"Stopped after 2 steps, limit 50 EUR."}"#)
        #expect(try await run([stop]).outcome == "completed")
    }

    private static let read = ToolCallPayload(name: "type_text", argumentsJSON: #"{"text":"cat inputs/a.txt","submit":true}"#)

    @Test func sayingThatSomethingWasShownIsNotShowingIt() async throws {
        let empty = ToolCallPayload(name: "done", argumentsJSON: #"{"summary":"Showed only the 3 exceptions."}"#)
        let corrected = try await run([Self.read, empty, Self.done])
        #expect(corrected.summary == Self.answer)
        let shown = try await run([Self.read, Self.card, empty])
        #expect(shown.summary?.contains(Self.answer) == true)
    }

    @Test func aQuestionWhetherSomethingIsRightGetsYesOrNo() async throws {
        let verdict = ToolCallPayload(name: "done", argumentsJSON: #"{"summary":"No. \#(Self.answer)"}"#)
        let corrected = try await run([Self.read, Self.done, verdict], asking: " I think INV-1042 is 50 EUR, right?")
        #expect(corrected.summary == "No. \(Self.answer)")
        // It is asked for once; a complete answer does not fail the task.
        let unchanged = try await run([Self.read, Self.done, Self.done], asking: " I think INV-1042 is 50 EUR, right?")
        #expect(unchanged.outcome == "completed")
    }

    /// The window in front as each read finds it: the plan sees the first ones, the check before typing the next.
    private func typing(whenFrontBecomes changed: WindowContextSnapshot, atRead: Int) async throws
        -> (cards: [String], outcome: String?, pauses: Int, typed: [String], summary: String?) {
        let reads = Mutex(0)
        let steady = WindowContextSnapshot(frontmostAppName: "Terminal", frontmostBundleID: "com.apple.Terminal", windowTitle: "zsh",
                                           focusedRole: "AXTextArea", focusedValuePreview: "me@mac ~ %", frontmostPID: 7, windowNumber: 1)
        return try await run([Self.read, Self.read, Self.read, Self.done], context: {
            reads.withLock { $0 += 1; return $0 } == atRead ? changed : steady
        })
    }

    @Test func aWindowThatIsStillOpeningIsLookedAtAgain() async throws {
        let opening = WindowContextSnapshot(frontmostAppName: "Terminal", frontmostBundleID: "com.apple.Terminal", windowTitle: "",
                                            focusedRole: "AXWindow", frontmostPID: 7, windowNumber: 2)
        for read in 1...4 {
            let result = try await typing(whenFrontBecomes: opening, atRead: read)
            #expect(result.outcome == "completed", "read \(read)")
            #expect(result.typed.contains { $0.contains("cat inputs/a.txt") })
        }
    }

    @Test func anotherAppInFrontPausesInsteadOfEndingTheTask() async throws {
        let other = WindowContextSnapshot(frontmostAppName: "Safari", frontmostBundleID: "com.apple.Safari", windowTitle: "News",
                                          focusedRole: "AXWebArea", frontmostPID: 9, windowNumber: 3)
        for read in 3...4 {
            let result = try await typing(whenFrontBecomes: other, atRead: read)
            #expect(result.outcome == "completed", "read \(read)")
        }
        // Noticed before the plan was checked: Zeus is told to bring the right app forward and types nothing until then.
        let early = try await typing(whenFrontBecomes: other, atRead: 2)
        #expect(early.pauses == 1)
        #expect(early.typed.isEmpty)
    }
}
