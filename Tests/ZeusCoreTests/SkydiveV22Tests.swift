import CoreGraphics
import Foundation
import Testing
import ZeusBrain
import ZeusCore
import ZeusDesktop
import ZeusUI

private final class MockVideoBackendV22: LiveMultimodalBackend, @unchecked Sendable {
    let backendName = "mock-v22"
    let maxVideoFPS: Double = 2.0
    let audioSampleRate: Int = 16_000
    let events: AsyncStream<LiveMultimodalEvent>
    private let continuation: AsyncStream<LiveMultimodalEvent>.Continuation
    private let lock = NSLock()
    private var videoCount = 0

    init() {
        var cont: AsyncStream<LiveMultimodalEvent>.Continuation!
        self.events = AsyncStream { cont = $0 }
        self.continuation = cont
    }

    var sentVideoCount: Int {
        lock.withLock { videoCount }
    }

    func connect(interactionMode: InteractionMode, speakAudio: Bool) async throws {
        continuation.yield(.connected(backend: backendName))
    }

    func sendAudioPCM16(_ pcmData: Data, sampleRate: Int) async {}

    func sendVideoFrame(_ jpegData: Data) async {
        lock.withLock { videoCount += 1 }
    }

    func sendText(_ text: String) async {}

    func sendToolResponse(callID: String, name: String, responseJSON: String) async {}

    func disconnect() async {
        continuation.finish()
    }
}

private final class StaticShieldCapturerV22: ScreenCapturing, @unchecked Sendable {
    private let lock = NSLock()
    private var observedShields: [Bool] = []
    private let baseFrame: CapturedFrame

    init() {
        let geom = DisplayGeometry(
            displayID: 1,
            logicalOriginX: 0,
            logicalOriginY: 0,
            logicalWidth: 640,
            logicalHeight: 360,
            pixelWidth: 640,
            pixelHeight: 360,
            backingScaleFactor: 1.0,
            imageWidth: 640,
            imageHeight: 360
        )
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(
            data: nil,
            width: 640,
            height: 360,
            bitsPerComponent: 8,
            bytesPerRow: 640 * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.setFillColor(red: 0.1, green: 0.12, blue: 0.16, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: 640, height: 360))
        let cg = ctx.makeImage()!
        let thumb = [UInt8](repeating: 42, count: 256)
        self.baseFrame = CapturedFrame(
            geometry: geom,
            imageData: Data([0xFF, 0xD8, 0xFF, 0xD9]),
            mimeType: "image/jpeg",
            cgImage: cg,
            thumbnail16x16: thumb,
            excludedAppCount: 0
        )
    }

    var shieldFlags: [Bool] {
        lock.withLock { observedShields }
    }

    func capture(maxDimension: Int, blackoutBundleIDs: [String]) async throws -> CapturedFrame {
        try await capture(
            maxDimension: maxDimension,
            blackoutBundleIDs: blackoutBundleIDs,
            incognitoShieldEnabled: true
        )
    }

    func capture(
        maxDimension: Int,
        blackoutBundleIDs: [String],
        incognitoShieldEnabled: Bool
    ) async throws -> CapturedFrame {
        lock.withLock { observedShields.append(incognitoShieldEnabled) }
        return baseFrame
    }
}

@Suite("SkydiveV22")
struct SkydiveV22Tests {
    @Test("VideoMotionGate skips identical frames, sends on motion delta, and enforces heartbeat")
    func videoMotionGateBehavior() {
        var gate = VideoMotionGate(motionThreshold: 0.015, heartbeatIntervalSeconds: 10.0)
        let t0 = ContinuousClock.now
        let staticThumb = [UInt8](repeating: 40, count: 256)

        #expect(gate.shouldSend(thumbnail16x16: staticThumb, now: t0) == true)
        for step in 1...4 {
            #expect(gate.shouldSend(thumbnail16x16: staticThumb, now: t0.advanced(by: .seconds(step))) == false)
        }
        #expect(gate.framesSent == 1)
        #expect(gate.framesSkipped == 4)
        #expect(abs(gate.savingsFraction - 0.80) < 0.001)

        var movedThumb = staticThumb
        for i in 0..<256 { movedThumb[i] = 120 }
        #expect(gate.shouldSend(thumbnail16x16: movedThumb, now: t0.advanced(by: .seconds(5))) == true)
        #expect(gate.framesSent == 2)

        // Unchanged after motion stays skipped until heartbeat elapsed.
        #expect(gate.shouldSend(thumbnail16x16: movedThumb, now: t0.advanced(by: .seconds(12))) == false)
        #expect(gate.shouldSend(thumbnail16x16: movedThumb, now: t0.advanced(by: .seconds(15))) == true)
        #expect(gate.framesSent == 3)
    }

    @Test("LiveMultimodalCoordinator gates duplicate frames and forwards incognitoShieldEnabled")
    func coordinatorMotionGateAndIncognitoForwarding() async throws {
        let backend = MockVideoBackendV22()
        let capturer = StaticShieldCapturerV22()
        var cfg = ZeusConfig()
        cfg.incognitoShieldEnabled = false
        let coordinator = LiveMultimodalCoordinator(
            backend: backend,
            capturer: capturer,
            inputDriver: DryRunInputDriver(),
            config: cfg
        )
        try await coordinator.start()
        var stats = await coordinator.videoPumpStats()
        for _ in 0..<120 {
            if stats.skipped >= 1 { break }
            try await Task.sleep(for: .milliseconds(50))
            stats = await coordinator.videoPumpStats()
        }
        await coordinator.stop()

        #expect(stats.sent == 1)
        #expect(stats.skipped >= 1)
        #expect(stats.savingsPercent >= 50.0)
        #expect(backend.sentVideoCount == 1)
        #expect(!capturer.shieldFlags.isEmpty)
        #expect(capturer.shieldFlags.allSatisfy { $0 == false })
    }

    @Test("AuditLogger.prune retains newest N lines atomically with 0600 permissions")
    func auditLoggerPruneBehavior() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zeus-v22-audit-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let logURL = tempDir.appendingPathComponent("audit.jsonl")
        let logger = AuditLogger(logURL: logURL)
        for i in 1...12 {
            await logger.append(
                sessionID: "s-\(i)",
                step: i,
                action: "action-\(i)",
                risk: .low,
                verdict: "executed",
                durationMs: i
            )
        }

        let result = try await logger.prune(keepLast: 5)
        #expect(result.before == 12)
        #expect(result.after == 5)

        let remaining = await logger.recentEntries(limit: 20)
        #expect(remaining.count == 5)
        #expect(remaining.map(\.action) == ["action-8", "action-9", "action-10", "action-11", "action-12"])

        let attrs = try FileManager.default.attributesOfItem(atPath: logURL.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(perms == 0o600)
    }

    @MainActor
    @Test("AppController zero-key backend selector respects priority and switches config cleanly")
    func zeroKeyBackendSelectorAndSwitch() async throws {
        let ollamaVL = OllamaModelInfo(name: "qwen3-vl:8b-instruct", sizeBytes: 1_000, supportsVision: true)
        let ollamaText = OllamaModelInfo(name: "qwen3:8b", sizeBytes: 1_000, supportsVision: false)

        let freeLLM = AppController.selectZeroKeyBackend(
            freeLLMReachable: true, freeLLMModels: ["auto:free-first", "auto:coding"],
            claudeCLIReady: true, codexCLIReady: true,
            ollamaReachable: true, ollamaModels: [ollamaVL]
        )
        #expect(freeLLM?.provider == .freellmapi)
        #expect(freeLLM?.model == "auto:free-first")

        let claude = AppController.selectZeroKeyBackend(
            freeLLMReachable: false, freeLLMModels: [],
            claudeCLIReady: true, codexCLIReady: true,
            ollamaReachable: true, ollamaModels: [ollamaVL]
        )
        #expect(claude?.provider == .claudeCodeCLI)

        let codex = AppController.selectZeroKeyBackend(
            freeLLMReachable: false, freeLLMModels: [],
            claudeCLIReady: false, codexCLIReady: true,
            ollamaReachable: true, ollamaModels: [ollamaVL]
        )
        #expect(codex?.provider == .chatgptCLI)

        let ollama = AppController.selectZeroKeyBackend(
            freeLLMReachable: false, freeLLMModels: [],
            claudeCLIReady: false, codexCLIReady: false,
            ollamaReachable: true, ollamaModels: [ollamaText, ollamaVL]
        )
        #expect(ollama?.provider == .ollama)
        #expect(ollama?.model == "qwen3-vl:8b-instruct")

        let none = AppController.selectZeroKeyBackend(
            freeLLMReachable: false, freeLLMModels: [],
            claudeCLIReady: false, codexCLIReady: false,
            ollamaReachable: true, ollamaModels: [ollamaText]
        )
        #expect(none == nil)

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zeus-v22-ui-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let controller = AppController(
            configStore: ConfigStore(configURL: tempDir.appendingPathComponent("config.json")),
            learningStore: SelfLearningStore(memoryURL: tempDir.appendingPathComponent("memory.json"))
        )
        controller.config.customBaseURL = "https://stale.example.com/v1"
        controller.readyFallbackSuggestion = ollama
        let snap = controller.smokeSummarySnapshot()
        #expect(snap["readyFallbackBackend"] as? String == "Ollama (qwen3-vl:8b-instruct)")

        controller.switchToReadyFallbackBackend()
        #expect(controller.config.provider == .ollama)
        #expect(controller.config.model == "qwen3-vl:8b-instruct")
        #expect(controller.config.customBaseURL.isEmpty)
    }
}
