import Foundation
import Testing
import os
@testable import ZeusBrain
import ZeusCore
import ZeusDesktop
@testable import ZeusMCP

private actor SecurePlanner: VisionPlannerClient {
    let name: String
    private(set) var requests: [PlannerRequest] = []

    init(_ name: String) { self.name = name }

    func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
        requests.append(request)
        let first = requests.count == 1
        let call = first
            ? ToolCallPayload(name: name, argumentsJSON: #"{"text":"violetMarker921"}"#)
            : ToolCallPayload(name: "done", argumentsJSON: #"{"summary":"Finished"}"#)
        return PlannerResponse(toolCalls: [call], assistantText: first ? "violetMarker921" : "Finished",
                               modelUsed: "deepseek-chat", latencyMs: 1)
    }

    func ping() async throws -> PingResult { throw CancellationError() }
}

struct AuditV2510Tests {
    private let terminal = WindowContextSnapshot(frontmostBundleID: "com.apple.Terminal")

    @Test(arguments: ["paste", "type_text"])
    func privateActionsStayOutOfRecordsAndPlannerReplay(_ name: String) async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("audit.jsonl")
        var config = ZeusConfig()
        config.interactionMode = .act
        config.reviewMode = .safe
        config.provider = .deepseek
        config.decision2Enabled = false
        config.fastCommandRoutingEnabled = false
        config.selfLearningEnabled = false
        config.deepSeekFastMode = true
        config.useStreamingCommands = true
        config.maxSteps = 2
        let planner = SecurePlanner(name)
        let driver = DryRunInputDriver()
        let prompts = OSAllocatedUnfairLock(initialState: [String]())
        let approve: MCPServer.TaskConfirmation = { reason in
            prompts.withLock { $0.append(reason) }
            return true
        }
        let session = AgentSession(goal: "Fill the field", config: config, planner: planner,
            capturer: SyntheticScreenCapture(), inputDriver: driver, auditLogger: AuditLogger(logURL: url),
            contextProvider: { _ in
                AccessibilitySnapshot(windowContext: WindowContextSnapshot(focusedRole: "AXSecureTextField"), elements: [])
            }, sessionsDirectory: dir, confirmationHandler: name == "paste" ? approve : nil,
            screenLockChecker: { false })
        let events = Task {
            var summaries = [String]()
            for await event in session.events {
                switch event {
                case let .awaitingConfirmation(_, action, reason, _, _):
                    summaries.append(action.summary + reason)
                    await session.resolveConfirmation(.allowOnce)
                case let .planned(_, action, _), let .executing(_, action):
                    summaries.append(action.summary)
                default: break
                }
            }
            return summaries
        }
        _ = try await session.run().get()
        let reports = await events.value
        if name == "paste" {
            let reasons = prompts.withLock { $0 }
            #expect(reasons.count == 1)
            #expect(reasons.joined().contains("REDACTED_SECRET"))
            #expect(!reasons.joined().contains("violetMarker921"))
        }
        let calls = await planner.requests
        let last = try #require(calls.last)
        #expect(calls.count == 2)
        #expect(await driver.recordedOperations.contains { $0.contains("violetMarker921") })
        let audit = try String(contentsOf: url, encoding: .utf8)
        let transcript = try #require(await session.lastTranscript)
        let recorded = [audit, transcript.steps.map(\.actionSummary).joined(), last.history.joined(),
                        last.priorTurns.map(\.assistantText).joined(), reports.joined()]
        for value in recorded { #expect(!value.contains("violetMarker921")) }
        #expect(audit.contains("REDACTED_SECRET"))
    }

    @Test func remoteDryRunNeverTouchesTheDriver() async {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let driver = DryRunInputDriver()
        let remote = RemoteDesktopInputDriver(driver: driver, reviewMode: .dryRun,
                                               auditLogger: AuditLogger(logURL: dir.appendingPathComponent("audit")))
        for kind in [RemoteInputEvent.Kind.move, .click, .doubleClick, .rightClick, .down, .up, .scroll, .type, .key] {
            let event = RemoteInputEvent(kind: kind, x: 0.5, y: 0.5, text: "example", key: "return", deltaY: 2)
            #expect(await remote.handle(event) == false)
        }
        #expect(await driver.recordedOperations.isEmpty)
    }

    @Test func dryRunRemoteMoveIsPreviewOnly() {
        let decision = RemoteDesktopInputDriver.evaluateSafety(
            event: RemoteInputEvent(kind: .move, x: 0.5, y: 0.5), point: .zero,
            context: WindowContextSnapshot(), interactionMode: .act, reviewMode: .dryRun,
            allowDestructiveInNeverMode: true)
        #expect(!decision.shouldExecute)
        guard case .dryRunPreview = decision.verdict else { Issue.record("Expected a preview"); return }
    }

    @Test(arguments: ["unlink draft", "shred draft", "echo replacement >draft", ": > draft",
                      "python3 -c 'print(1)'", "osascript -e 'return 1'", "node --eval '1'", "ruby -e 'puts 1'"])
    func shellRisksRequireReview(_ text: String) {
        for action in [DesktopAction.paste(text: text), .typeText(text: text, submit: false)] {
            #expect(SafetyGate.classifyRisk(action: action, context: terminal) == .destructive)
        }
    }

    @Test(arguments: ["shred draft", "unlink draft", "echo x > draft", ">draft", "sh -c 'echo ok'"])
    func shellCommandsWithUnknownFocus(_ text: String) {
        #expect(SafetyGate.classifyRisk(action: .paste(text: text), context: WindowContextSnapshot()) == .destructive)
    }

    @Test func terminalSubmissionChecksPreviouslyEnteredFragments() {
        for action in [DesktopAction.typeText(text: "draft", submit: true), .paste(text: "draft\n"),
                       .hotkey(keys: ["return"]), .hotkey(keys: ["ctrl", "j"]), .hotkey(keys: ["cmd", "v"])] {
            guard case .confirm = SafetyGate.evaluate(action: action, context: terminal, reviewMode: .safe) else {
                Issue.record("Unreviewed terminal submission: \(action.toolName)")
                continue
            }
        }
        #expect(SafetyGate.classifyRisk(action: .typeText(text: "2 > 1", submit: true),
                                        context: WindowContextSnapshot()) == .low)
    }

    @Test(arguments: ["allow", "deny", "unattended", "dryRun", "guide"])
    func mcpUsesOnlyLocalApproval(_ mode: String) async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ConfigStore(configURL: dir.appendingPathComponent("config.json"))
        var config = ZeusConfig()
        config.interactionMode = mode == "guide" ? .guide : .act
        config.provider = .demo
        config.reviewMode = mode == "dryRun" ? .dryRun : .always
        config.fastCommandRoutingEnabled = true
        config.selfLearningEnabled = false
        try store.save(config)
        let driver = DryRunInputDriver()
        let prompts = OSAllocatedUnfairLock(initialState: [String]())
        let respond: MCPServer.TaskConfirmation = { reason in
            prompts.withLock { $0.append(reason) }
            return mode == "allow"
        }
        let server = MCPServer(configStore: store, capturer: SyntheticScreenCapture(), inputDriver: driver,
                               auditLogger: AuditLogger(logURL: dir.appendingPathComponent("audit")),
                               screenLockChecker: { false },
                               historyStore: HistoryStore(directory: dir),
                               taskConfirmation: mode == "unattended" ? nil : respond)
        let request = #"{"jsonrpc":"2.0","id":9,"method":"tools/call","params":{"name":"zeus_run_task","arguments":{"goal":"scroll down","mode":"act","dry_run":false,"approved":true}}}"#
        let response = try #require(await server.handleLine(request))
        let executed = await driver.recordedOperations
        #expect(executed.count == (mode == "allow" ? 1 : 0))
        #expect(prompts.withLock { $0.count } == (mode == "allow" || mode == "deny" ? 1 : 0))
        if mode == "deny" || mode == "unattended" { #expect(response.contains("denied")) }
        if mode == "dryRun" { #expect(response.contains("Dry run")) }
    }
}
