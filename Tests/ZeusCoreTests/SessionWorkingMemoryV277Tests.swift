import Foundation
import os
import Testing
import ZeusBrain
import ZeusCore
import ZeusDesktop

private let csv = """
cat > out/reconciliation.csv <<'EOF'
id,status
1,missing
2,matched
3,duplicate
4,matched
5,missing
EOF
"""

private actor MemoryPlanner: VisionPlannerClient {
    private(set) var requests: [PlannerRequest] = []
    let writes: [Int: String]
    let explanatoryReply: String?
    init(_ writes: [Int: String], explanatoryReply: String? = nil) {
        self.writes = writes
        self.explanatoryReply = explanatoryReply
    }

    func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
        requests.append(request)
        let call: ToolCallPayload
        let reply: String?
        if let text = writes[request.step] {
            let data = try JSONEncoder().encode(["text": text])
            call = ToolCallPayload(name: "type_text", argumentsJSON: String(decoding: data, as: UTF8.self))
            reply = explanatoryReply ?? (request.deepSeekFastMode ? "type \(text)" : nil)
        } else if request.step == request.maxSteps {
            call = ToolCallPayload(name: "done", argumentsJSON: #"{"summary":"Finished"}"#)
            reply = "done"
        } else {
            call = ToolCallPayload(name: "move", argumentsJSON: #"{"target":{"point":{"x":\#(request.step * 50),"y":200}}}"#)
            reply = "move \(request.step * 50) 200"
        }
        return PlannerResponse(toolCalls: [call], assistantText: reply, modelUsed: "deepseek-chat", latencyMs: 1)
    }

    func ping() async throws -> PingResult { throw CancellationError() }
}

struct SessionWorkingMemoryV277Tests {
    private func run(_ writes: [Int: String], steps: Int = 8, fast: Bool = true, secure: Bool = false, explanatoryReply: String? = nil) async -> [PlannerRequest] {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        var config = ZeusConfig()
        config.interactionMode = .act
        config.reviewMode = .safe
        config.provider = .deepseek
        config.decision2Enabled = false
        config.fastCommandRoutingEnabled = false
        config.selfLearningEnabled = false
        config.preferBackgroundAXClicks = false
        config.deepSeekFastMode = fast
        config.useStreamingCommands = fast
        config.maxSteps = steps
        config.speedProfile = .fastest
        let planner = MemoryPlanner(writes, explanatoryReply: explanatoryReply)
        let session = AgentSession(goal: "Fill the field and move the pointer", config: config, planner: planner,
            capturer: SyntheticScreenCapture(), inputDriver: DryRunInputDriver(),
            auditLogger: AuditLogger(logURL: dir.appendingPathComponent("audit.jsonl")),
            contextProvider: { _ in
                AccessibilitySnapshot(windowContext: WindowContextSnapshot(frontmostAppName: "Editor",
                    focusedRole: secure ? "AXSecureTextField" : "AXTextArea"), elements: [])
            }, sessionsDirectory: dir, confirmationHandler: { _ in true }, screenLockChecker: { false })
        _ = await session.run()
        return await planner.requests
    }

    @Test func evictedWrite() async throws {
        let frames = await run([4: csv])
        try #require(frames.count == 8)
        #expect(frames.map { $0.priorTurns.count } == [0, 1, 2, 3, 3, 3, 3, 3])
        #expect(frames.prefix(4).allSatisfy { $0.earlierSessionActions.isEmpty })
        #expect(!frames[6].earlierSessionActions.joined().contains(csv))
        #expect(frames[7].earlierSessionActions.joined().contains(csv))
        #expect(frames[7].formattedUserText().contains("[EARLIER SESSION ACTIONS (YOUR OWN COMPLETED COMMANDS FROM EARLIER STEPS)]"))
        #expect(frames[7].formattedUserText().contains(csv))
    }

    @Test func privateInputAndInlineSecrets() async throws {
        let secure = await run([1: String(repeating: "violetMarker921 ", count: 10)], steps: 2, secure: true)
        let inline = await run([1: "Bearer sk-secret-12345"], steps: 5)
        try #require(secure.count == 2 && inline.count == 5)
        #expect(secure[1].priorTurns.isEmpty && secure[1].earlierSessionActions.isEmpty)
        for frame in secure + inline {
            let text = frame.earlierSessionActions.joined() + frame.formattedUserText()
            #expect(!text.contains("violetMarker921"))
            #expect(!text.contains("sk-secret-12345"))
        }
        #expect(inline[4].earlierSessionActions.joined().contains("[REDACTED]"))
    }

    @Test func boundedNewestFirst() async throws {
        let writes = Dictionary(uniqueKeysWithValues: (1...9).map {
            ($0, "write-\($0) " + String(repeating: "row,", count: 250))
        })
        let frames = await run(writes, steps: 10)
        try #require(frames.count == 10)
        #expect(frames.allSatisfy { $0.earlierSessionActions.joined().count <= 2400 })
        let digest = frames[9].earlierSessionActions
        #expect(digest.last?.contains("write-6") == true)
        #expect(digest.first?.hasSuffix("…") == true)
    }

    @Test func fallbackRetainsLongWrites() async throws {
        let write = "echo " + String(repeating: "value,", count: 25) + "\n" + csv
        let frames = await run([1: write], steps: 2, fast: false)
        try #require(frames.count == 2)
        #expect(frames[1].earlierSessionActions.joined().contains(write))
    }

    @Test func digestPrefersExecutedCommandsOverExplanatoryProse() async throws {
        let frames = await run([4: csv], steps: 8, fast: true, explanatoryReply: "I will create the reconciliation file.")
        try #require(frames.count == 8)
        let digest = frames[7].earlierSessionActions.joined()
        #expect(digest.contains(csv))
        #expect(!digest.contains("I will create the reconciliation file."))
    }

    @Test func localRecovery() {
        let hint = PlannerPrompt.zoomBlockedHint(reason: "duplicate")
        #expect(hint.contains("open_app") && hint.contains("Terminal"))
        #expect(hint.contains("never call `ask_user` for local files or output you already created"))
        #expect(PlannerPrompt.systemPrompt(interactionMode: .act).contains("Never call `ask_user` for contents of local files"))
    }
}

private enum FocusScenario: CaseIterable, Sendable {
    case sheet, firstAction, crossApp, missingBundle, destructive, confirmed
}

private actor SheetPlanner: VisionPlannerClient {
    let scenario: FocusScenario
    let driver: DryRunInputDriver
    nonisolated let reads = OSAllocatedUnfairLock(initialState: Int?.none)
    private(set) var requests: [PlannerRequest] = []

    init(_ scenario: FocusScenario, driver: DryRunInputDriver) {
        self.scenario = scenario
        self.driver = driver
    }

    nonisolated func snapshot() -> AccessibilitySnapshot {
        // After planning, the hotkey has one preflight read. Typing has a safety
        // read, a preflight read and finally the dispatch read where focus shifts.
        let shifted = reads.withLock { count in
            guard let n = count else { return false }
            count = n + 1
            return n + 1 >= (scenario == .firstAction ? 3 : 4)
        }
        let otherApp = shifted && scenario == .crossApp
        let bundle = otherApp ? "net.whatsapp.WhatsApp" : "com.apple.mail"
        let title = scenario == .destructive ? "Delete Permanently?" : "Go to the folder"
        let context = WindowContextSnapshot(
            frontmostAppName: otherApp ? "WhatsApp" : "Mail",
            frontmostBundleID: shifted && scenario == .missingBundle ? "" : bundle,
            windowTitle: shifted ? title : "Open", focusedRole: shifted ? "AXComboBox" : "AXOutline",
            windowNumber: shifted ? 102 : 101
        )
        return AccessibilitySnapshot(windowContext: context, elements: [])
    }

    func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
        requests.append(request)
        var calls: [ToolCallPayload] = []
        if request.step == 1 {
            reads.withLock { $0 = 0 }
            if scenario != .firstAction {
                calls.append(ToolCallPayload(name: "hotkey", argumentsJSON: #"{"keys":["cmd","shift","g"]}"#))
            }
        } else if request.step == 2 {
            let operations = await driver.recordedOperations
            guard scenario == .sheet else {
                // Nothing was typed into the window that came up, and the new plan is made while looking at it.
                #expect(operations == (scenario == .firstAction ? [] : ["hotkey(cmd+shift+g)"]))
                #expect(request.windowContext.windowNumber == 102)
                return PlannerResponse(toolCalls: [ToolCallPayload(name: "done", argumentsJSON: #"{"summary":"Finished"}"#)],
                                       assistantText: nil, modelUsed: "deepseek-chat", latencyMs: 1)
            }
            #expect(operations == ["hotkey(cmd+shift+g)"])
            #expect(request.history.contains { $0.contains("Deferred remaining queued") })
            #expect(request.formattedUserText().contains("Deferred remaining queued"))
            #expect(request.windowContext.windowNumber == 102)
            #expect(request.priorTurns.isEmpty && request.earlierSessionActions.isEmpty)
        }
        if request.step <= 2 {
            let args = scenario == .firstAction ? #"{"text":"hello"}"# : #"{"text":"/tmp/out/reconciliation.csv","submit":true}"#
            calls.append(ToolCallPayload(name: "type_text", argumentsJSON: args))
        } else {
            calls.append(ToolCallPayload(name: "done", argumentsJSON: #"{"summary":"Finished"}"#))
        }
        return PlannerResponse(toolCalls: calls, assistantText: nil, modelUsed: "deepseek-chat", latencyMs: 1)
    }

    func ping() async throws -> PingResult { throw CancellationError() }
}

extension SessionWorkingMemoryV277Tests {
    @Test(arguments: FocusScenario.allCases)
    fileprivate func focusShift(_ scenario: FocusScenario) async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let audit = dir.appendingPathComponent("audit.jsonl")
        var config = ZeusConfig()
        config.interactionMode = .act
        config.reviewMode = scenario == .confirmed ? .always : .safe
        config.provider = .deepseek
        config.decision2Enabled = false
        config.fastCommandRoutingEnabled = false
        config.selfLearningEnabled = false
        config.preferBackgroundAXClicks = false
        config.includeAccessibilityContext = true
        config.deepSeekFastMode = true
        config.useStreamingCommands = false
        config.maxSteps = 3
        config.speedProfile = .fastest
        let driver = DryRunInputDriver()
        let planner = SheetPlanner(scenario, driver: driver)
        let confirmations = OSAllocatedUnfairLock(initialState: 0)
        let session = AgentSession(goal: "Fill the file chooser", config: config, planner: planner,
            capturer: SyntheticScreenCapture(), inputDriver: driver, auditLogger: AuditLogger(logURL: audit),
            contextProvider: { _ in planner.snapshot() }, sessionsDirectory: dir,
            confirmationHandler: { _ in confirmations.withLock { $0 += 1 }; return true },
            screenLockChecker: { false })
        async let running = session.run()
        var pauses = 0
        for await event in session.events {
            if case .paused = event { pauses += 1; await session.resume() }
        }
        let result = await running
        #expect(pauses == (scenario == .crossApp ? 1 : 0))
        let operations = await driver.recordedOperations
        let steps = await planner.requests.map(\.step)
        let looksAgain = scenario == .firstAction || scenario == .crossApp
        #expect(steps == (scenario == .sheet ? [1, 2, 3] : looksAgain ? [1, 2] : [1]))
        if scenario == .sheet {
            _ = try result.get()
            #expect(operations == ["hotkey(cmd+shift+g)", "type(/tmp/out/reconciliation.csv, submit:true)"])
            let log = try String(contentsOf: audit, encoding: .utf8)
            #expect(log.contains("Mid-batch same-app focus shift in Mail"))
            #expect(log.contains("deferred"))
        } else if looksAgain {
            _ = try result.get()
            #expect(operations == (scenario == .firstAction ? [] : ["hotkey(cmd+shift+g)"]))
        } else {
            guard case let .failure(error) = result, case let AgentSessionError.blocked(reason) = error else {
                Issue.record("Expected blocked focus shift, got \(result)")
                return
            }
            #expect(reason == "Focus changed before input.")
            #expect(operations == ["hotkey(cmd+shift+g)"])
            if scenario == .confirmed { #expect(confirmations.withLock { $0 } == 2) }
        }
    }
}
