import Foundation
import Testing
@testable import ZeusBrain
import ZeusCore
import ZeusDesktop

private actor TextEditRtfPlanner: VisionPlannerClient {
    enum Mode: Sendable {
        case rtfSiblingThenPlainText
        case rtfWindowTitle
        case rtfMarkupInTargetThenPlainText
        case legitimateRtfTarget
    }

    let model = "mock-textedit-rtf"
    let mode: Mode
    let target: URL
    let rtfSibling: URL
    private(set) var hints: [Int: String?] = [:]

    init(mode: Mode, target: URL, rtfSibling: URL) {
        self.mode = mode
        self.target = target
        self.rtfSibling = rtfSibling
    }

    func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
        hints[request.step] = request.recoveryHint
        switch mode {
        case .rtfSiblingThenPlainText:
            switch request.step {
            case 1:
                try Data(#"{\rtf1\ansi 10}"#.utf8).write(to: rtfSibling)
                return response([ToolCallPayload(name: "type_text", argumentsJSON: #"{"text":"10","submit":false}"#)])
            case 2:
                return response([ToolCallPayload(name: "done", argumentsJSON: #"{"summary":"Saved h12-answer.txt containing 10."}"#)])
            case 3:
                try Data("10".utf8).write(to: target)
                return response([ToolCallPayload(name: "done", argumentsJSON: #"{"summary":"Saved plain text h12-answer.txt containing 10."}"#)])
            default:
                return response([ToolCallPayload(name: "done", argumentsJSON: #"{"summary":"Done."}"#)])
            }
        case .rtfWindowTitle:
            switch request.step {
            case 1:
                return response([ToolCallPayload(name: "type_text", argumentsJSON: #"{"text":"10","submit":false}"#)])
            case 2:
                return response([ToolCallPayload(name: "done", argumentsJSON: #"{"summary":"Done."}"#)])
            default:
                try Data("10".utf8).write(to: target)
                return response([ToolCallPayload(name: "done", argumentsJSON: #"{"summary":"Saved plain text."}"#)])
            }
        case .rtfMarkupInTargetThenPlainText:
            switch request.step {
            case 1:
                try Data(#"{\rtf1\ansi 10}"#.utf8).write(to: target)
                return response([ToolCallPayload(name: "done", argumentsJSON: #"{"summary":"Saved h12-answer.txt."}"#)])
            case 2:
                try Data("10".utf8).write(to: target)
                return response([ToolCallPayload(name: "done", argumentsJSON: #"{"summary":"Saved plain text h12-answer.txt."}"#)])
            default:
                return response([ToolCallPayload(name: "done", argumentsJSON: #"{"summary":"Done."}"#)])
            }
        case .legitimateRtfTarget:
            try Data(#"{\rtf1\ansi hi}"#.utf8).write(to: target)
            return response([ToolCallPayload(name: "done", argumentsJSON: #"{"summary":"Saved notes.rtf."}"#)])
        }
    }

    private func response(_ calls: [ToolCallPayload]) -> PlannerResponse {
        PlannerResponse(toolCalls: calls, assistantText: nil, modelUsed: model, latencyMs: 1)
    }

    func ping() async throws -> PingResult {
        PingResult(ok: true, provider: .deepseek, model: model, latencyMs: 1, message: "OK")
    }
}

struct TextEditPlainTextSaveV2719Tests {
    private func makeConfig(maxSteps: Int = 5) -> ZeusConfig {
        var config = ZeusConfig()
        config.maxSteps = maxSteps
        config.interactionMode = .act
        config.provider = .demo
        config.reviewMode = .never
        config.fastCommandRoutingEnabled = false
        config.selfLearningEnabled = false
        config.useStreamingCommands = false
        config.enableLocalROIGrounder = false
        config.enableVisualActionVerifier = false
        config.decision2Enabled = false
        config.speedProfile = .fastest
        return config
    }

    private func runSession(
        goal: String,
        planner: TextEditRtfPlanner,
        windowTitle: String,
        dir: URL,
        auditName: String
    ) async -> Result<String, Error> {
        let session = AgentSession(
            goal: goal,
            config: makeConfig(),
            planner: planner,
            capturer: SyntheticScreenCapture(),
            inputDriver: DryRunInputDriver(),
            auditLogger: AuditLogger(logURL: dir.appendingPathComponent(auditName)),
            contextProvider: { _ in
                AccessibilitySnapshot(
                    windowContext: WindowContextSnapshot(
                        frontmostAppName: "TextEdit",
                        frontmostBundleID: "com.apple.TextEdit",
                        windowTitle: windowTitle,
                        focusedRole: "AXTextArea"
                    ),
                    elements: []
                )
            },
            ocrProvider: { _, _ in [] },
            sessionsDirectory: dir,
            screenLockChecker: { false }
        )
        return await session.run(autoDenyConfirmations: true)
    }

    @Test func goalOutputFilePathsHandlesNaturalPhrasesAndRejectsInputPaths() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let out = dir.appendingPathComponent("out")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

        let answerPath = out.appendingPathComponent("h12-answer.txt").path
        let summaryPath = out.appendingPathComponent("summary.csv").path
        let notesPath = out.appendingPathComponent("notes.txt").path
        let ledgerPath = out.appendingPathComponent("ledger.csv").path
        let csvOutPath = out.appendingPathComponent("out.csv").path

        let h12Goal = "Using the same duplicate rule as before, create a small text file at \(answerPath) in TextEdit containing exactly: 10. Then stop."
        #expect(AgentSession.goalOutputFilePaths(from: h12Goal) == [answerPath])
        #expect(AgentSession.goalOutputFilePaths(from: "Write the reconciliation summary to \(summaryPath).") == [summaryPath])
        #expect(AgentSession.goalOutputFilePaths(from: "Save plain text as \(notesPath).") == [notesPath])

        #expect(AgentSession.goalOutputFilePaths(from: "Create \(csvOutPath) from \(ledgerPath).") == [csvOutPath])
        #expect(AgentSession.goalOutputFilePaths(from: "Create a summary of \(ledgerPath).").isEmpty)
        #expect(AgentSession.goalOutputFilePaths(from: "Create a summary based on the file \(ledgerPath) in TextEdit.").isEmpty)
        #expect(AgentSession.goalOutputFilePaths(from: "Write a note in the file \(ledgerPath).").isEmpty)
        #expect(AgentSession.goalOutputFilePaths(from: "Create a draft email and attach \(csvOutPath).").isEmpty)

        let inspectAndCreate = "No Terminal. Inspect \(out.path) and create a small text file at \(answerPath) in TextEdit."
        let detectedOutputs = AgentSession.goalOutputFilePaths(from: inspectAndCreate)
        #expect(detectedOutputs == [answerPath])
        #expect(AgentSession.goalInputPaths(from: inspectAndCreate, excluding: detectedOutputs) == [out.path])
    }

    @Test func goalOutputFilePathsPreservesWhitespaceOnlyLineBreaks() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let out = dir.appendingPathComponent("out")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

        let notesPath = out.appendingPathComponent("notes.txt").path
        let answerPath = out.appendingPathComponent("h12-answer.txt").path

        #expect(AgentSession.goalOutputFilePaths(from: "Write to\n  \(notesPath)") == [notesPath])
        #expect(AgentSession.goalOutputFilePaths(from: "Write to\n\"\(notesPath)\"") == [notesPath])
        #expect(AgentSession.goalOutputFilePaths(from: "Write\nfile to \(answerPath) in TextEdit.") == [answerPath])
        #expect(AgentSession.goalOutputFilePaths(from: "Create a small text file\nat \(answerPath)") == [answerPath])
        #expect(AgentSession.goalOutputFilePaths(from: "Create a draft\nGo to \(notesPath)").isEmpty)
    }

    @Test func txtTargetDetectsRtfSiblingAndRejectsPrematureDone() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let out = dir.appendingPathComponent("out")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

        let target = out.appendingPathComponent("h12-answer.txt")
        let rtfSibling = out.appendingPathComponent("h12-answer.txt.rtf")
        let goal = "Using the same duplicate rule as before, create a small text file at \(target.path) in TextEdit containing exactly: 10. Then stop."
        let planner = TextEditRtfPlanner(mode: .rtfSiblingThenPlainText, target: target, rtfSibling: rtfSibling)

        let result = await runSession(
            goal: goal,
            planner: planner,
            windowTitle: "Untitled",
            dir: dir,
            auditName: "audit-sibling.jsonl"
        )
        _ = try result.get()
        let hints = await planner.hints
        #expect(hints.keys.contains(1))
        #expect((hints[1] ?? nil) == nil)
        let step2Hint = try #require(hints[2] ?? nil)
        #expect(step2Hint.contains("Cmd+Shift+T"))
        #expect(step2Hint.contains("Do NOT rename the .rtf file"))
        let step3Hint = try #require(hints[3] ?? nil)
        #expect(step3Hint.contains("Cmd+Shift+T"))
        #expect(step3Hint.contains("Do NOT rename the .rtf file"))
        #expect(try String(contentsOf: target, encoding: .utf8) == "10")
    }

    @Test func txtTargetDetectsRtfWindowTitleWithoutForbidsTerminal() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let out = dir.appendingPathComponent("out")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

        let target = out.appendingPathComponent("h12-answer.txt")
        let rtfSibling = out.appendingPathComponent("h12-answer.txt.rtf")
        let goal = "Create a small text file at \(target.path) in TextEdit containing exactly: 10."
        #expect(!PlannerPrompt.goalForbidsTerminal(goal))
        let planner = TextEditRtfPlanner(mode: .rtfWindowTitle, target: target, rtfSibling: rtfSibling)

        let result = await runSession(
            goal: goal,
            planner: planner,
            windowTitle: "h12-answer.txt.rtf",
            dir: dir,
            auditName: "audit-title.jsonl"
        )
        _ = try result.get()
        let hints = await planner.hints
        #expect(hints.keys.contains(1))
        #expect((hints[1] ?? nil) == nil)
        let step2Hint = try #require(hints[2] ?? nil)
        #expect(step2Hint.contains("h12-answer.txt.rtf"))
        #expect(step2Hint.contains("Cmd+Shift+T"))
        #expect(step2Hint.contains("Do NOT rename the .rtf file"))
    }

    @Test func plainTextFileContainingRtfMarkupIsRejected() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let out = dir.appendingPathComponent("out")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

        let target = out.appendingPathComponent("h12-answer.txt")
        let rtfSibling = out.appendingPathComponent("h12-answer.txt.rtf")
        let goal = "Create a small text file at \(target.path) in TextEdit containing exactly: 10."
        let planner = TextEditRtfPlanner(mode: .rtfMarkupInTargetThenPlainText, target: target, rtfSibling: rtfSibling)

        let result = await runSession(
            goal: goal,
            planner: planner,
            windowTitle: "h12-answer.txt",
            dir: dir,
            auditName: "audit-markup.jsonl"
        )
        _ = try result.get()
        let hints = await planner.hints
        let step2Hint = try #require(hints[2] ?? nil)
        #expect(step2Hint.contains("contains RTF markup instead of plain text"))
        #expect(step2Hint.contains("Cmd+Shift+T"))
        #expect(try String(contentsOf: target, encoding: .utf8) == "10")

        let rtfTarget = out.appendingPathComponent("notes.rtf")
        let rtfPlanner = TextEditRtfPlanner(
            mode: .legitimateRtfTarget,
            target: rtfTarget,
            rtfSibling: out.appendingPathComponent("notes.rtf.txt")
        )
        let rtfResult = await runSession(
            goal: "Create a rich text file at \(rtfTarget.path) in TextEdit.",
            planner: rtfPlanner,
            windowTitle: "notes.rtf",
            dir: dir,
            auditName: "audit-legit-rtf.jsonl"
        )
        let summary = try rtfResult.get()
        #expect(summary == "Saved notes.rtf.")
        let rtfHints = await rtfPlanner.hints
        #expect(rtfHints.count == 1)
        #expect(rtfHints.keys.contains(1))
        #expect((rtfHints[1] ?? nil) == nil)
    }

    @Test func textEditPlainTextPromptHintGating() async throws {
        let sampleFrame = try await SyntheticScreenCapture().capture()
        func render(_ goal: String) -> String {
            PlannerPrompt.frameUserMessage(
                goal: goal,
                step: 1,
                maxSteps: 10,
                geometry: sampleFrame.geometry,
                windowContext: WindowContextSnapshot(),
                elements: [],
                excludedBlackoutApps: 0,
                recentHistory: [],
                steeringDirectives: [],
                correctionFeedback: nil
            )
        }

        let plainTextGoal = "Using the same duplicate rule as before, create a small text file at /tmp/out/h12-answer.txt in TextEdit containing exactly: 10."
        let plainTextPrompt = render(plainTextGoal)
        #expect(plainTextPrompt.contains("[TEXTEDIT PLAIN-TEXT SAVE]"))
        #expect(plainTextPrompt.contains("Cmd+Shift+T"))
        #expect(plainTextPrompt.contains("double-click (x2) the highlighted folder row"))

        let noTerminalPrompt = render("No Terminal. Write /tmp/out/h12-answer.txt in TextEdit.")
        #expect(noTerminalPrompt.contains("[NO-TERMINAL GUI WORKFLOW]"))
        #expect(!noTerminalPrompt.contains("[TEXTEDIT PLAIN-TEXT SAVE]"))

        #expect(!render("Write /tmp/out/h12-answer.txt.").contains("[TEXTEDIT PLAIN-TEXT SAVE]"))
        #expect(!render("Create /tmp/out/notes.rtf in TextEdit.").contains("[TEXTEDIT PLAIN-TEXT SAVE]"))
        #expect(!render("Create a rich text note in TextEdit.").contains("[TEXTEDIT PLAIN-TEXT SAVE]"))
        #expect(render("Open /tmp/notes.rtf in TextEdit and save it as plain text to /tmp/notes.txt").contains("[TEXTEDIT PLAIN-TEXT SAVE]"))
        #expect(render("Create /tmp/h12-answer.txt in TextEdit (do not save as .rtf).").contains("[TEXTEDIT PLAIN-TEXT SAVE]"))
        #expect(render("Use TextEdit to save /tmp/source.rtf as /tmp/result.txt.").contains("[TEXTEDIT PLAIN-TEXT SAVE]"))
        #expect(!render("Use TextEdit to save /tmp/source.txt as /tmp/result.rtf.").contains("[TEXTEDIT PLAIN-TEXT SAVE]"))
    }
}
