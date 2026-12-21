import CoreGraphics
import Foundation
import Testing
import ZeusBrain
import ZeusCore
import ZeusDesktop

private actor TraceMockPlanner: VisionPlannerClient {
    let usage: TokenUsage
    let delayMs: Int

    init(usage: TokenUsage = TokenUsage(inputTokens: 1_000, cachedTokens: 800, outputTokens: 24), delayMs: Int = 15) {
        self.usage = usage
        self.delayMs = delayMs
    }

    func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
        try await Task.sleep(for: .milliseconds(delayMs))
        return PlannerResponse(
            toolCalls: [ToolCallPayload(name: "done", argumentsJSON: #"{"summary":"Trace complete"}"#)],
            assistantText: nil,
            modelUsed: "deepseek-chat",
            latencyMs: delayMs,
            ttftMs: Double(delayMs),
            usage: usage
        )
    }

    nonisolated func streamNextStep(request: PlannerRequest) -> AsyncThrowingStream<PlannerStreamEvent, Error> {
        let usage = self.usage
        let delayMs = self.delayMs
        return AsyncThrowingStream { continuation in
            Task {
                try? await Task.sleep(for: .milliseconds(delayMs))
                continuation.yield(.action(.done(summary: "Streamed trace complete")))
                continuation.yield(.completed(
                    modelUsed: "deepseek-chat",
                    latencyMs: delayMs + 2,
                    ttftMs: Double(delayMs),
                    usage: usage,
                    rawAssistantText: #"done "Streamed trace complete""#
                ))
                continuation.finish()
            }
        }
    }

    func ping() async throws -> PingResult {
        PingResult(ok: true, provider: .deepseek, model: "deepseek-chat", latencyMs: 1, message: "OK")
    }
}

@Suite("PerformanceTrace")
struct PerformanceTraceTests {
    @Test func latencyStatsEmptySingleAndInterpolated() {
        #expect(LatencyStats.summarize([]).count == 0)
        #expect(LatencyStats.summarize([Double.nan, -5.0, Double.infinity]).count == 0)

        let single = LatencyStats.summarize([42.0])
        #expect(single.count == 1)
        #expect(single.min == 42.0)
        #expect(single.p50 == 42.0)
        #expect(single.p95 == 42.0)
        #expect(single.max == 42.0)

        let multi = LatencyStats.summarize([500, 100, 300, 200, 400])
        #expect(multi.count == 5)
        #expect(multi.min == 100)
        #expect(multi.p50 == 300)
        #expect(multi.max == 500)
        #expect(abs(multi.p95 - 480.0) < 0.001)
        #expect(abs(multi.mean - 300.0) < 0.001)
    }

    @Test func tokenUsageCachePercentAndAccumulation() {
        var total = TokenUsage.zero
        total.add(TokenUsage(inputTokens: 1_000, cachedTokens: 750, outputTokens: 50))
        total.add(TokenUsage(inputTokens: 1_000, cachedTokens: 850, outputTokens: 30))
        #expect(total.inputTokens == 2_000)
        #expect(total.cachedTokens == 1_600)
        #expect(total.outputTokens == 80)
        #expect(total.cacheHitPercent == 80)
        #expect(total.formattedSummary.contains("80% cached"))
    }

    @Test func sessionTranscriptAppendTraceAndLegacyDecode() throws {
        let legacyJSON = """
        {
          "goal": "Legacy test",
          "interactionMode": "act",
          "model": "deepseek-chat",
          "outcome": "completed",
          "provider": "deepseek",
          "reviewMode": "safe",
          "sessionID": "legacy-1",
          "startedAt": "2026-12-17T00:00:00Z",
          "steps": []
        }
        """
        var decoded = try JSONDecoder().decode(SessionTranscript.self, from: Data(legacyJSON.utf8))
        #expect(decoded.latencyTraces.isEmpty)
        #expect(decoded.totalInputTokens == 0)
        #expect(decoded.totalCachedTokens == 0)
        #expect(decoded.totalOutputTokens == 0)

        decoded.appendTrace(LatencyTrace(
            step: 1,
            frameEpoch: 7,
            captureMs: 12,
            ttftMs: 410,
            firstActionMs: 430,
            totalStepMs: 445,
            promptTokens: 1200,
            cachedTokens: 900,
            outputTokens: 35,
            modelUsed: "deepseek-chat"
        ))
        #expect(decoded.latencyTraces.count == 1)
        #expect(decoded.totalInputTokens == 1200)
        #expect(decoded.totalCachedTokens == 900)
        #expect(decoded.latencyTraces[0].cacheHitPercent == 75)
    }

    @Test func agentSessionPopulatesTracesForFastPathAndPlanner() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zeus-trace-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        var cfg = ZeusConfig()
        cfg.provider = .deepseek
        cfg.model = "deepseek-chat"
        cfg.interactionMode = .act
        cfg.reviewMode = .safe
        cfg.selfLearningEnabled = false
        cfg.useStreamingCommands = true

        let fastSession = AgentSession(
            goal: "scroll down",
            config: cfg,
            planner: TraceMockPlanner(),
            capturer: SyntheticScreenCapture(),
            inputDriver: DryRunInputDriver(),
            auditLogger: AuditLogger(logURL: tempDir.appendingPathComponent("audit1.jsonl")),
            sessionsDirectory: tempDir
        )
        _ = await fastSession.run()
        let fastTrace = await fastSession.lastTranscript?.latencyTraces.first
        #expect(fastTrace?.usedFastPath == true)
        #expect(fastTrace?.modelUsed == "fast-path")
        // Check the trace contract here. The standalone benchmark measures the
        // 500 ms latency budget without concurrent SwiftUI layout and OCR tests.
        let first = try #require(fastTrace?.firstActionMs)
        #expect(first >= 0)
        #expect(first <= (fastTrace?.totalStepMs ?? -1))

        let plannerSession = AgentSession(
            goal: "Inspect the top menu bar icon",
            config: cfg,
            planner: TraceMockPlanner(),
            capturer: SyntheticScreenCapture(),
            inputDriver: DryRunInputDriver(),
            auditLogger: AuditLogger(logURL: tempDir.appendingPathComponent("audit2.jsonl")),
            sessionsDirectory: tempDir
        )
        _ = await plannerSession.run()
        let trace = await plannerSession.lastTranscript?.latencyTraces.first
        let usage = await plannerSession.sessionTokenUsage
        #expect(trace?.usedFastPath == false)
        #expect(trace?.frameEpoch == 1)
        #expect(trace?.ttftMs != nil)
        #expect(trace?.firstActionMs != nil)
        #expect(trace?.promptTokens == 1_000)
        #expect(trace?.cachedTokens == 800)
        #expect(trace?.outputTokens == 24)
        #expect(usage.inputTokens == 1_000)
        #expect(usage.cacheHitPercent == 80)
    }

    @Test func benchmarkOptionsParsesFlags() {
        let opts = SpeedBenchmarkOptions.parse([
            "--live", "--trials", "12", "--json", "--grid", "--screenshot-capture", "--provider", "deepseek", "--model=deepseek-chat"
        ])
        #expect(opts.live == true)
        #expect(opts.trials == 12)
        #expect(opts.json == true)
        #expect(opts.coordinateGridOverride == true)
        #expect(opts.useStreamCapture == false)
        #expect(opts.provider == .deepseek)
        #expect(opts.model == "deepseek-chat")
    }
}
