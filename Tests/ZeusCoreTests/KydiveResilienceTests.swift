import CoreGraphics
import Foundation
import os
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

/// Stands in for the focus check, holding it open until the test releases it.
private actor FocusGate {
    private(set) var pids: [Int32] = []
    private var waiter: CheckedContinuation<Bool, Never>?

    func hold(_ pid: Int32) async -> Bool {
        pids = pids + [pid]
        return await withCheckedContinuation { waiter = $0 }
    }

    func record(_ pid: Int32) { pids = pids + [pid] }

    /// Set when the check itself was cancelled, rather than running out its wait.
    private(set) var wasCancelled = false
    func noteCancelled() { wasCancelled = true }

    func release(_ reached: Bool) {
        waiter?.resume(returning: reached)
        waiter = nil
    }

    func waitUntilAsked() async throws {
        let deadline = ContinuousClock.now + requestPatience
        while pids.isEmpty, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!pids.isEmpty, "The focus check never ran.")
    }
}

/// Types until cancelled the first time, like real typing cut short by a takeover.
private actor InterruptibleDriver: DesktopInputDriver {
    private(set) var attempts = 0
    private(set) var isTyping = false

    func typeText(_ text: String, submit: Bool) async throws {
        attempts += 1
        isTyping = true
        defer { isTyping = false }
        try await Task.sleep(for: .seconds(30))
    }

    func move(to point: CGPoint) async throws {}
    func click(at point: CGPoint, button: MouseButton, clicks: Int) async throws {}
    func holdMouse(button: MouseButton) async throws {}
    func releaseMouse(button: MouseButton) async throws {}
    func drag(from start: CGPoint, to end: CGPoint) async throws {}
    func scroll(at point: CGPoint?, deltaX: Double, deltaY: Double) async throws {}
    func hotkey(_ keys: [String]) async throws {}
    func openApp(_ name: String) async throws {}
    func openURL(_ urlString: String) async throws {}
}

/// Counts app launches, so a test can decide which one brings the app forward.
private struct CountingDriver: DesktopInputDriver {
    let base: DryRunInputDriver
    let opens: OSAllocatedUnfairLock<Int>

    func openApp(_ name: String) async throws {
        try await base.openApp(name)
        opens.withLock { $0 += 1 }
    }

    func typeText(_ text: String, submit: Bool) async throws { try await base.typeText(text, submit: submit) }
    func move(to point: CGPoint) async throws {}
    func click(at point: CGPoint, button: MouseButton, clicks: Int) async throws {}
    func holdMouse(button: MouseButton) async throws {}
    func releaseMouse(button: MouseButton) async throws {}
    func drag(from start: CGPoint, to end: CGPoint) async throws {}
    func scroll(at point: CGPoint?, deltaX: Double, deltaY: Double) async throws {}
    func hotkey(_ keys: [String]) async throws {}
    func openURL(_ urlString: String) async throws {}
}

/// Another app comes forward as soon as something is submitted.
private struct LineDriver: DesktopInputDriver {
    let base: DryRunInputDriver
    let submitted: OSAllocatedUnfairLock<Bool>

    func typeText(_ text: String, submit: Bool) async throws {
        try await base.typeText(text, submit: submit)
        if submit { submitted.withLock { $0 = true } }
    }

    func openApp(_ name: String) async throws { try await base.openApp(name) }
    func move(to point: CGPoint) async throws {}
    func click(at point: CGPoint, button: MouseButton, clicks: Int) async throws {}
    func holdMouse(button: MouseButton) async throws {}
    func releaseMouse(button: MouseButton) async throws {}
    func drag(from start: CGPoint, to end: CGPoint) async throws {}
    func scroll(at point: CGPoint?, deltaX: Double, deltaY: Double) async throws {}
    func hotkey(_ keys: [String]) async throws {}
    func openURL(_ urlString: String) async throws {}
}

/// A live stream whose screen settles only when the test says so.
private actor SettlingCapturer: ScreenCapturing {
    private let base = SyntheticScreenCapture()
    private var waiter: CheckedContinuation<Void, Never>?
    private(set) var count = 0
    var isHolding: Bool { waiter != nil }

    func currentFrameEpoch() async -> UInt64 { UInt64(count) }

    func waitForSettledFrame(
        afterEpoch: UInt64, maxWaitMs: Int, maxDimension: Int, blackoutBundleIDs: [String],
        incognitoShieldEnabled: Bool, baselineLuma: [UInt8]?
    ) async throws -> CapturedFrame {
        await withCheckedContinuation { waiter = $0 }
        return try await base.capture(maxDimension: maxDimension, blackoutBundleIDs: blackoutBundleIDs)
    }

    func capture(maxDimension: Int, blackoutBundleIDs: [String]) async throws -> CapturedFrame {
        count += 1
        return try await base.capture(maxDimension: maxDimension, blackoutBundleIDs: blackoutBundleIDs)
    }

    func release() {
        waiter?.resume()
        waiter = nil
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
    inputDriver: (any DesktopInputDriver)? = nil,
    contextProvider: @escaping @Sendable (DisplayGeometry) -> AccessibilitySnapshot = { _ in
        AccessibilitySnapshot(windowContext: WindowContextSnapshot(), elements: [])
    },
    keyboardFocusEnsurer: (@Sendable (Int32) async -> Bool)? = nil,
    goal: String = "Click the target",
    prefetchedPlan: SpeculativePreplan? = nil,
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
    // Some drivers here are not dry runs, so cleanup would look at this Mac's real windows.
    config.autoCleanupOpenedWindows = false
    configure(&config)
    let driver = DryRunInputDriver()
    let session = AgentSession(
        goal: goal,
        config: config,
        planner: planner,
        capturer: capturer,
        inputDriver: inputDriver ?? driver,
        auditLogger: AuditLogger(logURL: directory.appendingPathComponent("audit.jsonl")),
        contextProvider: contextProvider,
        // Vision blocks its thread; a suite of parallel sessions can exhaust the pool and hang.
        ocrProvider: { _, _ in [] },
        sessionsDirectory: directory.appendingPathComponent("sessions"),
        learningStore: SelfLearningStore(memoryURL: directory.appendingPathComponent("memory.json")),
        keyboardFocusEnsurer: keyboardFocusEnsurer,
        notificationCenterSnapshotProvider: { _ in nil },
        openNotificationCenterProvider: { true },
        prefetchedPlan: prefetchedPlan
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

    @Test("A screen captured before the person took over is not used after resuming", .timeLimit(.minutes(1)))
    func resumeDropsFrameTakenBeforePause() async throws {
        let capturer = SettlingCapturer()
        let planner = RecordingPlanner(replies: [response([clickCall]), response([doneCall])])
        let harness = try makeHarness(planner: planner, capturer: capturer)
        defer { try? FileManager.default.removeItem(at: harness.directory) }

        let run = Task { _ = await harness.session.run(autoDenyConfirmations: true) }
        while await !capturer.isHolding { try await Task.sleep(for: .milliseconds(5)) }
        await harness.session.pause(reason: "takeover")
        await capturer.release()
        try await Task.sleep(for: .milliseconds(100))
        let beforeResume = await capturer.count
        await harness.session.resume()
        await run.value

        #expect(await planner.requests.count == 2)
        #expect(await capturer.count > beforeResume)
    }

    @Test("An interrupted harmless action looks again instead of ending the task", .timeLimit(.minutes(1)))
    func interruptedInputReobserves() async throws {
        let driver = InterruptibleDriver()
        let typeCall = ToolCallPayload(name: "type_text", argumentsJSON: #"{"text":"hello"}"#)
        let planner = RecordingPlanner(replies: [response([typeCall]), response([doneCall])])
        let harness = try makeHarness(planner: planner, inputDriver: driver)
        defer { try? FileManager.default.removeItem(at: harness.directory) }

        let run = Task { await harness.session.run(autoDenyConfirmations: true) }
        while await !driver.isTyping { try await Task.sleep(for: .milliseconds(5)) }
        await harness.session.pause(reason: "takeover")
        await harness.session.resume()
        _ = try await run.value.get()

        #expect(await planner.requests.count == 2)
        #expect(await driver.attempts == 1)
        let steps = try #require(await harness.session.lastTranscript).steps
        #expect(steps.contains { $0.actionSummary.hasPrefix("interrupted:") && $0.verdict == "skipped" })
    }

    private static let otherApp = WindowContextSnapshot(
        frontmostAppName: "Notes", frontmostBundleID: "com.apple.Notes", frontmostPID: 51, windowNumber: 5
    )
    private static let textEdit = WindowContextSnapshot(
        frontmostAppName: "TextEdit", frontmostBundleID: "com.apple.TextEdit", frontmostPID: 52, windowNumber: 6
    )

    @Test("Keys never go to an app that came forward after Zeus opened another", .timeLimit(.minutes(1)))
    func keysStayWithTheOpenedApp() async throws {
        let open = ToolCallPayload(name: "open_app", argumentsJSON: #"{"name":"TextEdit"}"#)
        let type = ToolCallPayload(name: "type_text", argumentsJSON: #"{"text":"private path"}"#)
        let planner = RecordingPlanner(replies: [response([open]), response([type]), response([open]), response([type]), response([doneCall])])
        let driver = DryRunInputDriver()
        // TextEdit reaches the front only the second time it is opened.
        let opens = OSAllocatedUnfairLock(initialState: 0)
        let harness = try makeHarness(
            planner: planner,
            inputDriver: CountingDriver(base: driver, opens: opens),
            contextProvider: { _ in
                AccessibilitySnapshot(windowContext: opens.withLock { $0 } < 2 ? Self.otherApp : Self.textEdit, elements: [])
            },
            keyboardFocusEnsurer: { _ in true },
            configure: { $0.includeAccessibilityContext = true }
        )
        defer { try? FileManager.default.removeItem(at: harness.directory) }
        _ = try await harness.session.run(autoDenyConfirmations: true).get()

        #expect(await planner.requests.count == 5)
        #expect(await driver.recordedOperations.filter { $0.contains("private path") }.count == 1)
        #expect(await driver.recordedOperations.last?.contains("private path") == true)
    }

    @Test("After an interruption keys do not follow the person into another app", .timeLimit(.minutes(1)))
    func keysDoNotFollowThePerson() async throws {
        let type = ToolCallPayload(name: "type_text", argumentsJSON: #"{"text":"private path"}"#)
        let planner = RecordingPlanner(replies: [response([type]), response([type]), response([doneCall])])
        let moved = OSAllocatedUnfairLock(initialState: false)
        let driver = InterruptibleDriver()
        let harness = try makeHarness(
            planner: planner,
            inputDriver: driver,
            contextProvider: { _ in
                AccessibilitySnapshot(windowContext: moved.withLock { $0 } ? Self.otherApp : Self.textEdit, elements: [])
            },
            keyboardFocusEnsurer: { _ in true },
            configure: { $0.includeAccessibilityContext = true }
        )
        defer { try? FileManager.default.removeItem(at: harness.directory) }
        let run = Task { await harness.session.run(autoDenyConfirmations: true) }
        while await !driver.isTyping { try await Task.sleep(for: .milliseconds(5)) }
        moved.withLock { $0 = true }
        await harness.session.pause(reason: "takeover")
        await harness.session.resume()
        _ = try await run.value.get()
        #expect(await planner.requests.count == 3)
        #expect(await driver.attempts == 1)
    }

    @Test("Another app after a Return is questioned first; one the person steers to is used", .timeLimit(.minutes(1)))
    func appsZeusDidNotOpen() async throws {
        let submit = ToolCallPayload(name: "type_text", argumentsJSON: #"{"text":"first","submit":true}"#)
        let type = ToolCallPayload(name: "type_text", argumentsJSON: #"{"text":"private path"}"#)
        let openNotes = ToolCallPayload(name: "open_app", argumentsJSON: #"{"name":"Notes"}"#)
        for (replies, typed) in [([submit, type, doneCall], 0), ([submit, type, type, doneCall], 1), ([submit, openNotes, type, doneCall], 1)] {
            let driver = DryRunInputDriver()
            let reads = OSAllocatedUnfairLock(initialState: false)
            let harness = try makeHarness(
                planner: RecordingPlanner(replies: replies.map { response([$0]) }),
                inputDriver: LineDriver(base: driver, submitted: reads),
                contextProvider: { _ in
                    AccessibilitySnapshot(windowContext: reads.withLock { $0 } ? Self.otherApp : Self.textEdit, elements: [])
                },
                keyboardFocusEnsurer: { _ in true },
                configure: { $0.includeAccessibilityContext = true }
            )
            defer { try? FileManager.default.removeItem(at: harness.directory) }
            _ = try await harness.session.run(autoDenyConfirmations: true).get()
            #expect(await driver.recordedOperations.filter { $0.contains("private path") }.count == typed)
        }
    }

    @Test("The history database keeps pauses")
    func historyKeepsPauses() async throws {
        let harness = try makeHarness(planner: RecordingPlanner(replies: [response([doneCall])]))
        defer { try? FileManager.default.removeItem(at: harness.directory) }
        _ = await harness.session.run(autoDenyConfirmations: true)
        var transcript = try #require(await harness.session.lastTranscript)
        transcript.pauses = [SessionPause(resumedAt: "2026-01-01T00:00:09.000Z", reason: "takeover")]
        let store = try SQLiteHistoryStore(url: harness.directory.appendingPathComponent("pauses.sqlite3"))
        try store.upsert(transcript)
        #expect(try store.transcript(sessionID: transcript.sessionID).pauses == transcript.pauses)
        transcript.pauses = []
        try store.upsert(transcript)
        #expect(try store.transcript(sessionID: transcript.sessionID).pauses.isEmpty)
    }

    @Test("Pauses are saved in the session record, closed by resume")
    func pauseIntervalsArePersisted() async throws {
        let planner = RecordingPlanner(
            replies: [response([clickCall]), response([doneCall])],
            blockFirst: true
        )
        let harness = try makeHarness(planner: planner)
        defer { try? FileManager.default.removeItem(at: harness.directory) }

        let run = Task { _ = await harness.session.run(autoDenyConfirmations: true) }
        try await waitForRequestCount(planner, 1)
        await harness.session.pause(reason: "test pause")
        await planner.release()
        await harness.session.resume()
        await run.value

        let transcript = try #require(await harness.session.lastTranscript)
        let pause = try #require(transcript.pauses.first)
        #expect(transcript.pauses.count == 1)
        #expect(pause.reason == "test pause")
        #expect(pause.resumedAt != nil)

        let decoded = try JSONDecoder().decode(SessionTranscript.self, from: JSONEncoder().encode(transcript))
        #expect(decoded.pauses == transcript.pauses)
    }

    private static let editor = WindowContextSnapshot(
        frontmostAppName: "Editor", frontmostBundleID: "com.example.editor", frontmostPID: 4242, windowNumber: 9
    )

    private func typingHarness(
        _ planner: RecordingPlanner, focus: @escaping @Sendable (Int32) async -> Bool
    ) throws -> SessionHarness {
        try makeHarness(
            planner: planner,
            contextProvider: { _ in AccessibilitySnapshot(windowContext: Self.editor, elements: []) },
            keyboardFocusEnsurer: focus,
            configure: { $0.includeAccessibilityContext = true }
        )
    }

    private func typingPlanner() -> RecordingPlanner {
        let typeCall = ToolCallPayload(name: "type_text", argumentsJSON: #"{"text":"private path"}"#)
        return RecordingPlanner(replies: [response([typeCall]), response([doneCall])])
    }

    @Test("Keys are never sent while Zeus itself holds keyboard focus", .timeLimit(.minutes(1)), arguments: [true, false])
    func keysWaitForTheTargetApp(reclaimed: Bool) async throws {
        let gate = FocusGate()
        let harness = try typingHarness(typingPlanner()) { pid in
            await gate.record(pid)
            return reclaimed
        }
        defer { try? FileManager.default.removeItem(at: harness.directory) }

        let run = Task { _ = await harness.session.run(autoDenyConfirmations: true) }
        if !reclaimed {
            for await event in harness.session.events {
                if case .paused = event { break }
            }
            await harness.session.emergencyStop(reason: "test over")
        }
        await run.value

        #expect(await gate.pids.first == 4242)
        let typed = await harness.driver.recordedOperations.contains { $0.contains("private path") }
        #expect(typed == reclaimed)
        let pauses = try #require(await harness.session.lastTranscript).pauses
        #expect(pauses.isEmpty == reclaimed)
        #expect(reclaimed || pauses.first?.reason.contains("Editor") == true)
    }

    @Test("Steering while focus is being reclaimed drops the old keys and replans", .timeLimit(.minutes(1)))
    func steeringDuringFocusCheckReplans() async throws {
        let gate = FocusGate()
        let planner = typingPlanner()
        let harness = try typingHarness(planner) { await gate.hold($0) }
        defer { try? FileManager.default.removeItem(at: harness.directory) }

        let run = Task { _ = await harness.session.run(autoDenyConfirmations: true) }
        try await gate.waitUntilAsked()
        await harness.session.steer("do not type that")
        await gate.release(true)
        await run.value

        #expect(await planner.requests.count == 2)
        #expect(await !harness.driver.recordedOperations.contains { $0.contains("private path") })
    }

    @Test("Pausing and resuming while focus is being reclaimed replans", .timeLimit(.minutes(1)))
    func pauseDuringFocusCheckReplans() async throws {
        let gate = FocusGate()
        let planner = typingPlanner()
        let harness = try typingHarness(planner) { pid in
            await gate.record(pid)
            do { try await Task.sleep(for: .seconds(20)) } catch { await gate.noteCancelled() }
            return true
        }
        defer { try? FileManager.default.removeItem(at: harness.directory) }

        let run = Task { _ = await harness.session.run(autoDenyConfirmations: true) }
        try await gate.waitUntilAsked()
        await harness.session.pause(reason: "takeover")
        await harness.session.resume()
        await run.value

        #expect(await planner.requests.count == 2)
        #expect(await !harness.driver.recordedOperations.contains { $0.contains("private path") })
        #expect(try #require(await harness.session.lastTranscript).pauses.map(\.reason) == ["takeover"])
        #expect(await gate.wasCancelled)
    }

    @Test("Cancelling while focus is being reclaimed ends the run instead of pausing it", .timeLimit(.minutes(1)))
    func cancelDuringFocusCheckEnds() async throws {
        let gate = FocusGate()
        let harness = try typingHarness(typingPlanner()) { pid in
            await gate.record(pid)
            do { try await Task.sleep(for: .seconds(20)) } catch { await gate.noteCancelled() }
            return false
        }
        defer { try? FileManager.default.removeItem(at: harness.directory) }

        let run = Task { _ = await harness.session.run(autoDenyConfirmations: true) }
        try await gate.waitUntilAsked()
        run.cancel()
        await run.value

        #expect(await !harness.driver.recordedOperations.contains { $0.contains("private path") })
        #expect(try #require(await harness.session.lastTranscript).pauses.isEmpty)
        #expect(await gate.wasCancelled)
    }

    @Test("Steering a direct shortcut also drops the plan prepared before the steering", .timeLimit(.minutes(1)))
    func steeringShortcutDropsPreparedPlan() async throws {
        let gate = FocusGate()
        let frame = try await SyntheticScreenCapture().capture(maxDimension: 960, blackoutBundleIDs: [])
        let planner = RecordingPlanner(replies: [response([doneCall])])
        let harness = try makeHarness(
            planner: planner,
            keyboardFocusEnsurer: { await gate.hold($0) },
            goal: "paste",
            prefetchedPlan: SpeculativePreplan(
                transcript: "paste", normalizedClause: "paste", frame: frame, frameEpoch: 0,
                actions: [.scroll(target: nil, deltaX: 0, deltaY: 77)], modelUsed: "mock"
            ),
            configure: { $0.fastCommandRoutingEnabled = true }
        )
        defer { try? FileManager.default.removeItem(at: harness.directory) }

        let run = Task { _ = await harness.session.run(autoDenyConfirmations: true) }
        try await gate.waitUntilAsked()
        await harness.session.steer("do something else")
        await gate.release(true)
        await run.value

        #expect(await planner.requests.count == 1)
        #expect(await harness.driver.recordedOperations.isEmpty)
    }

    @Test("Text is not pasted into Notification Center", .timeLimit(.minutes(1)))
    func pasteIsRefusedInNotificationCenter() async throws {
        let open = ToolCallPayload(name: "open_notification_center", argumentsJSON: "{}")
        let paste = ToolCallPayload(name: "paste", argumentsJSON: #"{"text":"private path"}"#)
        let harness = try makeHarness(
            planner: RecordingPlanner(replies: [response([open]), response([paste]), response([doneCall])])
        )
        defer { try? FileManager.default.removeItem(at: harness.directory) }
        _ = await harness.session.run(autoDenyConfirmations: true)

        let actions = try #require(await harness.session.lastTranscript).steps.map(\.actionSummary)
        #expect(actions.contains { $0.contains("paste") })
        #expect(await !harness.driver.recordedOperations.contains { $0.contains("private path") })
    }

    @Test("A pause never records the name of a protected app", .timeLimit(.minutes(1)))
    func pauseReasonHidesProtectedApp() async throws {
        let planner = typingPlanner()
        let vault = WindowContextSnapshot(
            frontmostAppName: "Secret Vault", frontmostBundleID: "com.example.secret", frontmostPID: 77, windowNumber: 3
        )
        let reads = OSAllocatedUnfairLock(initialState: 0)
        let harness = try makeHarness(
            planner: planner,
            contextProvider: { _ in
                let isFirst = reads.withLock { $0 += 1; return $0 == 1 }
                return AccessibilitySnapshot(windowContext: isFirst ? Self.editor : vault, elements: [])
            },
            configure: {
                $0.includeAccessibilityContext = true
                $0.privacyBlackoutBundleIDs = ["com.example.secret"]
            }
        )
        defer { try? FileManager.default.removeItem(at: harness.directory) }

        let run = Task { _ = await harness.session.run(autoDenyConfirmations: true) }
        for await event in harness.session.events {
            if case .paused = event { break }
            if case .completed = event { break }
        }
        await harness.session.emergencyStop(reason: "test over")
        await run.value

        let pause = try #require(await harness.session.lastTranscript?.pauses.first)
        #expect(!pause.reason.lowercased().contains("secret"))
        #expect(pause.reason.contains("protected app"))
    }

    @Test("Direct shortcuts also wait for the target app", .timeLimit(.minutes(1)), arguments: [true, false])
    func fastShortcutsWaitForTheTargetApp(reclaimed: Bool) async throws {
        let gate = FocusGate()
        let harness = try makeHarness(
            planner: typingPlanner(),
            contextProvider: { _ in AccessibilitySnapshot(windowContext: Self.editor, elements: []) },
            keyboardFocusEnsurer: { pid in
                await gate.record(pid)
                return reclaimed
            },
            goal: "paste",
            configure: { $0.fastCommandRoutingEnabled = true }
        )
        defer { try? FileManager.default.removeItem(at: harness.directory) }
        _ = await harness.session.run(autoDenyConfirmations: true)

        #expect(await gate.pids.count == 1)
        #expect(await harness.driver.recordedOperations.contains { $0.contains("hotkey") } == reclaimed)
    }

    @Test("A session record saved before pauses existed still loads")
    func legacyRecordWithoutPausesDecodes() throws {
        let legacy = #"{"sessionID":"a","goal":"g","provider":"demo","model":"m","interactionMode":"act","reviewMode":"safe","startedAt":"2026-01-01T00:00:00Z","outcome":"completed"}"#
        let transcript = try JSONDecoder().decode(SessionTranscript.self, from: Data(legacy.utf8))
        #expect(transcript.pauses.isEmpty)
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
