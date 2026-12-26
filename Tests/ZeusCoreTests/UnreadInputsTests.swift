import Foundation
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

    private func run(_ calls: [ToolCallPayload], windowTitle: String = "zsh", file: String? = nil) async throws
        -> (cards: [String], outcome: String?) {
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
        let session = AgentSession(
            goal: "Check the invoices in \(file.map { inputs.path + "/" + $0 } ?? inputs.path) against the ledger, limit 50 EUR.", config: config,
            planner: ScriptedPlanner(calls: calls), capturer: SyntheticScreenCapture(), inputDriver: DryRunInputDriver(),
            auditLogger: AuditLogger(logURL: dir.appendingPathComponent("audit.jsonl")),
            contextProvider: { _ in
                AccessibilitySnapshot(windowContext: WindowContextSnapshot(
                    frontmostAppName: "Terminal", frontmostBundleID: "com.apple.Terminal", windowTitle: windowTitle,
                    focusedRole: "AXTextArea", focusedValuePreview: "me@mac ~ %"
                ), elements: [])
            },
            ocrProvider: { _, _ in [] }, sessionsDirectory: dir, screenLockChecker: { false }
        )
        async let outcome = session.run(autoDenyConfirmations: true)
        var cards: [String] = []
        for await event in session.events {
            if case let .annotated(annotation) = event { cards.append(annotation.label) }
        }
        _ = await outcome
        return (cards, await session.lastTranscript?.outcome)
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

    @Test func figuresAreReportedOnceTheFilesWereRead() async throws {
        let read = ToolCallPayload(name: "type_text", argumentsJSON: #"{"text":"cat inputs/a.txt","submit":true}"#)
        let result = try await run([read, Self.card, Self.done])
        #expect(result.cards == [Self.answer])
        #expect(result.outcome == "completed")
    }

    @Test func aFileThatIsAlreadyOpenCanBeReadFromTheScreen() async throws {
        #expect(try await run([Self.done], windowTitle: "a.txt \u{2014} Edited", file: "a.txt").outcome == "completed")
    }

    @Test func stoppingWithoutFiguresIsFine() async throws {
        let stop = ToolCallPayload(name: "done", argumentsJSON: #"{"summary":"Stopped after 2 steps, limit 50 EUR."}"#)
        #expect(try await run([stop]).outcome == "completed")
    }
}
