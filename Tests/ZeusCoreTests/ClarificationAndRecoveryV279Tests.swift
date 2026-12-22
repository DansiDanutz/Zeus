import Foundation
import os
import Testing
@testable import ZeusBrain
import ZeusCore
import ZeusDesktop
@testable import ZeusUI

private let preference = "Put all notes in Notes/Inbox from now on."

struct ClarificationAndRecoveryV279Tests {
    @MainActor @Test func clarificationResumesRootGoal() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let controller = AppController(configStore: ConfigStore(configURL: dir.appendingPathComponent("config.json")))
        controller.config.showCompanionPointer = false
        controller.config.voiceSpeakBackEnabled = false
        let root = "Save my note"
        var goal = root
        for question in ["Where?", "Which name?"] {
            let session = AgentSession(goal: goal, config: controller.config, planner: DemoScriptedClient(),
                capturer: SyntheticScreenCapture(), inputDriver: DryRunInputDriver(), sessionsDirectory: dir)
            controller.handle(event: .askedUser(question: question), from: session)
            let reply = question == "Where?" ? "Use Notes/Inbox" : "follow-up.txt"
            goal = controller.consumeSessionGoal(reply)
            #expect(goal.hasPrefix(root + "\n\n"))
            #expect(goal.contains(question) && goal.contains(reply))
            #expect(goal.components(separatedBy: "[USER ANSWER").count == 2)
            #expect(controller.pendingQuestion == nil)
            #expect(controller.conversationTurns.last?.text == reply)
        }
        controller.pendingQuestion = "Unrelated question without an asking lane"
        #expect(controller.consumeSessionGoal("New task") == "New task")
    }

    @Test func compoundForget() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SelfLearningStore(memoryURL: dir.appendingPathComponent("memory.json"))
        _ = store.recordSessionOutcome(goal: "Read invoices and prepare a report", appBundleID: "com.apple.TextEdit",
            appName: "TextEdit", succeeded: true, steps: ["open app TextEdit", "hotkey cmd+o"],
            avgLatencyMs: 1, steeringDirectives: [preference])
        _ = try store.teachLesson("Always use Calculator for arithmetic.")
        let command = "Please forget that rule about always putting notes in Notes/Inbox. Remove that saved preference so it no longer applies."
        guard case .forget(let query) = SelfLearningStore.parseMemoryCommand(command) else {
            Issue.record("Expected a forget command")
            return
        }
        let removed = try store.forgetMatchingMemory(query: query)
        #expect(removed.removedLessons.map(\.rule) == ["User preference: " + preference])
        let scoped = try store.forgetMatchingMemory(query: "Forget that rule about invoices. Remove that saved preference.")
        #expect(scoped.removedPlaybooks.isEmpty)
        #expect(store.load().playbooks.count == 1)
        #expect(store.load().lessons.map(\.rule) == ["Always use Calculator for arithmetic."])
    }

    @Test func quotedAndSingleSentenceForget() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SelfLearningStore(memoryURL: dir.appendingPathComponent("memory.json"))
        _ = try store.teachLesson("Keep notes in Notes/Inbox.")
        _ = try store.teachLesson("Keep notes in Notes/Archive.")
        let exact = try store.forgetMatchingMemory(query: #"Forget the rule about "Inbox Notes"."#)
        #expect(exact.removedLessons.isEmpty)
        let removed = try store.forgetMatchingMemory(query: "Please forget that rule about Notes/Inbox.")
        #expect(removed.removedLessons.map(\.rule) == ["Keep notes in Notes/Inbox."])
        let quoted = try store.forgetMatchingMemory(query: #"Forget the rule about "Notes/Archive"."#)
        #expect(quoted.removedLessons.map(\.rule) == ["Keep notes in Notes/Archive."])
    }

    @Test func forgetPreservesActionTokens() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SelfLearningStore(memoryURL: dir.appendingPathComponent("memory.json"))
        _ = try store.teachLesson("Prefer saving invoices as CSV.")
        _ = try store.teachLesson("Prefer emailing invoices as PDF.")
        let removed = try store.forgetMatchingMemory(query: "the rule about saving invoices.")
        #expect(removed.removedLessons.map(\.rule) == ["Prefer saving invoices as CSV."])
        #expect(store.load().lessons.map(\.rule) == ["Prefer emailing invoices as PDF."])
    }

    @Test(arguments: RecoveryScript.allCases)
    fileprivate func recovery(_ script: RecoveryScript) async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SelfLearningStore(memoryURL: dir.appendingPathComponent("memory.json"))
        var config = ZeusConfig()
        config.provider = .deepseek
        config.deepSeekFastMode = true
        config.interactionMode = .act
        config.reviewMode = .safe
        config.fastCommandRoutingEnabled = false
        config.selfLearningEnabled = true
        config.useStreamingCommands = false
        config.enableLocalROIGrounder = false
        config.enableVisualActionVerifier = false
        config.decision2Enabled = false
        config.includeAccessibilityContext = true
        config.maxSteps = 6
        config.speedProfile = .fastest
        let planner = RecoveryPlanner(script)
        let driver = DryRunInputDriver()
        let session = AgentSession(goal: "Fill the file chooser", config: config, planner: planner,
            capturer: SyntheticScreenCapture(), inputDriver: driver,
            auditLogger: AuditLogger(logURL: dir.appendingPathComponent("audit.jsonl")),
            contextProvider: { _ in planner.snapshot() }, ocrProvider: { _, _ in [] },
            sessionsDirectory: dir, learningStore: store, screenLockChecker: { false })
        if script == .ask || script == .complete { await session.steer(preference) }
        let result = await session.run(autoDenyConfirmations: true)
        let requests = await planner.requests
        let transcript = try #require(await session.lastTranscript)
        if script == .exhaust {
            if case .success = result { Issue.record("Expected failure after three misses") }
            #expect(requests.count == 3)
            #expect(transcript.steps.map(\.verdict) == ["rejected", "rejected", "failed"])
            return
        }
        _ = try result.get()
        if script == .ask || script == .complete {
            #expect(transcript.outcome == (script == .ask ? "asked_user" : "completed"))
            #expect(transcript.steps.flatMap(\.steeringDirectives).contains(preference))
            #expect(store.load().lessons.count == (script == .ask ? 0 : 1))
            return
        }
        try #require(requests.count >= 2)
        let next = requests[1]
        if script == .focus {
            for text in ["hotkey cmd+shift+g", #"type "/tmp/Notes/Inbox""#] {
                #expect(next.history.contains { $0.contains(text) })
                #expect(next.recoveryHint?.contains(text) == true)
            }
            #expect(next.formattedUserText().contains("MID-BATCH FOCUS SHIFT"))
        } else {
            #expect(next.formattedUserText().contains("TARGET NOT FOUND"))
            #expect(next.history.contains { $0.contains("Deferred") && $0.contains("invoices") })
            #expect(await driver.recordedOperations.contains("hotkey(cmd+shift+g)"))
        }
    }
}

private enum RecoveryScript: CaseIterable, Sendable { case ask, complete, focus, recover, reset, exhaust }

private actor RecoveryPlanner: VisionPlannerClient {
    let script: RecoveryScript
    private(set) var requests: [PlannerRequest] = []
    private let reads = OSAllocatedUnfairLock<Int?>(initialState: nil)
    init(_ script: RecoveryScript) { self.script = script }
    func ping() async throws -> PingResult { throw CancellationError() }

    nonisolated func snapshot() -> AccessibilitySnapshot {
        // Shift on the dispatch read, after the hotkey and typing preflights.
        let shifted = reads.withLock { count in
            guard let n = count else { return false }
            count = n + 1
            return n >= 3
        }
        return AccessibilitySnapshot(windowContext: WindowContextSnapshot(
            frontmostAppName: "TextEdit", frontmostBundleID: "com.apple.TextEdit",
            windowTitle: shifted ? "Go to the folder" : "Open",
            focusedRole: shifted ? "AXComboBox" : "AXOutline", windowNumber: shifted ? 102 : 101), elements: [])
    }

    func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
        requests.append(request)
        let hotkey = ToolCallPayload(name: "hotkey", argumentsJSON: #"{"keys":["cmd","shift","g"]}"#)
        let calls: [ToolCallPayload]
        switch (script, request.step) {
        case (.focus, 1):
            reads.withLock { $0 = 0 }
            calls = [hotkey, .init(name: "type_text", argumentsJSON: #"{"text":"/tmp/Notes/Inbox"}"#)]
        case (.recover, 1), (.reset, 1), (.reset, 2), (.reset, 4), (.exhaust, _):
            calls = [.init(name: "double_click", argumentsJSON: #"{"query":"invoices"}"#)]
        case (.recover, 2), (.reset, 3), (.ask, 1), (.complete, 1):
            calls = [hotkey]
        case (.ask, _):
            calls = [.init(name: "ask_user", argumentsJSON: #"{"question":"Which folder?"}"#)]
        default:
            calls = [.init(name: "done", argumentsJSON: #"{"summary":"Finished"}"#)]
        }
        return PlannerResponse(toolCalls: calls, assistantText: nil, modelUsed: "deepseek-chat", latencyMs: 1)
    }
}
