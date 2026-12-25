import CoreGraphics
import Foundation
import Synchronization
import Testing
@testable import ZeusBrain
import ZeusCore
import ZeusDesktop

/// Scrolls once, then says it is finished every time it is asked.
private final class HastyPlanner: VisionPlannerClient {
    let histories = Mutex([[String]]())

    func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
        histories.withLock { $0.append(request.history) }
        let call = request.step == 1
            ? ToolCallPayload(name: "scroll", argumentsJSON: #"{"direction":"down","amount":3}"#)
            : ToolCallPayload(name: "done", argumentsJSON: #"{"summary":"Finished"}"#)
        return PlannerResponse(toolCalls: [call], assistantText: nil, modelUsed: "mock", latencyMs: 1)
    }

    func ping() async throws -> PingResult {
        PingResult(ok: true, provider: .deepseek, model: "mock", latencyMs: 1, message: "OK")
    }
}

/// A screen that changes so little after an action that only the visual model can judge it.
private actor FaintlyChangingScreen: ScreenCapturing {
    private var hasChanged = false

    func currentFrameEpoch() async -> UInt64 { hasChanged ? 2 : 1 }

    func capture(maxDimension: Int, blackoutBundleIDs: [String]) async throws -> CapturedFrame { try frame() }

    func waitForSettledFrame(
        afterEpoch: UInt64, maxWaitMs: Int, maxDimension: Int, blackoutBundleIDs: [String]
    ) async throws -> CapturedFrame {
        hasChanged = true
        return try frame()
    }

    private func frame() throws -> CapturedFrame {
        let geometry = SyntheticScreenCapture().geometry
        let context = try #require(CGContext(
            data: nil, width: geometry.imageWidth, height: geometry.imageHeight, bitsPerComponent: 8,
            bytesPerRow: geometry.imageWidth * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let gray = hasChanged ? 0.012 : 0
        context.setFillColor(red: gray, green: gray, blue: gray, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: geometry.imageWidth, height: geometry.imageHeight))
        return CapturedFrame(
            geometry: geometry, imageData: Data([1]), mimeType: "image/jpeg", cgImage: context.makeImage(),
            thumbnail16x16: [], epoch: hasChanged ? 2 : 1
        )
    }
}

@Suite("A slow check that disagrees with a finished task")
struct LateContradictionTests {
    @Test("The planner hears about it and gets another step")
    func contradictionLeadsToAnotherStep() async throws {
        let (histories, result) = try await run(maxSteps: 6)
        #expect(histories.count == 3)
        #expect(histories.last?.contains { $0.contains("the page did not move") } == true)
        #expect(throws: Never.self) { try result.get() }
    }

    @Test("With no step left, the task is reported as not completed")
    func contradictionAtTheLastStepIsNotSuccess() async throws {
        let (histories, result) = try await run(maxSteps: 2)
        #expect(histories.count == 2)
        #expect { try result.get() } throws: { "\($0)".contains("the page did not move") }
    }

    @Test("In Calculator the task ends at once when its display changed, and still waits when it did not")
    func changedCalculatorDisplayNeedsNoWait() async throws {
        let shown = Mutex(0)
        let changed = try await run(maxSteps: 6, app: CalculatorCheck.bundleID) { _ in
            [String(shown.withLock { $0 += 1; return $0 })]
        }
        #expect(changed.histories.count == 2)
        #expect(throws: Never.self) { try changed.result.get() }

        let same = try await run(maxSteps: 6, app: CalculatorCheck.bundleID) { _ in ["0"] }
        #expect(same.histories.count == 3)
    }

    private func run(
        maxSteps: Int, app: String = "com.apple.TextEdit", display: @escaping @Sendable (Int32) -> [String] = { _ in [] }
    ) async throws -> (histories: [[String]], result: Result<String, Error>) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var config = ZeusConfig()
        config.interactionMode = .act
        config.reviewMode = .never
        config.selfLearningEnabled = false
        config.maxSteps = maxSteps
        config.autoCleanupOpenedWindows = false
        let planner = HastyPlanner()
        let session = AgentSession(
            goal: "Scroll down the page", config: config, planner: planner,
            capturer: FaintlyChangingScreen(), inputDriver: DryRunInputDriver(),
            auditLogger: AuditLogger(logURL: root.appendingPathComponent("audit.jsonl")),
            contextProvider: { _ in
                AccessibilitySnapshot(windowContext: WindowContextSnapshot(
                    frontmostAppName: "App", frontmostBundleID: app, frontmostPID: 7), elements: [])
            }, ocrProvider: { _, _ in [] }, sessionsDirectory: root.appendingPathComponent("sessions"),
            calculatorDisplayReader: display, confirmationHandler: { _ in true }, screenLockChecker: { false }, keyboardFocusEnsurer: { _ in true },
            visualVerifierEscalator: { _, _, _ in
                // Slower than the short wait after an action, faster than the wait before finishing.
                try? await Task.sleep(for: .milliseconds(400))
                return .contradicted(reason: "the page did not move")
            }
        )
        async let outcome = session.run()
        for await event in session.events {
            if case .paused = event { await session.resume() }
        }
        let result = await outcome
        return (planner.histories.withLock { $0 }, result.mapError { $0 as Error })
    }
}
