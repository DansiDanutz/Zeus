import CoreGraphics
import Foundation
import Testing
@testable import ZeusBrain
@testable import ZeusCore
@testable import ZeusDesktop
@testable import ZeusUI

private final class V263MockBackend: LiveMultimodalBackend, @unchecked Sendable {
    let backendName = "mock-live-v263"
    let maxVideoFPS: Double = 1.0
    let audioSampleRate: Int = 16_000
    let events: AsyncStream<LiveMultimodalEvent>
    private let continuation: AsyncStream<LiveMultimodalEvent>.Continuation
    private let lock = NSLock()
    private(set) var toolResponses: [(callID: String, name: String, json: String)] = []

    init() {
        var cont: AsyncStream<LiveMultimodalEvent>.Continuation!
        events = AsyncStream { cont = $0 }
        continuation = cont
    }

    func emit(_ event: LiveMultimodalEvent) {
        continuation.yield(event)
    }

    func connect(interactionMode: InteractionMode, speakAudio: Bool) async throws {
        continuation.yield(.connected(backend: backendName))
    }

    func sendAudioPCM16(_ pcmData: Data, sampleRate: Int) async {}
    func sendVideoFrame(_ jpegData: Data) async {}
    func sendText(_ text: String) async {}

    func sendToolResponse(callID: String, name: String, responseJSON: String) async {
        lock.withLock { toolResponses.append((callID, name, responseJSON)) }
    }

    func disconnect() async {
        continuation.finish()
    }

    func recordedResponses() -> [(callID: String, name: String, json: String)] {
        lock.withLock { toolResponses }
    }
}

private actor V263RecordingInputDriver: DesktopInputDriver {
    private(set) var clickCount = 0

    func move(to point: CGPoint) async throws {}
    func click(at point: CGPoint, button: MouseButton, clicks: Int) async throws { clickCount += 1 }
    func holdMouse(button: MouseButton) async throws {}
    func releaseMouse(button: MouseButton) async throws {}
    func releaseAllHeld() async {}
    func drag(from start: CGPoint, to end: CGPoint) async throws {}
    func scroll(at point: CGPoint?, deltaX: Double, deltaY: Double) async throws {}
    func typeText(_ text: String, submit: Bool) async throws {}
    func hotkey(_ keys: [String]) async throws {}
    func openApp(_ name: String) async throws {}
    func openURL(_ urlString: String) async throws {}
    func spotlight(_ query: String) async throws {}
    func pasteText(_ text: String) async throws {}
}

private actor V263SequentialCapturer: ScreenCapturing {
    private let frames: [CapturedFrame]
    private var index = 0

    init(frames: [CapturedFrame]) {
        self.frames = frames
    }

    func capture(maxDimension: Int, blackoutBundleIDs: [String]) async throws -> CapturedFrame {
        frames[min(index, max(0, frames.count - 1))]
    }

    func invalidateCachedFrame() async {
        index = min(index + 1, max(0, frames.count - 1))
    }
}

private actor V263RingBufferCapturer: ScreenCapturing {
    private let capacity: Int
    private var samples: [RawFrameSample] = []

    init(capacity: Int = 16) {
        self.capacity = capacity
    }

    func push(_ sample: RawFrameSample) {
        samples.append(sample)
        if samples.count > capacity {
            samples.removeFirst(samples.count - capacity)
        }
    }

    func capture(maxDimension: Int, blackoutBundleIDs: [String]) async throws -> CapturedFrame {
        try makeV263Frame(highlightRect: nil)
    }

    func latestNormalizedDifference(fromEpoch baselineEpoch: UInt64) async -> (delta: Double, changedTileFraction: Double)? {
        guard baselineEpoch > 0, let latest = samples.last, latest.epoch > baselineEpoch else {
            return nil
        }
        let baseline = samples.first(where: { $0.epoch == baselineEpoch }) ?? samples.first!
        return (
            FrameLumaFingerprint.normalizedMeanAbsoluteDifference(baseline.luma, latest.luma),
            FrameLumaFingerprint.tileChangeFraction(baseline.luma, latest.luma)
        )
    }

    func latestNormalizedDifference(
        fromLuma baselineLuma: [UInt8],
        afterEpoch: UInt64
    ) async -> (delta: Double, changedTileFraction: Double)? {
        LiveScreenStream.computeNormalizedDifference(
            baselineLuma: baselineLuma,
            latestSample: samples.last,
            afterEpoch: afterEpoch
        )
    }

    func latestLumaFingerprint() async -> (luma: [UInt8], epoch: UInt64)? {
        guard let latest = samples.last else { return nil }
        return (latest.luma, latest.epoch)
    }
}

private func makeV263Frame(highlightRect: CGRect?) throws -> CapturedFrame {
    let width = 320
    let height = 200
    let geometry = DisplayGeometry(
        displayID: 1,
        logicalOriginX: 0,
        logicalOriginY: 0,
        logicalWidth: 1440,
        logicalHeight: 900,
        pixelWidth: 2880,
        pixelHeight: 1800,
        backingScaleFactor: 2.0,
        imageWidth: width,
        imageHeight: height
    )
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        throw ScreenCaptureError.encodingFailed
    }
    ctx.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    if let rect = highlightRect {
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(rect)
    }
    guard let image = ctx.makeImage() else {
        throw ScreenCaptureError.encodingFailed
    }
    return CapturedFrame(
        geometry: geometry,
        imageData: Data(),
        mimeType: "image/jpeg",
        cgImage: image,
        thumbnail16x16: [UInt8](repeating: 0, count: 256)
    )
}

@Suite("UX safety 2.6.3", .serialized)
struct UXSafetyV263Tests {
    @MainActor
    private static func makeController(tempDir: URL) -> AppController {
        var config = ZeusConfig()
        config.provider = .demo
        config.interactionMode = .act
        config.reviewMode = .safe
        config.remoteDesktop.enabled = false
        let store = ConfigStore(configURL: tempDir.appendingPathComponent("config.json"))
        try? store.save(config)
        return AppController(configStore: store)
    }

    private static func makeConfig() -> ZeusConfig {
        var config = ZeusConfig()
        config.provider = .demo
        config.interactionMode = .act
        config.reviewMode = .safe
        config.remoteDesktop.enabled = false
        return config
    }

    @Test("A pending approval disarms TakeoverGuard")
    @MainActor
    func pendingApprovalDisarmsTakeoverGuard() {
        #expect(!AppController.shouldActivateTakeoverGuard(
            isRunning: true, isPaused: false, isLiveVoiceMode: false,
            hasLiveCoordinator: false, interactionMode: .act, reviewMode: .safe,
            hasPendingPrompt: true
        ))
        #expect(AppController.shouldActivateTakeoverGuard(
            isRunning: true, isPaused: false, isLiveVoiceMode: false,
            hasLiveCoordinator: false, interactionMode: .act, reviewMode: .safe,
            hasPendingPrompt: false
        ))
        #expect(AppController.shouldActivateTakeoverGuard(
            isRunning: true, isPaused: false, isLiveVoiceMode: false,
            hasLiveCoordinator: false, interactionMode: .act, reviewMode: .safe,
            hasPendingPrompt: true, hasUnrelatedActiveProducers: true
        ))
    }

    @Test("Concurrent lanes keep takeover protection for lanes not owning the pending prompt")
    @MainActor
    func concurrentLanesKeepTakeoverProtectionForUnrelatedLanes() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zeus-v263-lanes-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let controller = Self.makeController(tempDir: dir)
        var guardArmedStates: [Bool] = []
        controller.onAgentActiveChanged = { guardArmedStates.append($0) }

        let makeSession = { (goal: String) -> AgentSession in
            AgentSession(
                goal: goal,
                config: Self.makeConfig(),
                planner: DemoScriptedClient(),
                capturer: SyntheticScreenCapture(),
                inputDriver: V263RecordingInputDriver()
            )
        }
        let laneA = makeSession("lane A")
        let laneB = makeSession("lane B")
        controller.installActiveLaneForTesting(id: "lane-a", session: laneA)
        controller.installActiveLaneForTesting(id: "lane-b", session: laneB)

        controller.setConfirmationOwnerForTesting(laneA)
        controller.presentConfirmation(
            step: 1,
            action: .click(target: .elementID(1), button: .left, clicks: 1),
            reason: "Confirm lane A",
            armDelayMs: 0
        )
        #expect(guardArmedStates.last == true)

        controller.handleHumanTakeover()
        #expect(controller.isLanePausedForTesting(id: "lane-b") == true)
        #expect(controller.isLanePausedForTesting(id: "lane-a") == false)
        #expect(controller.isPaused == false)
        #expect(controller.pendingConfirmation != nil)
        #expect(guardArmedStates.last == false)

        // When lane A finishes, aggregate isPaused must recompute to true so lane B isn't stranded.
        controller.removeActiveLaneForTesting(id: "lane-a")
        #expect(controller.isPaused == true)
    }

    @Test("Task-lane confirmation keeps takeover protection for an independently acting Live Voice coordinator")
    @MainActor
    func taskLaneConfirmationKeepsLiveCoordinatorProtected() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zeus-v263-lane-live-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let controller = Self.makeController(tempDir: dir)
        var guardArmedStates: [Bool] = []
        controller.onAgentActiveChanged = { guardArmedStates.append($0) }

        let laneA = AgentSession(
            goal: "lane A",
            config: Self.makeConfig(),
            planner: DemoScriptedClient(),
            capturer: SyntheticScreenCapture(),
            inputDriver: V263RecordingInputDriver()
        )
        let backend = V263MockBackend()
        let coordinator = LiveMultimodalCoordinator(
            backend: backend,
            capturer: SyntheticScreenCapture(),
            inputDriver: V263RecordingInputDriver(),
            config: controller.config,
            snapshotProvider: { _ in AccessibilitySnapshot(windowContext: WindowContextSnapshot(), elements: []) },
            closeButtonInspector: { _ in nil }
        )
        controller.installActiveLaneForTesting(id: "lane-a", session: laneA)
        controller.installLiveCoordinatorForTesting(coordinator)
        controller.isLiveVoiceMode = true
        controller.isListeningVoice = true
        controller.setLiveCoordinatorActingForTesting(true)

        controller.setConfirmationOwnerForTesting(laneA)
        controller.presentConfirmation(
            step: 1,
            action: .click(target: .elementID(1), button: .left, clicks: 1),
            reason: "Confirm lane A",
            armDelayMs: 0
        )
        #expect(guardArmedStates.last == true)

        controller.handleHumanTakeover()
        #expect(controller.isLiveCoordinatorActingForTesting == false)
        #expect(controller.isLanePausedForTesting(id: "lane-a") == false)
        #expect(controller.pendingConfirmation != nil)
        #expect(guardArmedStates.last == false)

        await coordinator.stop()
    }

    @Test("AppController ignores takeover during confirmation and 350ms post-approval grace, cleared by emergencyStop")
    @MainActor
    func confirmationLifecycleAndPostApprovalGrace() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zeus-v263-confirm-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let controller = Self.makeController(tempDir: dir)
        var guardArmedStates: [Bool] = []
        controller.onAgentActiveChanged = { guardArmedStates.append($0) }

        let backend = V263MockBackend()
        let driver = V263RecordingInputDriver()
        let coordinator = LiveMultimodalCoordinator(
            backend: backend,
            capturer: SyntheticScreenCapture(),
            inputDriver: driver,
            config: controller.config,
            snapshotProvider: { _ in AccessibilitySnapshot(windowContext: WindowContextSnapshot(), elements: []) },
            closeButtonInspector: { _ in nil }
        )
        controller.installLiveCoordinatorForTesting(coordinator)
        controller.isLiveVoiceMode = true
        controller.isListeningVoice = true
        controller.setLiveCoordinatorActingForTesting(true)
        #expect(guardArmedStates.last == true)

        controller.presentConfirmation(
            step: 1,
            action: .click(target: .elementID(1), button: .left, clicks: 1),
            reason: "Confirm test action",
            armDelayMs: 0
        )
        #expect(guardArmedStates.last == false)

        // Takeover while confirmation is visible must be ignored.
        controller.handleHumanTakeover()
        #expect(controller.isLiveCoordinatorActingForTesting == true)

        // Approving activates the 350ms grace window against trailing mouse drift.
        controller.approveConfirmation(sessionWide: false, fromUserClick: false)
        #expect(guardArmedStates.last == true)
        let approvedAt = ContinuousClock.now
        controller.handleHumanTakeover(now: approvedAt)
        #expect(controller.isLiveCoordinatorActingForTesting == true)

        // After 400ms, takeover cancels normally.
        controller.handleHumanTakeover(now: approvedAt + .milliseconds(400))
        #expect(controller.isLiveCoordinatorActingForTesting == false)

        // emergencyStop(endLiveSession: false) clears the post-approval grace window immediately.
        controller.setLiveCoordinatorActingForTesting(true)
        controller.presentConfirmation(
            step: 2,
            action: .click(target: .elementID(1), button: .left, clicks: 1),
            reason: "Confirm second action",
            armDelayMs: 0
        )
        controller.approveConfirmation(sessionWide: false, fromUserClick: false)
        let secondApprovedAt = ContinuousClock.now
        controller.emergencyStop(endLiveSession: false)
        controller.setLiveCoordinatorActingForTesting(true)
        controller.handleHumanTakeover(now: secondApprovedAt)
        #expect(controller.isLiveCoordinatorActingForTesting == false)

        await coordinator.stop()
    }

    @Test("Target stability allows benign title drift while blocking hijacks, years, destructive dialogs, and focus/label changes")
    func targetStabilityIsScopedSafely() {
        let baseNotes = WindowContextSnapshot(
            frontmostBundleID: "com.apple.Notes",
            windowTitle: "Draft",
            focusedRole: "AXTextArea",
            focusedElementLabel: "Body"
        )
        let editedNotes = WindowContextSnapshot(
            frontmostBundleID: "com.apple.Notes",
            windowTitle: "Draft — Edited",
            focusedRole: "AXTextArea",
            focusedElementLabel: "Body"
        )
        #expect(SafetyGate.targetIsStable(
            action: .paste(text: "draft"),
            expected: baseNotes,
            current: editedNotes
        ))

        let mailBefore = WindowContextSnapshot(
            frontmostBundleID: "com.apple.mail",
            windowTitle: "Inbox (3) - Mail",
            focusedRole: "AXTextField",
            focusedElementLabel: "Search"
        )
        let mailAfter = WindowContextSnapshot(
            frontmostBundleID: "com.apple.mail",
            windowTitle: "Inbox (4) - Mail",
            focusedRole: "AXTextField",
            focusedElementLabel: "Search"
        )
        #expect(SafetyGate.targetIsStable(
            action: .typeText(text: "invoice", submit: false),
            expected: mailBefore,
            current: mailAfter
        ))

        let slackBefore = WindowContextSnapshot(
            frontmostBundleID: "com.tinyspeck.slackmacgap",
            windowTitle: "Slack",
            focusedRole: "AXTextField",
            focusedElementLabel: "Message"
        )
        let slackAfter = WindowContextSnapshot(
            frontmostBundleID: "com.tinyspeck.slackmacgap",
            windowTitle: "(2) Slack",
            focusedRole: "AXTextField",
            focusedElementLabel: "Message"
        )
        #expect(SafetyGate.targetIsStable(
            action: .typeText(text: "hello", submit: false),
            expected: slackBefore,
            current: slackAfter
        ))

        // Focus change on the same title must fail.
        let focusChanged = WindowContextSnapshot(
            frontmostBundleID: "com.apple.Notes",
            windowTitle: "Draft",
            focusedRole: "AXTextArea",
            focusedElementLabel: "Title"
        )
        #expect(!SafetyGate.targetIsStable(
            action: .paste(text: "draft"),
            expected: baseNotes,
            current: focusChanged
        ))

        // Cross-tab/cross-window switch with identical focusedElementLabel must fail.
        let googleDocs = WindowContextSnapshot(
            frontmostBundleID: "com.google.Chrome",
            windowTitle: "Google Docs",
            focusedRole: "AXTextField",
            focusedElementLabel: "Search"
        )
        let bankWire = WindowContextSnapshot(
            frontmostBundleID: "com.google.Chrome",
            windowTitle: "Bank Wire",
            focusedRole: "AXTextField",
            focusedElementLabel: "Search"
        )
        #expect(!SafetyGate.targetIsStable(
            action: .typeText(text: "100", submit: false),
            expected: googleDocs,
            current: bankWire
        ))

        // 4-digit year switch must fail (years are not unread badges).
        let report2025 = WindowContextSnapshot(
            frontmostBundleID: "com.apple.Preview",
            windowTitle: "Report (2025)",
            focusedRole: "AXTextField",
            focusedElementLabel: "Search"
        )
        let report2026 = WindowContextSnapshot(
            frontmostBundleID: "com.apple.Preview",
            windowTitle: "Report (2026)",
            focusedRole: "AXTextField",
            focusedElementLabel: "Search"
        )
        #expect(!SafetyGate.targetIsStable(
            action: .typeText(text: "total", submit: false),
            expected: report2025,
            current: report2026
        ))

        // Short numeric document/tab identifiers must NOT be stripped outside verified badge contexts.
        let nonBadgePairs: [(bundleID: String, expected: String, current: String)] = [
            ("com.example.Editor", "Invoice (1) - Editor", "Invoice (2) - Editor"),
            ("com.example.Editor", "Invoice (1)", "Invoice (2)"),
            ("com.apple.Preview", "(1) Invoice.pdf", "(2) Invoice.pdf"),
            ("com.google.Chrome", "Invoice (1) - Google Chrome", "Invoice (2) - Google Chrome"),
            ("com.google.Chrome", "(1) Invoice - Google Chrome", "(2) Invoice - Google Chrome"),
            ("com.google.Chrome", "Updates (1) - Google Chrome", "Updates (2) - Google Chrome"),
            ("com.apple.Preview", "(1) Mail Policy.pdf", "(2) Mail Policy.pdf"),
            ("com.google.Chrome", "(1) Mail Policy.pdf", "(2) Mail Policy.pdf"),
            ("com.google.Chrome", "Report - Google Chrome", "report - Google Chrome"),
        ]
        for pair in nonBadgePairs {
            let lhs = WindowContextSnapshot(
                frontmostBundleID: pair.bundleID,
                windowTitle: pair.expected,
                focusedRole: "AXTextField",
                focusedElementLabel: "Search"
            )
            let rhs = WindowContextSnapshot(
                frontmostBundleID: pair.bundleID,
                windowTitle: pair.current,
                focusedRole: "AXTextField",
                focusedElementLabel: "Search"
            )
            #expect(!SafetyGate.targetIsStable(
                action: .typeText(text: "100", submit: false),
                expected: lhs,
                current: rhs
            ))
        }

        // Case-insensitive suffix stripping still matches while base-title case stays strict.
        #expect(SafetyGate.targetIsStable(
            action: .paste(text: "draft"),
            expected: baseNotes,
            current: WindowContextSnapshot(
                frontmostBundleID: "com.apple.Notes",
                windowTitle: "Draft — EDITED",
                focusedRole: "AXTextArea",
                focusedElementLabel: "Body"
            )
        ))

        // Verified messaging/mail title in a browser still tolerates a leading unread badge.
        let gmailBefore = WindowContextSnapshot(
            frontmostBundleID: "com.google.Chrome",
            windowTitle: "Gmail",
            focusedRole: "AXTextField",
            focusedElementLabel: "Search"
        )
        let gmailAfter = WindowContextSnapshot(
            frontmostBundleID: "com.google.Chrome",
            windowTitle: "(5) Gmail",
            focusedRole: "AXTextField",
            focusedElementLabel: "Search"
        )
        #expect(SafetyGate.targetIsStable(
            action: .typeText(text: "receipt", submit: false),
            expected: gmailBefore,
            current: gmailAfter
        ))

        // Newly surfaced destructive dialog must fail even when the click label matches.
        let settings = WindowContextSnapshot(
            frontmostBundleID: "com.apple.systempreferences",
            windowTitle: "Settings",
            focusedRole: "AXButton",
            focusedElementLabel: "OK"
        )
        let deleteAccount = WindowContextSnapshot(
            frontmostBundleID: "com.apple.systempreferences",
            windowTitle: "Delete Account",
            focusedRole: "AXButton",
            focusedElementLabel: "OK"
        )
        #expect(!SafetyGate.targetIsStable(
            action: .click(target: .elementID(1), button: .left, clicks: 1),
            expected: settings,
            current: deleteAccount,
            originalLabel: "OK",
            currentLabel: "OK"
        ))

        // Changed click label must fail even on benign title drift.
        #expect(!SafetyGate.targetIsStable(
            action: .click(target: .elementID(1), button: .left, clicks: 1),
            expected: baseNotes,
            current: editedNotes,
            originalLabel: "Send",
            currentLabel: "Delete"
        ))
    }

    @Test("LiveMultimodalCoordinator executes past a corner clock update but aborts on broad layout mutation")
    func liveCoordinatorMidBatchUsesTileGuard() async throws {
        let baseFrame = try makeV263Frame(highlightRect: nil)
        let clockCornerFrame = try makeV263Frame(highlightRect: CGRect(x: 0, y: 0, width: 24, height: 16))
        let layoutShiftFrame = try makeV263Frame(highlightRect: CGRect(x: 0, y: 0, width: 320, height: 110))

        // Case 1: small corner clock change (< 37.5% tiles) lets both steps execute.
        let cornerBackend = V263MockBackend()
        let cornerDriver = V263RecordingInputDriver()
        let cornerCoordinator = LiveMultimodalCoordinator(
            backend: cornerBackend,
            capturer: V263SequentialCapturer(frames: [baseFrame, clockCornerFrame]),
            inputDriver: cornerDriver,
            config: Self.makeConfig(),
            snapshotProvider: { _ in AccessibilitySnapshot(windowContext: WindowContextSnapshot(), elements: []) },
            closeButtonInspector: { _ in nil }
        )
        try await cornerCoordinator.start()
        cornerBackend.emit(.toolCall(LiveToolCallPayload(
            id: "batch-clock",
            name: "act",
            lines: ["click 200 200", "click 300 300"]
        )))
        let clockDeadline = ContinuousClock.now.advanced(by: .seconds(15))
        while cornerBackend.recordedResponses().isEmpty && ContinuousClock.now < clockDeadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        let clockResp = try #require(cornerBackend.recordedResponses().first(where: { $0.callID == "batch-clock" }))
        let clockJSON = try #require(JSONSerialization.jsonObject(with: Data(clockResp.json.utf8)) as? [String: Any])
        #expect(clockJSON["ok"] as? Bool == true)
        #expect(clockJSON["executed"] as? Int == 2)
        #expect(await cornerDriver.clickCount == 2)
        await cornerCoordinator.stop()

        // Case 2: broad layout shift (>= 37.5% tiles and >= 0.08 delta) aborts step 2.
        let shiftBackend = V263MockBackend()
        let shiftDriver = V263RecordingInputDriver()
        let shiftCoordinator = LiveMultimodalCoordinator(
            backend: shiftBackend,
            capturer: V263SequentialCapturer(frames: [baseFrame, layoutShiftFrame]),
            inputDriver: shiftDriver,
            config: Self.makeConfig(),
            snapshotProvider: { _ in AccessibilitySnapshot(windowContext: WindowContextSnapshot(), elements: []) },
            closeButtonInspector: { _ in nil }
        )
        try await shiftCoordinator.start()
        shiftBackend.emit(.toolCall(LiveToolCallPayload(
            id: "batch-shift",
            name: "act",
            lines: ["click 200 200", "click 300 300"]
        )))
        let shiftDeadline = ContinuousClock.now.advanced(by: .seconds(15))
        while shiftBackend.recordedResponses().isEmpty && ContinuousClock.now < shiftDeadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        let shiftResp = try #require(shiftBackend.recordedResponses().first(where: { $0.callID == "batch-shift" }))
        let shiftJSON = try #require(JSONSerialization.jsonObject(with: Data(shiftResp.json.utf8)) as? [String: Any])
        #expect(shiftJSON["ok"] as? Bool == false)
        #expect(shiftJSON["executed"] as? Int == 1)
        #expect(shiftJSON["error"] as? String == "Aborted after mid-batch screen mutation")
        #expect(await shiftDriver.clickCount == 1)
        await shiftCoordinator.stop()

        // Case 3: large localized overlay (4/16 tiles, delta = 0.25) also aborts step 2.
        let overlayFrame = try makeV263Frame(highlightRect: CGRect(x: 0, y: 0, width: 320, height: 50))
        let overlayBackend = V263MockBackend()
        let overlayDriver = V263RecordingInputDriver()
        let overlayCoordinator = LiveMultimodalCoordinator(
            backend: overlayBackend,
            capturer: V263SequentialCapturer(frames: [baseFrame, overlayFrame]),
            inputDriver: overlayDriver,
            config: Self.makeConfig(),
            snapshotProvider: { _ in AccessibilitySnapshot(windowContext: WindowContextSnapshot(), elements: []) },
            closeButtonInspector: { _ in nil }
        )
        try await overlayCoordinator.start()
        overlayBackend.emit(.toolCall(LiveToolCallPayload(
            id: "batch-overlay",
            name: "act",
            lines: ["click 200 200", "click 300 300"]
        )))
        let overlayDeadline = ContinuousClock.now.advanced(by: .seconds(15))
        while overlayBackend.recordedResponses().isEmpty && ContinuousClock.now < overlayDeadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        let overlayResp = try #require(overlayBackend.recordedResponses().first(where: { $0.callID == "batch-overlay" }))
        let overlayJSON = try #require(JSONSerialization.jsonObject(with: Data(overlayResp.json.utf8)) as? [String: Any])
        #expect(overlayJSON["ok"] as? Bool == false)
        #expect(overlayJSON["executed"] as? Int == 1)
        #expect(overlayJSON["error"] as? String == "Aborted after mid-batch screen mutation")
        #expect(await overlayDriver.clickCount == 1)
        await overlayCoordinator.stop()
    }

    @Test("openApp settle wait uses the preserved pre-action fingerprint even after ring-buffer eviction")
    func openAppSettleUsesPreservedPreActionFingerprintAfterEviction() async throws {
        let darkFrame = try makeV263Frame(highlightRect: nil)
        let darkImage = try #require(darkFrame.cgImage)
        let brightFrame = try makeV263Frame(highlightRect: CGRect(x: 0, y: 0, width: 320, height: 200))
        let brightImage = try #require(brightFrame.cgImage)

        // Push epoch 1 (pre-action dark), then 20 painted frames so epoch 1 is evicted from the 16-sample ring.
        let paintedCapturer = V263RingBufferCapturer(capacity: 16)
        await paintedCapturer.push(RawFrameSample(epoch: 1, cgImage: darkImage, baseGeometry: darkFrame.geometry))
        for epoch in UInt64(2)...UInt64(21) {
            await paintedCapturer.push(RawFrameSample(epoch: epoch, cgImage: brightImage, baseGeometry: brightFrame.geometry))
        }
        let evictedEpochDiff = await paintedCapturer.latestNormalizedDifference(fromEpoch: 1)
        #expect(evictedEpochDiff?.delta == 0.0)
        #expect(await AgentSession.openAppSettleMaxWaitMs(
            preActionCGImage: darkImage,
            turnBaselineEpoch: 1,
            capturer: paintedCapturer
        ) == 120)

        // When subsequent frames remain unchanged, keep the 1200 ms cold-launch ceiling.
        let unchangedCapturer = V263RingBufferCapturer(capacity: 16)
        for epoch in UInt64(1)...UInt64(20) {
            await unchangedCapturer.push(RawFrameSample(epoch: epoch, cgImage: darkImage, baseGeometry: darkFrame.geometry))
        }
        #expect(await AgentSession.openAppSettleMaxWaitMs(
            preActionCGImage: darkImage,
            turnBaselineEpoch: 1,
            capturer: unchangedCapturer
        ) == 1200)

        // AX-first zero-capture path (no cgImage, epoch 0): snapshot stream luma before openApp.
        let axPaintedCapturer = V263RingBufferCapturer(capacity: 16)
        await axPaintedCapturer.push(RawFrameSample(epoch: 1, cgImage: darkImage, baseGeometry: darkFrame.geometry))
        let preOpenSnapshot = await axPaintedCapturer.latestLumaFingerprint()
        #expect(preOpenSnapshot?.epoch == 1)
        for epoch in UInt64(2)...UInt64(21) {
            await axPaintedCapturer.push(RawFrameSample(epoch: epoch, cgImage: brightImage, baseGeometry: brightFrame.geometry))
        }
        #expect(await AgentSession.openAppSettleMaxWaitMs(
            preActionBaseline: preOpenSnapshot,
            preActionCGImage: nil,
            turnBaselineEpoch: 0,
            capturer: axPaintedCapturer
        ) == 120)

        // AX-first zero-capture path when stream samples remain unchanged keeps 1200 ms.
        let axUnchangedCapturer = V263RingBufferCapturer(capacity: 16)
        await axUnchangedCapturer.push(RawFrameSample(epoch: 1, cgImage: darkImage, baseGeometry: darkFrame.geometry))
        let unchangedSnapshot = await axUnchangedCapturer.latestLumaFingerprint()
        for epoch in UInt64(2)...UInt64(20) {
            await axUnchangedCapturer.push(RawFrameSample(epoch: epoch, cgImage: darkImage, baseGeometry: darkFrame.geometry))
        }
        #expect(await AgentSession.openAppSettleMaxWaitMs(
            preActionBaseline: unchangedSnapshot,
            preActionCGImage: nil,
            turnBaselineEpoch: 0,
            capturer: axUnchangedCapturer
        ) == 1200)

        // AX-first zero-capture path with no stream sample falls back to frontmost-app switch.
        let emptyCapturer = V263RingBufferCapturer(capacity: 16)
        #expect(await AgentSession.openAppSettleMaxWaitMs(
            preActionBaseline: nil,
            preActionCGImage: nil,
            turnBaselineEpoch: 0,
            preFrontmostBundleID: "com.apple.Finder",
            postFrontmostBundleID: "com.apple.Notes",
            capturer: emptyCapturer
        ) == 120)
        #expect(await AgentSession.openAppSettleMaxWaitMs(
            preActionBaseline: nil,
            preActionCGImage: nil,
            turnBaselineEpoch: 0,
            preFrontmostBundleID: "com.apple.Finder",
            postFrontmostBundleID: "com.apple.Finder",
            capturer: emptyCapturer
        ) == 1200)
    }
}
