import Foundation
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
    init(_ writes: [Int: String]) { self.writes = writes }

    func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
        requests.append(request)
        let call: ToolCallPayload
        let reply: String?
        if let text = writes[request.step] {
            let data = try JSONEncoder().encode(["text": text])
            call = ToolCallPayload(name: "type_text", argumentsJSON: String(decoding: data, as: UTF8.self))
            reply = request.deepSeekFastMode ? "type \(text)" : nil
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
    private func run(_ writes: [Int: String], steps: Int = 8, fast: Bool = true, secure: Bool = false) async -> [PlannerRequest] {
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
        let planner = MemoryPlanner(writes)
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

    @Test func localRecovery() {
        let hint = PlannerPrompt.zoomBlockedHint(reason: "duplicate")
        #expect(hint.contains("open_app") && hint.contains("Terminal"))
        #expect(hint.contains("never call `ask_user` for local files or output you already created"))
        #expect(PlannerPrompt.systemPrompt(interactionMode: .act).contains("Never call `ask_user` for contents of local files"))
    }
}
