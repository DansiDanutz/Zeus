import Foundation
import Testing
@testable import ZeusBrain
import ZeusCore
import ZeusDesktop

struct NoTerminalInputReadV2711Tests {
    @Test func workflowOnlyForRestrictedGoals() {
        func frame(_ goal: String) -> String {
            PlannerPrompt.frameUserMessage(goal: goal, step: 1, maxSteps: 32,
                geometry: DisplayGeometry(logicalWidth: 1000, logicalHeight: 500, imageWidth: 320, imageHeight: 160),
                windowContext: WindowContextSnapshot(frontmostAppName: "TextEdit", frontmostBundleID: "com.apple.TextEdit",
                    windowTitle: "Old window", focusedRole: "AXTextArea"),
                elements: [], excludedBlackoutApps: 0, recentHistory: [], steeringDirectives: [], correctionFeedback: nil)
        }
        let marker = "[NO-TERMINAL GUI WORKFLOW]"
        for goal in ["Do not open Terminal", "DON’T USE THE SHELL", "don't open terminal", "without using Terminal", "no shell"] {
            #expect(PlannerPrompt.goalForbidsTerminal(goal))
            #expect(frame(goal).contains(marker))
        }
        for goal in ["Open Terminal", "Do not use Mail", "no shellfish", "Read notes"] {
            #expect(!PlannerPrompt.goalForbidsTerminal(goal))
            #expect(!frame(goal).contains(marker))
        }
        let noTermFrame = frame("No Terminal. Write out/reconciliation.csv")
        #expect(noTermFrame.contains("Open/activate TextEdit FIRST (open \"TextEdit\")"))
        #expect(noTermFrame.contains("NEVER Cmd+A open unrelated notes/memos or extra files."))
        #expect(!noTermFrame.contains("Cmd+A + Enter opens all files"))
        #expect(!PlannerPrompt.systemPrompt(interactionMode: .act).contains("to open all files inside"))
        #expect(noTermFrame.contains("STOP THE TURN so the folder switches"))
        #expect(noTermFrame.contains("do NOT press Enter unless a Convert dialog actually appears"))
        #expect(noTermFrame.contains("press Cmd+A before pasting"))
        #expect(noTermFrame.contains("trailing newline"))
        #expect(noTermFrame.contains("DOUBLE-CLICK (x2) that highlighted row"))
        #expect(noTermFrame.contains("STOP THE TURN without batching checkbox or filename clicks"))
        #expect(noTermFrame.contains("wait 800ms"))
        #expect(noTermFrame.contains("never press bare Enter on a read-only input document window"))
        #expect(noTermFrame.contains("(prefer AX element #N)"))
        #expect(!noTermFrame.contains(#"@"If no extension is provided, use ".txt".""#))
        #expect(noTermFrame.contains("If no extension is provided"))
        #expect(noTermFrame.contains("NEVER try to remove .txt via TextEdit's title-bar rename popover"))
        #expect(noTermFrame.contains("Use .csv"))
        #expect(noTermFrame.contains("NEVER batch multiple Cmd+W commands in one turn"))
        #expect(AgentSession.effectiveStepLimit(configuredMaxSteps: 20, goal: "No Terminal. Write out/reconciliation.csv and draft email.", hasOutputFiles: true, needsDraft: true) == 50)
        #expect(AgentSession.effectiveStepLimit(configuredMaxSteps: 20, goal: "No Terminal. Write out/reconciliation.csv", hasOutputFiles: true, needsDraft: false) == 40)
        #expect(AgentSession.effectiveStepLimit(configuredMaxSteps: 20, goal: "No Terminal. Draft email.", hasOutputFiles: false, needsDraft: true) == 40)
        #expect(AgentSession.effectiveStepLimit(configuredMaxSteps: 20, goal: "No Terminal. Review notes.", hasOutputFiles: false, needsDraft: false) == 32)
        #expect(PlannerPrompt.streamingSystemPrompt(interactionMode: .act).count < 1_500)
    }

    @Test func inputPaths() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let inputs = dir.appendingPathComponent("inputs")
        let file = inputs.appendingPathComponent("input file.csv")
        let out = dir.appendingPathComponent("out")
        let output = out.appendingPathComponent("reconciliation.csv")
        for folder in [inputs, out] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try Data().write(to: file)
        try Data().write(to: output)
        let goal = """
        Read \(inputs.path)/, "\(file.path)" and `\(inputs.path)`. Save \(output.path) in \(out.path)/.
        Ignore / /Users /tmp \(dir.path)/missing.
        """
        #expect(AgentSession.goalInputPaths(from: goal, excluding: [output.path]) == [inputs.path, file.path])
        #expect(AgentSession.goalInputPaths(from: "No Terminal. Delete \(file.path)", excluding: []) == [])
        #expect(AgentSession.goalInputPaths(from: "No Terminal. Move \(file.path) to \(out.path)", excluding: []) == [])
        #expect(AgentSession.goalInputPaths(from: "No Terminal. Read \(inputs.path) and delete \(file.path)", excluding: []) == [inputs.path])
        #expect(AgentSession.goalInputPaths(from: "No Terminal. Reconcile v2.7.11 invoices in \(inputs.path)", excluding: []) == [inputs.path])
    }

    @Test func noTerminalPreservesEvictedTextEditContentInEarlierActions() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        var config = ZeusConfig()
        config.maxSteps = 6
        config.interactionMode = .act
        config.provider = .demo
        config.reviewMode = .never
        config.fastCommandRoutingEnabled = false
        config.selfLearningEnabled = false
        config.useStreamingCommands = false
        config.deepSeekFastMode = true
        config.enableLocalROIGrounder = false
        config.enableVisualActionVerifier = false
        config.decision2Enabled = false
        config.speedProfile = .fastest
        let planner = EvictedTextEditPlanner()
        let session = AgentSession(goal: "No Terminal. Review the open invoices in TextEdit.", config: config,
            planner: planner, capturer: SyntheticScreenCapture(), inputDriver: DryRunInputDriver(),
            auditLogger: AuditLogger(logURL: dir.appendingPathComponent("audit.jsonl")),
            contextProvider: { _ in
                AccessibilitySnapshot(windowContext: WindowContextSnapshot(
                    frontmostAppName: "TextEdit", frontmostBundleID: "com.apple.TextEdit",
                    windowTitle: "INV-1042.txt",
                    focusedRole: "AXTextArea",
                    focusedValuePreview: "Invoice number: INV-1042 Total due: 1240.00"),
                    elements: [])
            }, ocrProvider: { _, _ in [] }, sessionsDirectory: dir, screenLockChecker: { false })
        _ = try await session.run(autoDenyConfirmations: true).get()
        let lastEarlier = await planner.lastEarlierActions
        #expect(lastEarlier.contains { $0.contains("Step 1") && $0.contains("INV-1042.txt") && $0.contains("1240.00") && $0.contains("Note 1") })
    }

    // H08 v2.7.10-001 (B0FF5CED): stale windows supplied the CSV and draft.
    @Test(arguments: ["stale", "open", "reference", "missing", "modified", "mailOpen", "finderOpen", "leadingNewline", "missingTrailingNewline"])
    func completion(scenario: String) async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let inputs = dir.appendingPathComponent("inputs")
        let output = dir.appendingPathComponent("out/reconciliation.csv")
        try FileManager.default.createDirectory(at: inputs, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
        let goal = "No Terminal. Read \(inputs.path)/. Write \(output.path). Create a draft email in Mail."
        var config = ZeusConfig()
        config.maxSteps = 6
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
        let planner = InputPlanner(scenario, output)
        let session = AgentSession(goal: goal, config: config, planner: planner,
            capturer: SyntheticScreenCapture(), inputDriver: DryRunInputDriver(),
            auditLogger: AuditLogger(logURL: dir.appendingPathComponent("audit.jsonl")),
            contextProvider: { _ in
                let mail = scenario == "mailOpen" || scenario == "missing" || FileManager.default.fileExists(atPath: output.path)
                return AccessibilitySnapshot(windowContext: WindowContextSnapshot(
                    frontmostAppName: mail ? "Mail" : (scenario == "finderOpen" ? "Finder" : "TextEdit"),
                    windowTitle: "Old window", focusedRole: "AXTextArea"), elements: [])
            }, ocrProvider: { _, _ in [] }, sessionsDirectory: dir, screenLockChecker: { false })
        let result = await session.run(autoDenyConfirmations: true)
        let transcript = try #require(await session.lastTranscript)
        if scenario == "open" || scenario == "reference" {
            _ = try result.get()
            #expect(transcript.outcome == "completed")
            #expect(!transcript.steps.contains { $0.verdict == "rejected" })
        } else {
            #expect(transcript.outcome == "stopped")
            #expect(transcript.steps.contains { $0.verdict == "rejected" })
            let hint = await planner.hint
            #expect(hint.contains("VERIFICATION FAILED"))
            if scenario == "missing" {
                #expect(hint.contains("Cmd+S → Cmd+Shift+G"))
                #expect(!hint.contains("cd "))
            } else if scenario == "leadingNewline" {
                #expect(hint.contains("starts with a leading blank line"))
                #expect(hint.contains("Cmd+A"))
                #expect(hint.contains("re-attach"))
                #expect(!hint.contains("cd "))
            } else if scenario == "missingTrailingNewline" {
                #expect(hint.contains("missing a final trailing newline"))
                #expect(hint.contains("Cmd+Down"))
                #expect(hint.contains("re-attach"))
                #expect(!hint.contains("cd "))
            } else {
                #expect(hint.contains(inputs.path))
                #expect(hint.contains("never opened or read"))
            }
        }
    }

    @Test func wrongExtensionGuardAndMidSessionRecoveryHint() async throws {
        // Case 1: Pre-existing stale .csv.txt stays quiet on step 1, updated .csv.txt triggers mid-session hint
        // and rejects premature done, then valid .csv clears the hint.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let outDir = dir.appendingPathComponent("out")
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        let csv = outDir.appendingPathComponent("reconciliation.csv")
        let badCSV = outDir.appendingPathComponent("reconciliation.csv.txt")
        try Data("stale".utf8).write(to: badCSV)

        var config = ZeusConfig()
        config.maxSteps = 6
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

        let goal = "No Terminal. Write \(csv.path)."
        let planner = WrongExtensionPlanner(csv: csv, badCSV: badCSV, mode: .disk)
        let session = AgentSession(
            goal: goal, config: config, planner: planner,
            capturer: SyntheticScreenCapture(), inputDriver: DryRunInputDriver(),
            auditLogger: AuditLogger(logURL: dir.appendingPathComponent("audit.jsonl")),
            contextProvider: { _ in
                AccessibilitySnapshot(windowContext: WindowContextSnapshot(
                    frontmostAppName: "TextEdit", frontmostBundleID: "com.apple.TextEdit",
                    windowTitle: "Untitled", focusedRole: "AXTextArea"), elements: [])
            },
            ocrProvider: { _, _ in [] }, sessionsDirectory: dir, screenLockChecker: { false }
        )
        let result = await session.run(autoDenyConfirmations: true)
        _ = try result.get()
        let hints = await planner.hints
        #expect(hints[1] == nil)
        let step2Hint = try #require(hints[2])
        #expect(step2Hint.contains("reconciliation.csv.txt"))
        #expect(step2Hint.contains("Finder"))
        #expect(step2Hint.contains("Use .csv"))
        #expect(step2Hint.contains("Do NOT try to remove .txt via TextEdit's title-bar rename popover"))
        let step4Hint = try #require(hints[4])
        #expect(step4Hint.contains("reconciliation.csv.txt"))
        #expect(hints[5] == nil)

        // Case 2: TextEdit window title ending in .csv.txt after paste/save triggers Save As guidance
        // even before any file exists in out/.
        try FileManager.default.removeItem(at: badCSV)
        let titlePlanner = WrongExtensionPlanner(csv: csv, badCSV: badCSV, mode: .titleOnly)
        let titleSession = AgentSession(
            goal: goal, config: config, planner: titlePlanner,
            capturer: SyntheticScreenCapture(), inputDriver: DryRunInputDriver(),
            auditLogger: AuditLogger(logURL: dir.appendingPathComponent("audit-title.jsonl")),
            contextProvider: { _ in
                AccessibilitySnapshot(windowContext: WindowContextSnapshot(
                    frontmostAppName: "TextEdit", frontmostBundleID: "com.apple.TextEdit",
                    windowTitle: "reconciliation.csv.txt", focusedRole: "AXTextArea"), elements: [])
            },
            ocrProvider: { _, _ in [] }, sessionsDirectory: dir, screenLockChecker: { false }
        )
        _ = await titleSession.run(autoDenyConfirmations: true)
        let titleHints = await titlePlanner.hints
        let afterPasteHint = try #require(titleHints[2])
        #expect(afterPasteHint.contains("Cmd+Opt+Shift+S"))
        #expect(afterPasteHint.contains("reconciliation.csv.txt"))

        // Case 3: Unchanged stale .csv.txt must NOT be recommended for rename even on done rejection.
        try? FileManager.default.removeItem(at: csv)
        try Data("stale-prior-run".utf8).write(to: badCSV)
        let stalePlanner = WrongExtensionPlanner(csv: csv, badCSV: badCSV, mode: .staleDone)
        let staleSession = AgentSession(
            goal: goal, config: config, planner: stalePlanner,
            capturer: SyntheticScreenCapture(), inputDriver: DryRunInputDriver(),
            auditLogger: AuditLogger(logURL: dir.appendingPathComponent("audit-stale.jsonl")),
            contextProvider: { _ in
                AccessibilitySnapshot(windowContext: WindowContextSnapshot(
                    frontmostAppName: "TextEdit", frontmostBundleID: "com.apple.TextEdit",
                    windowTitle: "Untitled", focusedRole: "AXTextArea"), elements: [])
            },
            ocrProvider: { _, _ in [] }, sessionsDirectory: dir, screenLockChecker: { false }
        )
        _ = await staleSession.run(autoDenyConfirmations: true)
        let staleHints = await stalePlanner.hints
        #expect(staleHints[1] == nil)
        let staleRejection = try #require(staleHints[2])
        #expect(staleRejection.contains("Missing, empty or unchanged output"))
        #expect(!staleRejection.contains("Open Finder"))
        #expect(!staleRejection.contains("reconciliation.csv.txt"))

        // Case 4: Newly saved rich-text .csv.rtf sibling instructs Plain Text conversion, never Finder rename.
        try FileManager.default.removeItem(at: badCSV)
        let rtfCSV = outDir.appendingPathComponent("reconciliation.csv.rtf")
        let rtfPlanner = WrongExtensionPlanner(csv: csv, badCSV: rtfCSV, mode: .disk)
        let rtfSession = AgentSession(
            goal: goal, config: config, planner: rtfPlanner,
            capturer: SyntheticScreenCapture(), inputDriver: DryRunInputDriver(),
            auditLogger: AuditLogger(logURL: dir.appendingPathComponent("audit-rtf.jsonl")),
            contextProvider: { _ in
                AccessibilitySnapshot(windowContext: WindowContextSnapshot(
                    frontmostAppName: "TextEdit", frontmostBundleID: "com.apple.TextEdit",
                    windowTitle: "Untitled", focusedRole: "AXTextArea"), elements: [])
            },
            ocrProvider: { _, _ in [] }, sessionsDirectory: dir, screenLockChecker: { false }
        )
        _ = try await rtfSession.run(autoDenyConfirmations: true).get()
        let rtfHints = await rtfPlanner.hints
        let rtfStep2 = try #require(rtfHints[2])
        #expect(rtfStep2.contains("Cmd+Shift+T"))
        #expect(rtfStep2.contains("Do NOT rename the .rtf file"))
        #expect(!rtfStep2.contains("Open Finder"))
        let rtfRejection = try #require(rtfHints[3])
        #expect(rtfRejection.contains("Cmd+Shift+T"))
        #expect(rtfRejection.contains("Do NOT rename the .rtf file"))
        #expect(!rtfRejection.contains("Open Finder"))
    }

    @Test(arguments: ["utf8", "utf16le"])
    func csvMissingTrailingNewlineProactiveRecoveryHint(encoding: String) async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let outDir = dir.appendingPathComponent("out")
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        let csv = outDir.appendingPathComponent("reconciliation.csv")

        var config = ZeusConfig()
        config.maxSteps = 5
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

        let planner = TrailingNewlinePlanner(csv: csv, encoding: encoding)
        let session = AgentSession(
            goal: "No Terminal. Write \(csv.path).", config: config, planner: planner,
            capturer: SyntheticScreenCapture(), inputDriver: DryRunInputDriver(),
            auditLogger: AuditLogger(logURL: dir.appendingPathComponent("audit.jsonl")),
            contextProvider: { _ in
                AccessibilitySnapshot(windowContext: WindowContextSnapshot(
                    frontmostAppName: "TextEdit", frontmostBundleID: "com.apple.TextEdit",
                    windowTitle: "reconciliation.csv", focusedRole: "AXTextArea"), elements: [])
            },
            ocrProvider: { _, _ in [] }, sessionsDirectory: dir, screenLockChecker: { false }
        )
        _ = try await session.run(autoDenyConfirmations: true).get()
        let hints = await planner.hints
        #expect(hints[1] == nil)
        let step2Hint = try #require(hints[2])
        #expect(step2Hint.contains("missing a final trailing newline"))
        #expect(step2Hint.contains("Cmd+Down"))
        #expect(hints[3] == nil)
    }
}

private actor TrailingNewlinePlanner: VisionPlannerClient {
    let csv: URL
    let encoding: String
    private(set) var hints: [Int: String] = [:]

    init(csv: URL, encoding: String) {
        self.csv = csv
        self.encoding = encoding
    }

    func ping() async throws -> PingResult { throw CancellationError() }

    private func encoded(_ text: String) -> Data {
        if encoding == "utf16le" {
            return Data([0xFF, 0xFE]) + (text.data(using: .utf16LittleEndian) ?? Data())
        }
        return Data(text.utf8)
    }

    func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
        if let hint = request.recoveryHint {
            hints[request.step] = hint
        }
        let call: ToolCallPayload
        switch request.step {
        case 1:
            try encoded("id,status\n1,MATCHED").write(to: csv)
            call = ToolCallPayload(name: "hotkey", argumentsJSON: #"{"keys":["cmd","s"]}"#)
        case 2:
            try encoded("id,status\n1,MATCHED\n").write(to: csv)
            call = ToolCallPayload(name: "wait", argumentsJSON: #"{"seconds":0.1}"#)
        default:
            call = ToolCallPayload(name: "done", argumentsJSON: #"{"summary":"Saved CSV."}"#)
        }
        return PlannerResponse(toolCalls: [call], assistantText: nil, modelUsed: "deepseek-chat", latencyMs: 1)
    }
}

private actor WrongExtensionPlanner: VisionPlannerClient {
    enum Mode { case disk, titleOnly, staleDone }
    let csv: URL
    let badCSV: URL
    let mode: Mode
    private(set) var hints: [Int: String] = [:]

    init(csv: URL, badCSV: URL, mode: Mode) {
        self.csv = csv
        self.badCSV = badCSV
        self.mode = mode
    }

    func ping() async throws -> PingResult { throw CancellationError() }

    func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
        if let hint = request.recoveryHint {
            hints[request.step] = hint
        }
        let call: ToolCallPayload
        switch mode {
        case .disk:
            switch request.step {
            case 1:
                try Data("id,status\n1,MATCHED\n".utf8).write(to: badCSV)
                call = ToolCallPayload(name: "hotkey", argumentsJSON: #"{"keys":["cmd","s"]}"#)
            case 2:
                call = ToolCallPayload(name: "done", argumentsJSON: #"{"summary":"Saved CSV."}"#)
            case 3:
                call = ToolCallPayload(name: "wait", argumentsJSON: #"{"seconds":0.1}"#)
            case 4:
                try Data("id,status\n1,MATCHED\n".utf8).write(to: csv)
                call = ToolCallPayload(name: "wait", argumentsJSON: #"{"seconds":0.1}"#)
            default:
                call = ToolCallPayload(name: "done", argumentsJSON: #"{"summary":"Saved CSV."}"#)
            }
        case .titleOnly:
            switch request.step {
            case 1:
                call = ToolCallPayload(name: "paste", argumentsJSON: #"{"text":"id,status\n1,MATCHED"}"#)
            default:
                call = ToolCallPayload(name: "done", argumentsJSON: #"{"summary":"Saved CSV."}"#)
            }
        case .staleDone:
            call = ToolCallPayload(name: "done", argumentsJSON: #"{"summary":"Saved CSV."}"#)
        }
        return PlannerResponse(toolCalls: [call], assistantText: nil, modelUsed: "deepseek-chat", latencyMs: 1)
    }
}

private actor InputPlanner: VisionPlannerClient {
    let scenario: String
    let output: URL
    private(set) var hint = ""

    init(_ scenario: String, _ output: URL) {
        self.scenario = scenario
        self.output = output
    }

    func ping() async throws -> PingResult { throw CancellationError() }

    func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
        if let recovery = request.recoveryHint { hint = recovery }
        let call: ToolCallPayload
        switch request.step {
        case 1:
            switch scenario {
            case "open", "mailOpen", "finderOpen", "leadingNewline", "missingTrailingNewline":
                call = ToolCallPayload(name: "hotkey", argumentsJSON: #"{"keys":["cmd","o"]}"#)
            case "modified":
                call = ToolCallPayload(name: "hotkey", argumentsJSON: #"{"keys":["cmd","shift","o"]}"#)
            case "reference":
                let run = output.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent
                call = ToolCallPayload(name: "type_text", argumentsJSON: #"{"text":"\#(run)/inputs"}"#)
            default:
                call = ToolCallPayload(name: "type_text", argumentsJSON: #"{"text":"id,status"}"#)
            }
        case 2:
            if scenario == "leadingNewline" {
                try Data("\nid,status\n1,MATCHED\n".utf8).write(to: output)
            } else if scenario == "missingTrailingNewline" {
                try Data("id,status\n1,MATCHED".utf8).write(to: output)
            } else if scenario != "missing" {
                try Data("id,status\n1,MATCHED\n".utf8).write(to: output)
            }
            call = ToolCallPayload(name: "open_app", argumentsJSON: #"{"name":"Mail"}"#)
        case 3:
            call = ToolCallPayload(name: "hotkey", argumentsJSON: #"{"keys":["cmd","n"]}"#)
        default:
            call = ToolCallPayload(name: "done", argumentsJSON: #"{"summary":"CSV written and draft created."}"#)
        }
        return PlannerResponse(toolCalls: [call], assistantText: nil, modelUsed: "deepseek-chat", latencyMs: 1)
    }
}

private actor EvictedTextEditPlanner: VisionPlannerClient {
    private(set) var lastEarlierActions: [String] = []
    func ping() async throws -> PingResult { throw CancellationError() }

    func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
        lastEarlierActions = request.earlierSessionActions
        let call = request.step < 5
            ? ToolCallPayload(name: "type_text", argumentsJSON: #"{"text":"Note \#(request.step)"}"#)
            : ToolCallPayload(name: "done", argumentsJSON: #"{"summary":"Reviewed open invoices."}"#)
        return PlannerResponse(toolCalls: [call], assistantText: nil, modelUsed: "deepseek-chat", latencyMs: 1)
    }
}
