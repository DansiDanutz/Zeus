import AVFoundation
import CoreGraphics
import Foundation
import Testing
import ZeusBrain
import ZeusCore
import ZeusDesktop
import ZeusVoice

private func makeSolidImageP7(width: Int = 1280, height: Int = 720) -> CGImage {
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let ctx = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    ctx.setFillColor(CGColor(red: 0.12, green: 0.15, blue: 0.2, alpha: 1.0))
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return ctx.makeImage()!
}

private actor RecordingDriverP7: DesktopInputDriver {
    private(set) var clickedPoints: [CGPoint] = []
    private(set) var typedTexts: [String] = []

    func move(to point: CGPoint) async throws {}
    func click(at point: CGPoint, button: MouseButton, clicks: Int) async throws {
        clickedPoints.append(point)
    }
    func holdMouse(button: MouseButton) async throws {}
    func releaseMouse(button: MouseButton) async throws {}
    func drag(from start: CGPoint, to end: CGPoint) async throws {}
    func drawPath(_ points: [CGPoint]) async throws {}
    func scroll(at point: CGPoint?, deltaX: Double, deltaY: Double) async throws {}
    func typeText(_ text: String, submit: Bool) async throws {
        typedTexts.append(text)
    }
    func hotkey(_ keys: [String]) async throws {}
    func openApp(_ name: String) async throws {}
    func openURL(_ urlString: String) async throws {}
}

private actor MutationAwareCapturerP7: ScreenCapturing {
    let frame: CapturedFrame
    let driver: RecordingDriverP7
    let deltaOnPostClick: Double
    let tileFractionOnPostClick: Double

    init(frame: CapturedFrame, driver: RecordingDriverP7, delta: Double, tileFraction: Double) {
        self.frame = frame
        self.driver = driver
        self.deltaOnPostClick = delta
        self.tileFractionOnPostClick = tileFraction
    }

    func capture(maxDimension: Int, blackoutBundleIDs: [String]) async throws -> CapturedFrame {
        frame
    }

    func invalidateCachedFrame() async {}
    func clearFrameBarrier() async {}
    func currentFrameEpoch() async -> UInt64 { frame.epoch }
    func waitForSettledFrame(
        afterEpoch: UInt64,
        maxWaitMs: Int,
        maxDimension: Int,
        blackoutBundleIDs: [String]
    ) async throws -> CapturedFrame {
        frame
    }

    func latestNormalizedDifference(fromEpoch baselineEpoch: UInt64) async -> (delta: Double, changedTileFraction: Double)? {
        let clicks = await driver.clickedPoints.count
        guard clicks > 0, baselineEpoch == frame.epoch else { return nil }
        return (deltaOnPostClick, tileFractionOnPostClick)
    }
}

private actor ScriptedStreamPlannerP7: VisionPlannerClient {
    private(set) var callCount = 0
    private let actionsPerTurn: [[DesktopAction]]

    init(actionsPerTurn: [[DesktopAction]]) {
        self.actionsPerTurn = actionsPerTurn
    }

    func ping() async throws -> PingResult {
        PingResult(ok: true, provider: .demo, model: "mock-p7", latencyMs: 1, message: "OK")
    }

    func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
        PlannerResponse(toolCalls: [], assistantText: nil, modelUsed: "mock-p7", latencyMs: 1)
    }

    nonisolated func streamNextStep(request: PlannerRequest) -> AsyncThrowingStream<PlannerStreamEvent, Error> {
        AsyncThrowingStream { cont in
            Task {
                let idx = await self.nextIndex()
                let actions = idx < self.actionsPerTurn.count ? self.actionsPerTurn[idx] : []
                for action in actions {
                    cont.yield(.action(action))
                }
                cont.yield(.completed(modelUsed: "mock-p7", latencyMs: 1, ttftMs: 1, usage: nil, rawAssistantText: nil))
                cont.finish()
            }
        }
    }

    private func nextIndex() -> Int {
        let idx = callCount
        callCount += 1
        return idx
    }
}

private final class MockLiveAudioBackendP7: LiveMultimodalBackend, @unchecked Sendable {
    let backendName = "mock-live-p7"
    let maxVideoFPS: Double = 1.0
    let audioSampleRate: Int = 24_000
    let events: AsyncStream<LiveMultimodalEvent>

    private let continuation: AsyncStream<LiveMultimodalEvent>.Continuation

    init() {
        var cont: AsyncStream<LiveMultimodalEvent>.Continuation!
        self.events = AsyncStream { c in cont = c }
        self.continuation = cont
    }

    func connect(interactionMode: InteractionMode, speakAudio: Bool) async throws {
        continuation.yield(.connected(backend: backendName))
    }
    func sendAudioPCM16(_ pcmData: Data, sampleRate: Int) async {}
    func sendVideoFrame(_ jpegData: Data) async {}
    func sendText(_ text: String) async {}
    func sendToolResponse(callID: String, name: String, responseJSON: String) async {}
    func disconnect() async { continuation.finish() }

    func emit(_ event: LiveMultimodalEvent) {
        continuation.yield(event)
    }
}

private actor BoxArrayP7<T: Sendable> {
    var items: [T] = []
    func append(_ item: T) { items.append(item) }
}

private actor CounterP7 {
    var count = 0
    func increment() { count += 1 }
}

@Suite("SkydivePhase7")
struct SkydivePhase7Tests {
    @Test("MouseSpeed glidePoints interpolates cleanly across instant, fast, and natural presets + config defaults")
    func mouseSpeedAndConfigDefaults() throws {
        let start = CGPoint(x: 100, y: 100)
        let end = CGPoint(x: 900, y: 500)

        let instant = CoreGraphicsInputDriver.glidePoints(from: start, to: end, speed: .instant)
        #expect(instant.points == [end])
        #expect(instant.stepDelayMs == 0)

        let fast = CoreGraphicsInputDriver.glidePoints(from: start, to: end, speed: .fast)
        #expect((3...6).contains(fast.points.count))
        #expect(fast.stepDelayMs == 6)
        #expect(fast.points.last == end)
        #expect(fast.points.first!.x > start.x && fast.points.first!.x < end.x)

        let natural = CoreGraphicsInputDriver.glidePoints(from: start, to: end, speed: .natural)
        #expect((6...14).contains(natural.points.count))
        #expect(natural.stepDelayMs == 9)
        #expect(natural.points.last == end)

        let shortHop = CoreGraphicsInputDriver.glidePoints(from: start, to: CGPoint(x: 105, y: 103), speed: .natural)
        #expect(shortHop.points.count == 1)
        #expect(shortHop.stepDelayMs == 0)

        let decodedConfig = try JSONDecoder().decode(ZeusConfig.self, from: Data("{}".utf8))
        #expect(decodedConfig.mouseSpeed == .instant)
        #expect(decodedConfig.enableHardwareAEC == true)
    }

    @Test("SafetyGate flags window close buttons without false positives and AgentSession confirms via close-button hit-test")
    func windowCloseProtection() async throws {
        let ctx = WindowContextSnapshot(frontmostAppName: "Safari", frontmostBundleID: "com.apple.Safari")

        #expect(SafetyGate.classifyRisk(action: .click(target: .query("Close"), button: .left, clicks: 1), context: ctx) == .destructive)
        #expect(SafetyGate.classifyRisk(action: .click(target: .query("Close Window"), button: .left, clicks: 1), context: ctx) == .destructive)
        #expect(SafetyGate.classifyRisk(action: .click(target: .query("Close Tab"), button: .left, clicks: 1), context: ctx) == .destructive)
        #expect(SafetyGate.classifyRisk(action: .click(target: .point(PointSpec(x: 20, y: 40)), button: .left, clicks: 1), context: ctx, resolvedTargetLabel: "AXCloseButton") == .destructive)

        #expect(SafetyGate.classifyRisk(action: .click(target: .query("Disclosure"), button: .left, clicks: 1), context: ctx) == .low)
        #expect(SafetyGate.classifyRisk(action: .click(target: .query("Closed Captions"), button: .left, clicks: 1), context: ctx) == .low)

        let geom = DisplayGeometry(
            displayID: 1, logicalOriginX: 0, logicalOriginY: 0,
            logicalWidth: 1000, logicalHeight: 1000, backingScaleFactor: 2.0,
            imageWidth: 960, imageHeight: 540
        )
        let frame = CapturedFrame(
            geometry: geom, imageData: Data([0xFF, 0xD8, 0xFF, 0xD9]), mimeType: "image/jpeg",
            cgImage: makeSolidImageP7(), thumbnail16x16: Array(repeating: 0, count: 256), epoch: 1
        )
        let driver = RecordingDriverP7()
        let planner = ScriptedStreamPlannerP7(actionsPerTurn: [[
            .click(target: .point(PointSpec(x: 20, y: 40, unit: .grid1000)), button: .left, clicks: 1),
        ]])
        var cfg = ZeusConfig()
        cfg.provider = .demo
        cfg.reviewMode = .safe
        cfg.fastCommandRoutingEnabled = false
        cfg.selfLearningEnabled = false

        let closeTemp = FileManager.default.temporaryDirectory.appendingPathComponent("zeus-p7-close-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: closeTemp) }
        let session = AgentSession(
            goal: "Click red button",
            config: cfg,
            planner: planner,
            capturer: MutationAwareCapturerP7(frame: frame, driver: driver, delta: 0, tileFraction: 0),
            inputDriver: driver,
            auditLogger: AuditLogger(logURL: closeTemp.appendingPathComponent("audit.jsonl")),
            contextProvider: { _ in AccessibilitySnapshot(windowContext: WindowContextSnapshot(), elements: []) },
            sessionsDirectory: closeTemp,
            closeButtonInspector: { _ in "AXCloseButton" },
            screenLockChecker: { false }
        )

        let collect = Task<Bool, Never> {
            var hit = false
            for await event in session.events {
                if case .awaitingConfirmation = event {
                    hit = true
                }
            }
            return hit
        }
        let result = await session.run(autoDenyConfirmations: true)
        let sawConfirmation = await collect.value
        if case .success = result {
            Issue.record("Close button click should require confirmation and abort when denied")
        }
        #expect(sawConfirmation)
        #expect(await driver.clickedPoints.isEmpty)
    }

    @Test("FrameLumaFingerprint.tileChangeFraction distinguishes idle, localized edit, and layout mutation")
    func tileChangeFractionComputation() {
        let base = [UInt8](repeating: 40, count: FrameLumaFingerprint.byteCount)
        #expect(FrameLumaFingerprint.tileChangeFraction(base, base) == 0.0)

        // Mutate 1 single tile (tx = 0, ty = 0 -> x in 0..<40, y in 0..<25)
        var oneTile = base
        for y in 0..<25 {
            for x in 0..<40 {
                oneTile[y * FrameLumaFingerprint.width + x] = 220
            }
        }
        #expect(FrameLumaFingerprint.tileChangeFraction(base, oneTile) == 1.0 / 16.0)

        // Mutate top half (8 tiles = 0.50)
        var halfScreen = base
        for y in 0..<50 {
            for x in 0..<FrameLumaFingerprint.width {
                halfScreen[y * FrameLumaFingerprint.width + x] = 220
            }
        }
        #expect(FrameLumaFingerprint.tileChangeFraction(base, halfScreen) == 0.5)
    }

    @Test("AgentSession mid-batch screen mutation guard aborts trailing mutating action only on major layout change")
    func midBatchScreenMutationGuard() async throws {
        let geom = DisplayGeometry(
            displayID: 1, logicalOriginX: 0, logicalOriginY: 0,
            logicalWidth: 1000, logicalHeight: 1000, backingScaleFactor: 2.0,
            imageWidth: 960, imageHeight: 540
        )
        let frame = CapturedFrame(
            geometry: geom, imageData: Data([0xFF, 0xD8, 0xFF, 0xD9]), mimeType: "image/jpeg",
            cgImage: makeSolidImageP7(), thumbnail16x16: Array(repeating: 0, count: 256), epoch: 42
        )

        var cfg = ZeusConfig()
        cfg.provider = .demo
        cfg.reviewMode = .never
        cfg.fastCommandRoutingEnabled = false
        cfg.selfLearningEnabled = false
        cfg.maxSteps = 2

        // Case 1: Major layout mutation (8/16 tiles, delta 0.25) stops typeText after click!
        let driverMutated = RecordingDriverP7()
        let plannerMutated = ScriptedStreamPlannerP7(actionsPerTurn: [
            [.click(target: .point(PointSpec(x: 200, y: 200, unit: .grid1000)), button: .left, clicks: 1),
             .typeText(text: "should-abort", submit: false)],
            [.done(summary: "Re-observed cleanly")],
        ])
        let batch1Temp = FileManager.default.temporaryDirectory.appendingPathComponent("zeus-p7-batch1-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: batch1Temp) }
        let sessionMutated = AgentSession(
            goal: "Batch click then type",
            config: cfg,
            planner: plannerMutated,
            capturer: MutationAwareCapturerP7(frame: frame, driver: driverMutated, delta: 0.25, tileFraction: 0.50),
            inputDriver: driverMutated,
            auditLogger: AuditLogger(logURL: batch1Temp.appendingPathComponent("audit.jsonl")),
            contextProvider: { _ in AccessibilitySnapshot(windowContext: WindowContextSnapshot(), elements: []) },
            sessionsDirectory: batch1Temp,
            closeButtonInspector: { _ in nil },
            screenLockChecker: { false }
        )
        let resMutated = await sessionMutated.run()
        if case .failure(let err) = resMutated {
            Issue.record("Expected clean completion after re-observe, got \(err)")
        }
        #expect(await driverMutated.clickedPoints.count == 1)
        #expect(await driverMutated.typedTexts.isEmpty)

        // Case 2: Localized cursor/caret blink (2/16 tiles, delta 0.02) allows typeText to run!
        let driverMinor = RecordingDriverP7()
        let plannerMinor = ScriptedStreamPlannerP7(actionsPerTurn: [[
            .click(target: .point(PointSpec(x: 200, y: 200, unit: .grid1000)), button: .left, clicks: 1),
            .typeText(text: "allowed", submit: false),
            .done(summary: "Batched"),
        ], [.done(summary: "Batched")]])
        let batch2Temp = FileManager.default.temporaryDirectory.appendingPathComponent("zeus-p7-batch2-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: batch2Temp) }
        let sessionMinor = AgentSession(
            goal: "Batch click then type",
            config: cfg,
            planner: plannerMinor,
            capturer: MutationAwareCapturerP7(frame: frame, driver: driverMinor, delta: 0.02, tileFraction: 0.125),
            inputDriver: driverMinor,
            auditLogger: AuditLogger(logURL: batch2Temp.appendingPathComponent("audit.jsonl")),
            contextProvider: { _ in AccessibilitySnapshot(windowContext: WindowContextSnapshot(), elements: []) },
            sessionsDirectory: batch2Temp,
            closeButtonInspector: { _ in nil },
            screenLockChecker: { false }
        )
        let resMinor = await sessionMinor.run()
        if case .failure(let err) = resMinor {
            Issue.record("Expected batched completion, got \(err)")
        }
        #expect(await driverMinor.clickedPoints.count == 1)
        #expect(await driverMinor.typedTexts == ["allowed"])
    }

    @Test("AgentSession stops after 3 consecutive turns with every proposed action refused (Freefall #1226)")
    func stopsAfterThreeAllRefusedTurns() async throws {
        let geom = DisplayGeometry(
            displayID: 1, logicalOriginX: 0, logicalOriginY: 0,
            logicalWidth: 1000, logicalHeight: 1000, backingScaleFactor: 2.0,
            imageWidth: 960, imageHeight: 540
        )
        let frame = CapturedFrame(
            geometry: geom, imageData: Data([0xFF, 0xD8, 0xFF, 0xD9]), mimeType: "image/jpeg",
            cgImage: makeSolidImageP7(), thumbnail16x16: Array(repeating: 0, count: 256), epoch: 1
        )
        let driver = RecordingDriverP7()
        let repeatedRefusedClick = DesktopAction.click(target: .point(PointSpec(x: 100, y: 100, unit: .grid1000)), button: .left, clicks: 1)
        let planner = ScriptedStreamPlannerP7(actionsPerTurn: Array(repeating: [repeatedRefusedClick], count: 8))

        var cfg = ZeusConfig()
        cfg.provider = .demo
        cfg.interactionMode = .guide
        cfg.reviewMode = .safe
        cfg.maxSteps = 8
        cfg.fastCommandRoutingEnabled = false
        cfg.selfLearningEnabled = false

        let refuseTemp = FileManager.default.temporaryDirectory.appendingPathComponent("zeus-p7-refuse-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: refuseTemp) }
        let session = AgentSession(
            goal: "Stuck mutating loop in guide mode",
            config: cfg,
            planner: planner,
            capturer: MutationAwareCapturerP7(frame: frame, driver: driver, delta: 0, tileFraction: 0),
            inputDriver: driver,
            auditLogger: AuditLogger(logURL: refuseTemp.appendingPathComponent("audit.jsonl")),
            contextProvider: { _ in AccessibilitySnapshot(windowContext: WindowContextSnapshot(), elements: []) },
            sessionsDirectory: refuseTemp,
            closeButtonInspector: { _ in nil },
            screenLockChecker: { false }
        )

        let result = await session.run()
        #expect(await planner.callCount == 3)
        switch result {
        case .success:
            Issue.record("Expected blocked failure after 3 all-refused turns")
        case let .failure(err):
            #expect(err.localizedDescription.contains("3 consecutive"))
        }
    }

    @Test("LiveMultimodalCoordinator forwards audioChunk only when voiceSpeakBackEnabled and triggers barge-in cleanly")
    func liveAudioChunksAndBargeIn() async throws {
        let geom = DisplayGeometry(
            displayID: 1, logicalOriginX: 0, logicalOriginY: 0,
            logicalWidth: 1000, logicalHeight: 1000, backingScaleFactor: 2.0,
            imageWidth: 960, imageHeight: 540
        )
        let frame = CapturedFrame(
            geometry: geom, imageData: Data([0xFF, 0xD8, 0xFF, 0xD9]), mimeType: "image/jpeg",
            cgImage: makeSolidImageP7(), thumbnail16x16: Array(repeating: 0, count: 256), epoch: 1
        )
        let samplePCM = Data([0x01, 0x00, 0xFF, 0x7F])

        // Case 1: Silent-Act default drops audioChunk
        let silentBackend = MockLiveAudioBackendP7()
        let silentAudio = BoxArrayP7<Data>()
        var silentCfg = ZeusConfig()
        silentCfg.voiceSpeakBackEnabled = false
        let silentCoord = LiveMultimodalCoordinator(
            backend: silentBackend,
            capturer: MutationAwareCapturerP7(frame: frame, driver: RecordingDriverP7(), delta: 0, tileFraction: 0),
            inputDriver: RecordingDriverP7(),
            config: silentCfg,
            onAudioChunk: { data, _ in Task { await silentAudio.append(data) } }
        )
        try await silentCoord.start()
        silentBackend.emit(.audioChunk(samplePCM, sampleRate: 24_000))
        try await Task.sleep(for: .milliseconds(60))
        #expect(await silentAudio.items.isEmpty)
        await silentCoord.stop()

        // Case 2: Speak-back enabled forwards audio + fires barge-in on toolCancelled and inputTranscript
        let spokenBackend = MockLiveAudioBackendP7()
        let spokenAudio = BoxArrayP7<Int>()
        let bargeIns = CounterP7()
        var spokenCfg = ZeusConfig()
        spokenCfg.voiceSpeakBackEnabled = true
        let spokenCoord = LiveMultimodalCoordinator(
            backend: spokenBackend,
            capturer: MutationAwareCapturerP7(frame: frame, driver: RecordingDriverP7(), delta: 0, tileFraction: 0),
            inputDriver: RecordingDriverP7(),
            config: spokenCfg,
            onAudioChunk: { data, rate in Task { await spokenAudio.append(data.count + rate) } },
            onBargeIn: { Task { await bargeIns.increment() } }
        )
        try await spokenCoord.start()
        spokenBackend.emit(.audioChunk(samplePCM, sampleRate: 24_000))
        spokenBackend.emit(.toolCancelled(ids: ["barge-in"]))
        spokenBackend.emit(.inputTranscript("wait"))
        let deadline = ContinuousClock.now + .seconds(30)
        while ContinuousClock.now < deadline {
            let nAudio = await spokenAudio.items.count
            let nBarge = await bargeIns.count
            if nAudio >= 1 && nBarge >= 2 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await spokenAudio.items == [24_004])
        #expect(await bargeIns.count == 2)
        await spokenCoord.stop()
    }

    @Test("StreamingPCMPlayer converts little-endian PCM16 to Float32 and rejects malformed buffers")
    func streamingPCMConversion() {
        #expect(StreamingPCMPlayer.makeFloat32Buffer(pcm16: Data(), sampleRate: 24_000) == nil)
        #expect(StreamingPCMPlayer.makeFloat32Buffer(pcm16: Data([0x01, 0x02, 0x03]), sampleRate: 24_000) == nil)
        #expect(StreamingPCMPlayer.makeFloat32Buffer(pcm16: Data([0x00, 0x00]), sampleRate: 0) == nil)

        var pcm = Data()
        for sample in [Int16.max, Int16(0), Int16.min] {
            var le = sample.littleEndian
            withUnsafeBytes(of: &le) { pcm.append(contentsOf: $0) }
        }
        let buffer = StreamingPCMPlayer.makeFloat32Buffer(pcm16: pcm, sampleRate: 24_000)
        #expect(buffer != nil)
        #expect(buffer?.frameLength == 3)
        if let ch = buffer?.floatChannelData?[0] {
            #expect(ch[0] > 0.99 && ch[0] <= 1.0)
            #expect(abs(ch[1]) < 0.0001)
            #expect(abs(ch[2] + 1.0) < 0.0001)
        }
    }

    @Test("DisplayManager maps CG top-left point to AppKit rect for HUD ghost passthrough")
    func hudGhostGeometryMapping() {
        let screenHeight: CGFloat = 900
        let hudRect = CGRect(x: 580, y: 816, width: 280, height: 52) // top y = 32..84 in CG

        #expect(DisplayManager.isLogicalPointInsideAppKitRect(CGPoint(x: 700, y: 55), appKitRect: hudRect, primaryScreenHeight: screenHeight))
        #expect(DisplayManager.isLogicalPointInsideAppKitRect(CGPoint(x: 570, y: 55), appKitRect: hudRect, primaryScreenHeight: screenHeight)) // within 14pt padding
        #expect(!DisplayManager.isLogicalPointInsideAppKitRect(CGPoint(x: 700, y: 400), appKitRect: hudRect, primaryScreenHeight: screenHeight))
        #expect(!DisplayManager.isLogicalPointInsideAppKitRect(CGPoint(x: 700, y: 55), appKitRect: .zero, primaryScreenHeight: screenHeight))
    }
}
