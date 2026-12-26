import CoreGraphics
import Foundation
import Testing
import ZeusBrain
import ZeusCore
import ZeusDesktop

private actor MultiTurnMockPlanner: VisionPlannerClient {
    private(set) var recordedRequests: [PlannerRequest] = []
    private let maxMoves: Int

    init(maxMoves: Int = 5) {
        self.maxMoves = maxMoves
    }

    func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
        recordedRequests.append(request)
        if request.step <= maxMoves {
            return PlannerResponse(
                toolCalls: [ToolCallPayload(name: "move_cursor", argumentsJSON: #"{"target":{"point":{"x":200,"y":200}}}"#)],
                assistantText: "move 200 200\n",
                modelUsed: "deepseek-chat",
                latencyMs: 5
            )
        }
        return PlannerResponse(
            toolCalls: [ToolCallPayload(name: "done", argumentsJSON: #"{"summary":"All moves done"}"#)],
            assistantText: "done \"All moves done\"\n",
            modelUsed: "deepseek-chat",
            latencyMs: 5
        )
    }

    nonisolated func streamNextStep(request: PlannerRequest) -> AsyncThrowingStream<PlannerStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            Task {
                await self.record(request)
                let reply: String
                let action: DesktopAction
                if request.step <= self.maxMoves {
                    reply = "move \(request.step * 100) 200\n"
                    action = .move(target: .point(PointSpec(x: Double(request.step * 100), y: 200)))
                } else {
                    reply = "done \"Finished multi-turn\"\n"
                    action = .done(summary: "Finished multi-turn")
                }
                continuation.yield(.action(action))
                continuation.yield(.completed(
                    modelUsed: "deepseek-chat",
                    latencyMs: 5,
                    ttftMs: 4,
                    usage: TokenUsage(inputTokens: 1200, cachedTokens: 900, outputTokens: 6),
                    rawAssistantText: reply
                ))
                continuation.finish()
            }
        }
    }

    private func record(_ req: PlannerRequest) {
        recordedRequests.append(req)
    }

    func ping() async throws -> PingResult {
        PingResult(ok: true, provider: .deepseek, model: "deepseek-chat", latencyMs: 1, message: "OK")
    }
}

@Suite("SkydiveSpeedP2")
struct SkydiveSpeedP2Tests {
    @Test func turn2OpenAIMessagesPrefixIsByteIdenticalToTurn1() throws {
        let frame1 = CapturedFrame(
            geometry: DisplayGeometry(logicalWidth: 1440, logicalHeight: 900, pixelWidth: 2880, pixelHeight: 1800, backingScaleFactor: 2.0, imageWidth: 1280, imageHeight: 800),
            imageData: Data("FRAME-ONE-BYTES".utf8),
            mimeType: "image/jpeg",
            cgImage: nil,
            thumbnail16x16: []
        )
        let frame2 = CapturedFrame(
            geometry: frame1.geometry,
            imageData: Data("FRAME-TWO-BYTES".utf8),
            mimeType: "image/jpeg",
            cgImage: nil,
            thumbnail16x16: []
        )
        let sys = PlannerPrompt.streamingSystemPrompt(interactionMode: .act)

        let req1 = PlannerRequest(
            goal: "Move mouse in steps",
            step: 1,
            maxSteps: 4,
            interactionMode: .act,
            frame: frame1,
            windowContext: WindowContextSnapshot(frontmostAppName: "Finder", frontmostBundleID: "com.apple.finder"),
            elements: [],
            history: [],
            steeringDirectives: [],
            correctionFeedback: nil,
            useCoordinateGrid: false,
            deepSeekFastMode: true,
            useStreamingCommands: true,
            priorTurns: [],
            preEncodedFrameData: frame1.imageData,
            preEncodedFrameMimeType: "image/jpeg"
        )
        let msgs1 = OpenAICompatibleClient.buildOpenAIMessages(request: req1, systemPrompt: sys)
        #expect(msgs1.count == 2)

        let turn1 = AppendOnlyTurn(
            userText: req1.formattedUserText(),
            frameJPEGData: frame1.imageData,
            frameMimeType: "image/jpeg",
            assistantText: "move 100 200\n"
        )

        let req2 = PlannerRequest(
            goal: "Move mouse in steps",
            step: 2,
            maxSteps: 4,
            interactionMode: .act,
            frame: frame2,
            windowContext: WindowContextSnapshot(frontmostAppName: "Finder", frontmostBundleID: "com.apple.finder"),
            elements: [],
            history: ["Step 1: move to (100, 200)"],
            steeringDirectives: [],
            correctionFeedback: nil,
            useCoordinateGrid: false,
            deepSeekFastMode: true,
            useStreamingCommands: true,
            priorTurns: [turn1],
            preEncodedFrameData: frame2.imageData,
            preEncodedFrameMimeType: "image/jpeg"
        )
        let msgs2 = OpenAICompatibleClient.buildOpenAIMessages(request: req2, systemPrompt: sys)
        #expect(msgs2.count == 4)

        let bytes1 = try JSONSerialization.data(withJSONObject: Array(msgs1.prefix(2)), options: [.sortedKeys])
        let bytes2 = try JSONSerialization.data(withJSONObject: Array(msgs2.prefix(2)), options: [.sortedKeys])
        #expect(bytes1 == bytes2)
    }

    /// Without it a session watches the real desktop, and switching apps during the test pauses it for good.
    private static let sameApp: @Sendable (DisplayGeometry) -> AccessibilitySnapshot = { _ in
        AccessibilitySnapshot(windowContext: WindowContextSnapshot(
            frontmostAppName: "Notes", frontmostBundleID: "com.example.notes", frontmostPID: 1), elements: [])
    }

    @Test func sessionCapsHotImagesAt4AndKeepsThinkingSeparate() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zeus-p2-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        var fastCfg = ZeusConfig()
        fastCfg.provider = .deepseek
        fastCfg.model = "deepseek-chat"
        fastCfg.interactionMode = .act
        fastCfg.reviewMode = .safe
        fastCfg.deepSeekFastMode = true
        fastCfg.useStreamingCommands = true
        fastCfg.selfLearningEnabled = false
        fastCfg.maxSteps = 6
        fastCfg.speedProfile = .fastest

        let fastPlanner = MultiTurnMockPlanner(maxMoves: 5)
        let fastSession = AgentSession(
            goal: "Move pointer across six turns",
            config: fastCfg,
            planner: fastPlanner,
            capturer: SyntheticScreenCapture(),
            inputDriver: DryRunInputDriver(),
            auditLogger: AuditLogger(logURL: tempDir.appendingPathComponent("audit-fast.jsonl")),
            contextProvider: Self.sameApp,
            sessionsDirectory: tempDir
        )
        _ = await fastSession.run(autoDenyConfirmations: true)
        let fastRequests = await fastPlanner.recordedRequests
        #expect(fastRequests.count == 6)
        #expect(fastRequests[0].priorTurns.count == 0)
        #expect(fastRequests[1].priorTurns.count == 1)
        #expect(fastRequests[2].priorTurns.count == 2)
        #expect(fastRequests[3].priorTurns.count == 3)
        // Step 5 & 6 stay capped at 3 prior + 1 current = 4 hot images max.
        #expect(fastRequests[4].priorTurns.count == 3)
        #expect(fastRequests[5].priorTurns.count == 3)

        // Thinking / reviewer path must receive empty priorTurns and never pollute fast prefix.
        var thinkCfg = fastCfg
        thinkCfg.deepSeekFastMode = false
        thinkCfg.useStreamingCommands = false
        thinkCfg.maxSteps = 3
        let thinkPlanner = MultiTurnMockPlanner(maxMoves: 2)
        let thinkSession = AgentSession(
            goal: "Move pointer in thinking mode",
            config: thinkCfg,
            planner: thinkPlanner,
            capturer: SyntheticScreenCapture(),
            inputDriver: DryRunInputDriver(),
            auditLogger: AuditLogger(logURL: tempDir.appendingPathComponent("audit-think.jsonl")),
            contextProvider: Self.sameApp,
            sessionsDirectory: tempDir
        )
        _ = await thinkSession.run(autoDenyConfirmations: true)
        let thinkRequests = await thinkPlanner.recordedRequests
        #expect(thinkRequests.allSatisfy { $0.priorTurns.isEmpty })
    }
}
