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

    @Test("KeychainStore resolves OpenCode {file:} and {env:} secrets and FreeLLMAPI env key")
    func openCodeSecretAndFreeLLMResolution() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zeus-secret-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let secretFile = tempDir.appendingPathComponent("api-key.txt")
        try "  fl-file-secret-123  \n".write(to: secretFile, atomically: true, encoding: .utf8)

        #expect(KeychainStore.resolveOpenCodeSecretValue("{file:\(secretFile.path)}") == "fl-file-secret-123")
        #expect(KeychainStore.resolveOpenCodeSecretValue("{file:\(tempDir.appendingPathComponent("missing").path)}") == nil)
        #expect(KeychainStore.resolveOpenCodeSecretValue("{env:ZEUS_TEST_SECRET}", environment: ["ZEUS_TEST_SECRET": "  env-secret-456 "]) == "env-secret-456")
        #expect(KeychainStore.resolveOpenCodeSecretValue("{env:ZEUS_TEST_MISSING}", environment: [:]) == nil)
        #expect(KeychainStore.resolveOpenCodeSecretValue("  inline-key  ") == "inline-key")

        let isolated = KeychainStore(service: "dev.danslab.zeus.test.\(UUID().uuidString)")
        let freeCred = isolated.resolveCredential(
            for: .freellmapi,
            environment: ["FREELLMAPI_API_KEY": "test-fl-key"],
            allowKeychain: false
        )
        #expect(freeCred.apiKey == "test-fl-key")
        #expect(freeCred.source == "env:FREELLMAPI_API_KEY")
    }

    @Test("OpenUncensored and Venice providers expose vision models, rates, and fallback factory routing")
    func openUncensoredAndVeniceProviders() {
        #expect(ProviderKind.openuncensored.defaultBaseURL == "https://api.openuncensored.com/v1")
        #expect(ProviderKind.openuncensored.requiresAPIKey == true)
        #expect(ProviderKind.venice.defaultBaseURL == "https://api.venice.ai/api/v1")
        #expect(ProviderKind.venice.requiresAPIKey == true)

        let ouModels = ModelCatalog.models(for: .openuncensored, includeNonVision: false)
        #expect(ouModels.contains { $0.id == "deepseek-v4.1-flash-1214-uncensored" })
        #expect(ouModels.contains { $0.id == "kimi-k3.1-pro-uncensored" })

        let veniceModels = ModelCatalog.models(for: .venice, includeNonVision: false)
        #expect(veniceModels.contains { $0.id == "deepseek-v4-1-flash-uncensored" })
        #expect(veniceModels.contains { $0.id == "venice-uncensored-1-2" })

        let freeModels = ModelCatalog.models(for: .freellmapi, includeNonVision: false)
        #expect(freeModels.contains { $0.id == "codex-subscription-gpt-5.4" })
        #expect(freeModels.contains { $0.id == "gemma-4-31b-heretic" })

        #expect(SessionBudget.rates(for: .openuncensored) == (0.60, 2.00))
        #expect(SessionBudget.rates(for: .venice) == (0.60, 2.00))
        #expect(ModelCatalog.isLikelyVisionModel(name: "gemma-4-31b-heretic") == true)
        #expect(ModelCatalog.isLikelyVisionModel(name: "deepseek-v4-1-flash-uncensored") == true)

        let cfg = ZeusConfig(
            provider: .deepseek,
            model: "deepseek-flash",
            autoFallbackEnabled: true,
            fallbackChain: [
                ModelFallbackTarget(id: "fb-free", provider: .freellmapi, model: "kimi-subscription-k3-256k", enabled: true),
                ModelFallbackTarget(id: "fb-venice", provider: .venice, model: "deepseek-v4-1-flash-uncensored", enabled: true),
            ]
        )
        let client = ProviderFactory.makeClient(config: cfg, keychain: KeychainStore(service: "dev.danslab.zeus.test.\(UUID().uuidString)"))
        #expect(client is FallbackVisionPlannerClient || client is OpenAICompatibleClient)
    }

    @Test("Dry-run mode never invokes backgroundPressProvider when preferBackgroundAXClicks is enabled")
    func dryRunSkipsBackgroundAXPress() async throws {
        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            func inc() { lock.withLock { value += 1 } }
            var count: Int { lock.withLock { value } }
        }
        final class OneClickPlanner: VisionPlannerClient, @unchecked Sendable {
            private let lock = NSLock()
            private var step = 0
            func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
                let n = lock.withLock { defer { step += 1 }; return step }
                if n == 0 {
                    return PlannerResponse(
                        toolCalls: [ToolCallPayload(name: "click", argumentsJSON: #"{"x":500,"y":500,"unit":"grid1000"}"#)],
                        assistantText: nil,
                        modelUsed: "mock",
                        latencyMs: 1
                    )
                }
                return PlannerResponse(
                    toolCalls: [ToolCallPayload(name: "done", argumentsJSON: #"{"summary":"ok"}"#)],
                    assistantText: nil,
                    modelUsed: "mock",
                    latencyMs: 1
                )
            }
            func streamNextStep(request: PlannerRequest) -> AsyncThrowingStream<PlannerStreamEvent, Error> {
                AsyncThrowingStream { $0.finish() }
            }
            func ping() async throws -> PingResult {
                PingResult(ok: true, provider: .demo, model: "mock", latencyMs: 1, message: "ok")
            }
        }
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zeus-dryrun-ax-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let pressCounter = Counter()
        let driver = DryRunInputDriver()
        let cfg = ZeusConfig(
            provider: .demo,
            interactionMode: .act,
            reviewMode: .dryRun,
            maxSteps: 2,
            selfLearningEnabled: false,
            fastCommandRoutingEnabled: false,
            preferBackgroundAXClicks: true
        )
        let session = AgentSession(
            goal: "Dry run click test",
            config: cfg,
            planner: OneClickPlanner(),
            capturer: StaticShieldCapturerV22(),
            inputDriver: driver,
            auditLogger: AuditLogger(logURL: tempDir.appendingPathComponent("audit.jsonl")),
            contextProvider: { _ in AccessibilitySnapshot(windowContext: WindowContextSnapshot(), elements: []) },
            sessionsDirectory: tempDir.appendingPathComponent("sessions"),
            backgroundPressProvider: { _, _ in pressCounter.inc(); return true },
            closeButtonInspector: { _ in nil },
            screenLockChecker: { false }
        )
        _ = await session.run(autoDenyConfirmations: true)
        #expect(pressCounter.count == 0)
    }
}
