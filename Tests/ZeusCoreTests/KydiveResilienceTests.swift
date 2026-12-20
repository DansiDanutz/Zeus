import CoreGraphics
import Foundation
import Testing
import ZeusBrain
import ZeusCore
import ZeusDesktop

private actor RecordingPlanner: VisionPlannerClient {
    private(set) var requests: [PlannerRequest] = []
    private let replies: [PlannerResponse]
    private let blockFirst: Bool
    private var next = 0
    private var blockedFirst = false
    private var gateOpened = false
    private var gate: CheckedContinuation<Void, Never>?

    init(replies: [PlannerResponse], blockFirst: Bool = false) {
        self.replies = replies
        self.blockFirst = blockFirst
    }

    func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
        requests.append(request)
        if blockFirst && !blockedFirst {
            blockedFirst = true
            if !gateOpened {
                await withCheckedContinuation { continuation in
                    if gateOpened {
                        continuation.resume()
                    } else {
                        gate = continuation
                    }
                }
            }
        }
        let reply = replies[min(next, replies.count - 1)]
        next += 1
        return reply
    }

    func release() {
        gateOpened = true
        gate?.resume()
        gate = nil
    }

    func ping() async throws -> PingResult {
        PingResult(ok: true, provider: .deepseek, model: "mock", latencyMs: 1, message: "OK")
    }
}

private actor CountingCapturer: ScreenCapturing {
    private let inner = SyntheticScreenCapture()
    private(set) var invalidations = 0

    func capture(maxDimension: Int, blackoutBundleIDs: [String]) async throws -> CapturedFrame {
        try await inner.capture(maxDimension: maxDimension, blackoutBundleIDs: blackoutBundleIDs)
    }

    func invalidateCachedFrame() async {
        invalidations += 1
    }
}

private struct SessionHarness: Sendable {
    let session: AgentSession
    let driver: DryRunInputDriver
    let directory: URL
}

private let doneCall = ToolCallPayload(name: "done", argumentsJSON: #"{"summary":"Finished"}"#)
private let clickCall = ToolCallPayload(
    name: "click",
    argumentsJSON: #"{"target":{"x":500,"y":500}}"#
)

private func response(
    _ calls: [ToolCallPayload],
    finishReason: String? = nil,
    refusal: String? = nil
) -> PlannerResponse {
    PlannerResponse(
        toolCalls: calls,
        assistantText: nil,
        modelUsed: "mock-deepseek",
        latencyMs: 1,
        finishReason: finishReason,
        refusal: refusal
    )
}

private func makeHarness(
    planner: VisionPlannerClient,
    capturer: ScreenCapturing = SyntheticScreenCapture(),
    contextProvider: @escaping @Sendable (DisplayGeometry) -> AccessibilitySnapshot = { _ in
        AccessibilitySnapshot(windowContext: WindowContextSnapshot(), elements: [])
    },
    configure: (inout ZeusConfig) -> Void = { _ in }
) throws -> SessionHarness {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("zeus-kydive-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    var config = ZeusConfig()
    config.provider = .deepseek
    config.interactionMode = .act
    config.reviewMode = .safe
    config.includeAccessibilityContext = false
    config.selfLearningEnabled = false
    config.speedProfile = .fastest
    config.maxSteps = 5
    configure(&config)
    let driver = DryRunInputDriver()
    let session = AgentSession(
        goal: "Click the target",
        config: config,
        planner: planner,
        capturer: capturer,
        inputDriver: driver,
        auditLogger: AuditLogger(logURL: directory.appendingPathComponent("audit.jsonl")),
        contextProvider: contextProvider,
        sessionsDirectory: directory.appendingPathComponent("sessions"),
        learningStore: SelfLearningStore(memoryURL: directory.appendingPathComponent("memory.json"))
    )
    return SessionHarness(session: session, driver: driver, directory: directory)
}

/// How long `waitForRequestCount` may wait. The suite runs in parallel and a small CI runner can
/// stall the concurrency pool for several seconds, so this is generous; only a failing test
/// waits this long.
private let requestPatience: Duration = .seconds(30)

private func waitForRequestCount(_ planner: RecordingPlanner, _ count: Int) async throws {
    let deadline = ContinuousClock.now + requestPatience
    while ContinuousClock.now < deadline {
        if await planner.requests.count >= count { return }
        try await Task.sleep(for: .milliseconds(10))
    }
    // One last look: the deadline can pass while this task itself was stalled.
    if await planner.requests.count >= count { return }
    Issue.record("Planner was not called \(count) time(s) before the timeout.")
}

@Suite("KydiveResilience")
struct KydiveResilienceTests {
    @Test("Plain prose is not a successful done action")
    func plainProseIsRejected() {
        #expect(throws: ActionParseError.self) {
            _ = try ActionParser.parse(toolCalls: [], assistantText: "I have completed the task for you.")
        }
    }

    @Test("A length-truncated DeepSeek reply is retried and cannot complete the task")
    func truncatedReplyNeverCompletes() async throws {
        let planner = RecordingPlanner(replies: [response([doneCall], finishReason: "length")])
        let harness = try makeHarness(planner: planner)
        defer { try? FileManager.default.removeItem(at: harness.directory) }

        let result = await harness.session.run(autoDenyConfirmations: true)
        guard case .failure = result else {
            Issue.record("A truncated reply was accepted as a completed task.")
            return
        }
        #expect(await planner.requests.count == 3)
        #expect(await planner.requests.dropFirst().allSatisfy { $0.correctionFeedback?.contains("cut off") == true })
        #expect(await harness.driver.recordedOperations.isEmpty)
    }

    @Test("A valid retry after a length stop completes normally")
    func lengthRetryCanRecover() async throws {
        let planner = RecordingPlanner(replies: [
            response([clickCall], finishReason: "length"),
            response([doneCall], finishReason: "stop"),
        ])
        let harness = try makeHarness(planner: planner)
        defer { try? FileManager.default.removeItem(at: harness.directory) }

        let result = await harness.session.run(autoDenyConfirmations: true)
        guard case let .success(summary) = result else {
            Issue.record("A valid retry after length did not finish the task.")
            return
        }
        #expect(summary == "Finished")
        #expect(await planner.requests.count == 2)
        #expect(await harness.driver.recordedOperations.isEmpty)
    }

    @Test("A provider refusal is surfaced and no action runs")
    func refusalIsFailClosed() async throws {
        let planner = RecordingPlanner(replies: [
            response([clickCall], finishReason: "stop", refusal: "blocked image input"),
        ])
        let harness = try makeHarness(planner: planner)
        defer { try? FileManager.default.removeItem(at: harness.directory) }

        let result = await harness.session.run(autoDenyConfirmations: true)
        guard case let .failure(error) = result else {
            Issue.record("A refusal was treated as a successful action.")
            return
        }
        #expect(error.localizedDescription.contains("refused"))
        #expect(await harness.driver.recordedOperations.isEmpty)
    }

    @Test("Blackout apps never leak Accessibility context")
    func blackoutAppliesToAccessibilityContext() async throws {
        let blocked = AccessibilitySnapshot(
            windowContext: WindowContextSnapshot(
                frontmostAppName: "Passwords",
                frontmostBundleID: "com.apple.Passwords",
                windowTitle: "My Secret Vault",
                focusedRole: "AXTextField",
                focusedValuePreview: "hunter2"
            ),
            elements: [
                UIElementSummary(
                    elementID: 1,
                    role: "AXButton",
                    title: "Reveal Password",
                    frameX: 10,
                    frameY: 10,
                    frameWidth: 100,
                    frameHeight: 30,
                    normalizedCenterX: 60,
                    normalizedCenterY: 25
                ),
            ]
        )
        let filtered = AccessibilityInspector.privacyFilteredSnapshot(
            blocked,
            blackoutBundleIDs: defaultPrivacyBlackoutBundleIDs
        )
        #expect(filtered.elements.isEmpty)
        #expect(filtered.windowContext.windowTitle.isEmpty)
        #expect(filtered.windowContext.focusedValuePreview.isEmpty)

        let planner = RecordingPlanner(replies: [response([doneCall])])
        let harness = try makeHarness(
            planner: planner,
            contextProvider: { _ in blocked },
            configure: { $0.includeAccessibilityContext = true }
        )
        defer { try? FileManager.default.removeItem(at: harness.directory) }
        _ = await harness.session.run(autoDenyConfirmations: true)
        let request = try #require(await planner.requests.first)
        #expect(request.windowContext.frontmostBundleID.isEmpty)
        #expect(request.windowContext.windowTitle.isEmpty)
        #expect(request.elements.isEmpty)
    }

    @Test("Pause blocks a response that was already in flight and resume re-observes")
    func pauseFencesInFlightResponse() async throws {
        let planner = RecordingPlanner(
            replies: [response([clickCall]), response([doneCall])],
            blockFirst: true
        )
        let harness = try makeHarness(planner: planner)
        defer { try? FileManager.default.removeItem(at: harness.directory) }

        let run = Task { () -> String in
            switch await harness.session.run(autoDenyConfirmations: true) {
            case let .success(summary): "success:\(summary)"
            case let .failure(error): "failure:\(error.localizedDescription)"
            }
        }
        try await waitForRequestCount(planner, 1)
        await harness.session.pause(reason: "test pause")
        await planner.release()
        try await Task.sleep(for: .milliseconds(80))
        #expect(await harness.driver.recordedOperations.isEmpty)

        await harness.session.resume()
        let outcome = await run.value
        #expect(outcome == "success:Finished")
        #expect(await planner.requests.count >= 2)
        #expect(await harness.driver.recordedOperations.isEmpty)
    }

    @Test("Steering discards a stale in-flight plan and reaches the next request")
    func steeringPreemptsStalePlan() async throws {
        let planner = RecordingPlanner(
            replies: [response([clickCall]), response([doneCall])],
            blockFirst: true
        )
        let harness = try makeHarness(planner: planner)
        defer { try? FileManager.default.removeItem(at: harness.directory) }

        let run = Task { () -> String in
            switch await harness.session.run(autoDenyConfirmations: true) {
            case let .success(summary): "success:\(summary)"
            case let .failure(error): "failure:\(error.localizedDescription)"
            }
        }
        try await waitForRequestCount(planner, 1)
        await harness.session.steer("Do not click. Just finish.")
        await planner.release()

        let outcome = await run.value
        #expect(outcome == "success:Finished")
        #expect(await harness.driver.recordedOperations.isEmpty)
        let requests = await planner.requests
        #expect(requests.count >= 2)
        #expect(requests.dropFirst().contains { $0.steeringDirectives.contains("Do not click. Just finish.") })
    }

    @Test("A mutating action creates a post-action frame barrier")
    func mutationInvalidatesCachedFrame() async throws {
        let capturer = CountingCapturer()
        let planner = RecordingPlanner(replies: [response([clickCall]), response([doneCall])])
        let harness = try makeHarness(planner: planner, capturer: capturer)
        defer { try? FileManager.default.removeItem(at: harness.directory) }

        _ = await harness.session.run(autoDenyConfirmations: true)
        #expect(await capturer.invalidations == 1)
    }

    @Test("Voice and command-bar shortcuts do not count as human takeover")
    func reservedShortcutsAreNotTakeover() {
        #expect(TakeoverGuard.isReservedShortcut(keyCode: 49, flags: .maskControl))
        #expect(TakeoverGuard.isReservedShortcut(keyCode: 49, flags: .maskAlternate))
        #expect(!TakeoverGuard.isReservedShortcut(keyCode: 49, flags: []))
        #expect(!TakeoverGuard.isReservedShortcut(keyCode: 0, flags: .maskControl))
        #expect(!TakeoverGuard.isReservedShortcut(keyCode: 49, flags: [.maskControl, .maskShift]))
    }

    @Test("Destructive shortcut classification is order-independent across modifiers")
    func reorderedModifiersStillFlagDestructive() {
        let ctx = WindowContextSnapshot()
        #expect(SafetyGate.classifyRisk(action: .hotkey(keys: ["shift", "cmd", "w"]), context: ctx) == .destructive)
        #expect(SafetyGate.classifyRisk(action: .hotkey(keys: ["option", "command", "esc"]), context: ctx) == .destructive)
    }
}
