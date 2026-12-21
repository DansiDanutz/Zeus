import CoreGraphics
import Foundation
import Testing
import ZeusBrain
import ZeusCore
import ZeusDesktop

// MARK: - Parallel-Safe URLProtocol Mock

private final class MockHTTPRegistry: @unchecked Sendable {
    static let shared = MockHTTPRegistry()
    private let lock = NSLock()
    private var handlers: [String: @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)] = [:]

    func register(id: String, handler: @escaping @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)) {
        lock.lock()
        handlers[id] = handler
        lock.unlock()
    }

    func unregister(id: String) {
        lock.lock()
        handlers.removeValue(forKey: id)
        lock.unlock()
    }

    func handler(for id: String) -> (@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))? {
        lock.lock()
        let found = handlers[id]
        lock.unlock()
        return found
    }
}

private final class IsolatedMockURLProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool {
        request.value(forHTTPHeaderField: "X-Zeus-Test-ID") != nil
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let testID = request.value(forHTTPHeaderField: "X-Zeus-Test-ID"),
              let handler = MockHTTPRegistry.shared.handler(for: testID) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private func makeMockSession(testID: String) -> URLSession {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [IsolatedMockURLProtocol.self]
    config.httpAdditionalHeaders = ["X-Zeus-Test-ID": testID]
    return URLSession(configuration: config)
}

private actor RecordedSleeps {
    private(set) var durations: [Duration] = []
    func record(_ d: Duration) {
        durations.append(d)
    }
}

// MARK: - Test Helpers for AgentSession

private func makeSolidFrame(
    red: CGFloat,
    green: CGFloat,
    blue: CGFloat,
    excludedAppCount: Int = 0
) throws -> CapturedFrame {
    let width = 64
    let height = 64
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
    ctx.setFillColor(red: red, green: green, blue: blue, alpha: 1.0)
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    guard let cgImage = ctx.makeImage() else {
        throw ScreenCaptureError.encodingFailed
    }
    let geom = DisplayGeometry(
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
    return CapturedFrame(
        geometry: geom,
        imageData: Data([0xFF, 0xD8, 0xFF, 0xD9]),
        mimeType: "image/jpeg",
        cgImage: cgImage,
        thumbnail16x16: ScreenCaptureUtilities.computeThumbnail16x16(from: cgImage),
        excludedAppCount: excludedAppCount
    )
}

private actor ScriptedCapturer: ScreenCapturing {
    private var captureCount = 0
    private let frameProvider: @Sendable (Int) async throws -> CapturedFrame

    init(frameProvider: @escaping @Sendable (Int) async throws -> CapturedFrame) {
        self.frameProvider = frameProvider
    }

    func capture(maxDimension: Int, blackoutBundleIDs: [String]) async throws -> CapturedFrame {
        captureCount += 1
        return try await frameProvider(captureCount)
    }
}

private actor RecordingPlanner: VisionPlannerClient {
    private(set) var requests: [PlannerRequest] = []
    private(set) var renderedPrompts: [String] = []
    private let responder: @Sendable (PlannerRequest) async throws -> PlannerResponse

    init(responder: @escaping @Sendable (PlannerRequest) async throws -> PlannerResponse) {
        self.responder = responder
    }

    func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
        requests.append(request)
        let msg = PlannerPrompt.frameUserMessage(
            goal: request.goal,
            step: request.step,
            maxSteps: request.maxSteps,
            geometry: request.frame.geometry,
            windowContext: request.windowContext,
            elements: request.elements,
            excludedBlackoutApps: request.frame.excludedAppCount,
            recentHistory: request.history,
            steeringDirectives: request.steeringDirectives,
            correctionFeedback: request.correctionFeedback,
            recoveryHint: request.recoveryHint
        )
        renderedPrompts.append(msg)
        return try await responder(request)
    }

    func ping() async throws -> PingResult {
        PingResult(ok: true, provider: .deepseek, model: "deepseek-flash", latencyMs: 1, message: "OK")
    }
}

private actor SessionBox {
    var session: AgentSession?
    func set(_ s: AgentSession) { session = s }
}

private func makeTempDirectory(prefix: String = "zeus-brain-test") throws -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

// MARK: - Suite

@Suite("BrainSwarm")
struct BrainSwarmTests {
    @Test("Stuck-loop auto-recovery injects explicit hint after 2 consecutive unchanged similar mutating steps")
    func stuckLoopRecoveryHintInjection() async throws {
        let tempDir = try makeTempDirectory(prefix: "zeus-stuck")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        var config = ZeusConfig()
        config.provider = .deepseek
        config.interactionMode = .act
        config.reviewMode = .safe
        config.maxSteps = 5
        config.includeAccessibilityContext = false

        let planner = RecordingPlanner { request in
            switch request.step {
            case 1:
                return PlannerResponse(
                    toolCalls: [ToolCallPayload(name: "click", argumentsJSON: #"{"target":{"x":500,"y":300}}"#)],
                    assistantText: "Click target",
                    modelUsed: "mock",
                    latencyMs: 5
                )
            case 2:
                // Slightly jittered repeat on same unresponsive region
                return PlannerResponse(
                    toolCalls: [ToolCallPayload(name: "click", argumentsJSON: #"{"target":{"x":503,"y":301}}"#)],
                    assistantText: "Retry click",
                    modelUsed: "mock",
                    latencyMs: 5
                )
            case 3:
                return PlannerResponse(
                    toolCalls: [ToolCallPayload(name: "scroll", argumentsJSON: #"{"delta_y":-240}"#)],
                    assistantText: "Scrolling after recovery hint",
                    modelUsed: "mock",
                    latencyMs: 5
                )
            default:
                return PlannerResponse(
                    toolCalls: [ToolCallPayload(name: "done", argumentsJSON: #"{"summary":"Recovered via scroll."}"#)],
                    assistantText: "Done",
                    modelUsed: "mock",
                    latencyMs: 5
                )
            }
        }

        let driver = DryRunInputDriver()
        let session = AgentSession(
            sessionID: "stuck-loop-session",
            goal: "Open Account Settings",
            config: config,
            planner: planner,
            capturer: SyntheticScreenCapture(),
            inputDriver: driver,
            auditLogger: AuditLogger(logURL: tempDir.appendingPathComponent("audit.jsonl")),
            contextProvider: { _ in AccessibilitySnapshot(windowContext: WindowContextSnapshot(), elements: []) },
            sessionsDirectory: tempDir.appendingPathComponent("sessions", isDirectory: true),
            learningStore: SelfLearningStore(memoryURL: tempDir.appendingPathComponent("memory.json"))
        )

        let result = await session.run(autoDenyConfirmations: true)
        #expect((try? result.get()) == "Recovered via scroll.")

        let requests = await planner.requests
        let prompts = await planner.renderedPrompts
        try #require(requests.count == 4)
        #expect(requests[0].recoveryHint == nil)
        #expect(requests[1].recoveryHint == nil)
        #expect(requests[2].recoveryHint != nil)
        #expect(prompts[2].contains("[STUCK-LOOP RECOVERY HINT]"))
        #expect(prompts[2].lowercased().contains("scroll"))
        #expect(prompts[2].lowercased().contains("focus"))
        #expect(prompts[2].lowercased().contains("hotkey"))
        #expect(prompts[2].contains("element_id"))
        #expect(prompts[2].contains("query"))
    }

    @Test("Stuck-loop tracker resets streak when a mutating step changes the screen")
    func stuckLoopResetsWhenFrameChanges() async throws {
        let tempDir = try makeTempDirectory(prefix: "zeus-stuck-reset")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        var config = ZeusConfig()
        config.interactionMode = .act
        config.reviewMode = .safe
        config.maxSteps = 5
        config.includeAccessibilityContext = false

        let darkFrame = try makeSolidFrame(red: 0.05, green: 0.05, blue: 0.1)
        let brightFrame = try makeSolidFrame(red: 0.9, green: 0.85, blue: 0.2)

        let capturer = ScriptedCapturer { step in
            // Step 1: dark; Step 2: bright (changed!); Step 3: bright (unchanged x1); Step 4: bright (unchanged x2)
            step == 1 ? darkFrame : brightFrame
        }

        let planner = RecordingPlanner { request in
            if request.step <= 3 {
                return PlannerResponse(
                    toolCalls: [ToolCallPayload(name: "click", argumentsJSON: #"{"target":{"x":500,"y":300}}"#)],
                    assistantText: nil,
                    modelUsed: "mock",
                    latencyMs: 5
                )
            }
            return PlannerResponse(
                toolCalls: [ToolCallPayload(name: "done", argumentsJSON: #"{"summary":"Completed"}"#)],
                assistantText: nil,
                modelUsed: "mock",
                latencyMs: 5
            )
        }

        let session = AgentSession(
            sessionID: "stuck-reset-session",
            goal: "Test reset",
            config: config,
            planner: planner,
            capturer: capturer,
            inputDriver: DryRunInputDriver(),
            auditLogger: AuditLogger(logURL: tempDir.appendingPathComponent("audit.jsonl")),
            contextProvider: { _ in AccessibilitySnapshot(windowContext: WindowContextSnapshot(), elements: []) },
            sessionsDirectory: tempDir.appendingPathComponent("sessions", isDirectory: true),
            learningStore: SelfLearningStore(memoryURL: tempDir.appendingPathComponent("memory.json"))
        )

        let result = await session.run(autoDenyConfirmations: true)
        #expect((try? result.get()) == "Completed")

        let requests = await planner.requests
        try #require(requests.count == 4)
        #expect(requests[0].recoveryHint == nil)
        #expect(requests[1].recoveryHint == nil)
        // Step 3 only saw 1 unchanged click (since step 1 -> 2 changed the screen), so still nil
        #expect(requests[2].recoveryHint == nil)
        // Step 4 saw 2 consecutive unchanged clicks (step 2 -> 3 and step 3 -> 4), so hint is injected
        #expect(requests[3].recoveryHint != nil)
    }

    @Test("Natural mode-switch steering switches Guide <-> Act and emits .steered events")
    func naturalModeSwitchSteering() async throws {
        // Direct directive recognition checks including word-boundary and negation guards
        #expect(AgentSession.detectModeSwitch(in: "do it for me") == .act)
        #expect(AgentSession.detectModeSwitch(in: "Please take over now") == .act)
        #expect(AgentSession.detectModeSwitch(in: "Switch to act mode") == .act)
        #expect(AgentSession.detectModeSwitch(in: "Just show me where to click") == .guide)
        #expect(AgentSession.detectModeSwitch(in: "guide mode please") == .guide)
        #expect(AgentSession.detectModeSwitch(in: "only annotate, don't click") == .guide)
        #expect(AgentSession.detectModeSwitch(in: "don't take over") == nil)
        #expect(AgentSession.detectModeSwitch(in: "use exact mode") == nil)
        #expect(AgentSession.detectModeSwitch(in: "circle the top bar") == nil)

        let tempDir = try makeTempDirectory(prefix: "zeus-mode-steer")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        var config = ZeusConfig()
        config.interactionMode = .guide
        config.reviewMode = .safe
        config.maxSteps = 5
        config.includeAccessibilityContext = false

        let box = SessionBox()
        let capturer = ScriptedCapturer { step in
            if step == 2, let session = await box.session {
                await session.steer("do it for me")
            } else if step == 3, let session = await box.session {
                await session.steer("just show me")
            }
            return try makeSolidFrame(red: 0.1, green: 0.2, blue: 0.3)
        }

        let planner = RecordingPlanner { request in
            switch request.step {
            case 1, 2, 3:
                return PlannerResponse(
                    toolCalls: [ToolCallPayload(name: "click", argumentsJSON: #"{"target":{"x":500,"y":500}}"#)],
                    assistantText: nil,
                    modelUsed: "mock",
                    latencyMs: 5
                )
            default:
                return PlannerResponse(
                    toolCalls: [ToolCallPayload(name: "done", argumentsJSON: #"{"summary":"Mode switches verified"}"#)],
                    assistantText: nil,
                    modelUsed: "mock",
                    latencyMs: 5
                )
            }
        }

        let driver = DryRunInputDriver()
        let session = AgentSession(
            sessionID: "mode-switch-session",
            goal: "Click settings then show me",
            config: config,
            planner: planner,
            capturer: capturer,
            inputDriver: driver,
            auditLogger: AuditLogger(logURL: tempDir.appendingPathComponent("audit.jsonl")),
            contextProvider: { _ in AccessibilitySnapshot(windowContext: WindowContextSnapshot(), elements: []) },
            sessionsDirectory: tempDir.appendingPathComponent("sessions", isDirectory: true),
            learningStore: SelfLearningStore(memoryURL: tempDir.appendingPathComponent("memory.json"))
        )
        await box.set(session)

        let eventsTask = Task {
            var steered: [String] = []
            for await event in session.events {
                if case let .steered(msg) = event {
                    steered.append(msg)
                }
            }
            return steered
        }

        let result = await session.run(autoDenyConfirmations: true)
        let steeredEvents = await eventsTask.value

        #expect((try? result.get()) == "Mode switches verified")
        #expect(await session.currentInteractionMode() == .guide)

        let requests = await planner.requests
        try #require(requests.count == 4)
        #expect(requests[0].interactionMode == .guide)
        #expect(requests[1].interactionMode == .act)
        #expect(requests[2].interactionMode == .guide)

        // Only step 2 (in Act mode) actually executed a click on inputDriver; step 1 and step 3 were Guide dry-run previews
        let ops = await driver.recordedOperations
        #expect(ops.count == 1)

        #expect(steeredEvents.contains { $0.contains("Mode -> Act") })
        #expect(steeredEvents.contains { $0.contains("Mode -> Guide") })
    }

    @Test("OpenAICompatibleClient and AnthropicClient retry 429/502/503/504 up to 2 times with exponential backoff and format plain-language HTTP errors")
    func providerClientRetriesAndPlainLanguageErrors() async throws {
        let frame = try makeSolidFrame(red: 0.2, green: 0.3, blue: 0.4)
        let request = PlannerRequest(
            goal: "Test API",
            step: 1,
            maxSteps: 5,
            interactionMode: .act,
            frame: frame,
            windowContext: WindowContextSnapshot(),
            elements: [],
            history: [],
            steeringDirectives: [],
            correctionFeedback: nil
        )

        // 1. DeepSeek HTTP 401 -> no retries, plain-language error
        do {
            let testID = UUID().uuidString
            let attemptBox = NSLockProtectedInt()
            let sleeps = RecordedSleeps()
            MockHTTPRegistry.shared.register(id: testID) { req in
                attemptBox.increment()
                let resp = HTTPURLResponse(url: req.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!
                let body = Data(#"{"error":{"message":"Authentication Fails"}}"#.utf8)
                return (resp, body)
            }
            defer { MockHTTPRegistry.shared.unregister(id: testID) }

            let client = OpenAICompatibleClient(
                provider: .deepseek,
                baseURL: "https://api.deepseek.com/v1",
                model: "deepseek-flash",
                apiKey: "sk-testinvalidkey123456",
                session: makeMockSession(testID: testID),
                retryBaseDelay: .milliseconds(5),
                sleepHandler: { d in await sleeps.record(d) }
            )

            do {
                _ = try await client.planNextStep(request: request)
                Issue.record("Expected HTTP 401 error")
            } catch {
                #expect(error.localizedDescription == "DeepSeek rejected your API key (HTTP 401). Check it in Zeus Settings.")
            }
            #expect(attemptBox.value == 1)
            #expect(await sleeps.durations.isEmpty)
        }

        // 2. OpenAI HTTP 429 -> 503 -> 200 succeeds after 2 retries with exponential backoff [5ms, 10ms]
        do {
            let testID = UUID().uuidString
            let attemptBox = NSLockProtectedInt()
            let sleeps = RecordedSleeps()
            MockHTTPRegistry.shared.register(id: testID) { req in
                let idx = attemptBox.incrementAndGet()
                if idx == 1 {
                    return (HTTPURLResponse(url: req.url!, statusCode: 429, httpVersion: nil, headerFields: nil)!, Data("rate limit".utf8))
                } else if idx == 2 {
                    return (HTTPURLResponse(url: req.url!, statusCode: 503, httpVersion: nil, headerFields: nil)!, Data("unavailable".utf8))
                }
                let okJSON = #"{"model":"gpt-5.4","choices":[{"message":{"content":"ok","tool_calls":[{"function":{"name":"done","arguments":"{\"summary\":\"Recovered\"}"}}]}}]}"#
                return (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(okJSON.utf8))
            }
            defer { MockHTTPRegistry.shared.unregister(id: testID) }

            let client = OpenAICompatibleClient(
                provider: .openai,
                baseURL: "https://api.openai.com/v1",
                model: "gpt-5.4",
                apiKey: "sk-testvalidkey123456",
                session: makeMockSession(testID: testID),
                retryBaseDelay: .milliseconds(5),
                sleepHandler: { d in await sleeps.record(d) }
            )

            let response = try await client.planNextStep(request: request)
            #expect(response.toolCalls.first?.name == "done")
            #expect(attemptBox.value == 3)
            #expect(await sleeps.durations == [.milliseconds(5), .milliseconds(10)])
        }

        // 3. OpenAI persistent 502 -> 503 -> 504 stops at max 2 retries (3 total requests) and gives plain-language error
        do {
            let testID = UUID().uuidString
            let attemptBox = NSLockProtectedInt()
            let sleeps = RecordedSleeps()
            MockHTTPRegistry.shared.register(id: testID) { req in
                let idx = attemptBox.incrementAndGet()
                let code = [502, 503, 504][min(idx - 1, 2)]
                return (HTTPURLResponse(url: req.url!, statusCode: code, httpVersion: nil, headerFields: nil)!, Data("gateway error".utf8))
            }
            defer { MockHTTPRegistry.shared.unregister(id: testID) }

            let client = OpenAICompatibleClient(
                provider: .deepseek,
                baseURL: "https://api.deepseek.com/v1",
                model: "deepseek-flash",
                apiKey: "sk-testvalidkey123456",
                session: makeMockSession(testID: testID),
                retryBaseDelay: .milliseconds(7),
                sleepHandler: { d in await sleeps.record(d) }
            )

            do {
                _ = try await client.planNextStep(request: request)
                Issue.record("Expected HTTP 504 error")
            } catch {
                #expect(error.localizedDescription == "DeepSeek is temporarily unavailable (HTTP 504). Please retry in a moment.")
            }
            #expect(attemptBox.value == 3)
            #expect(await sleeps.durations == [.milliseconds(7), .milliseconds(14)])
        }

        // 4. AnthropicClient: HTTP 401 plain-language error + HTTP 429 retry recovery
        do {
            let testID401 = UUID().uuidString
            let attempt401 = NSLockProtectedInt()
            MockHTTPRegistry.shared.register(id: testID401) { req in
                attempt401.increment()
                return (HTTPURLResponse(url: req.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!, Data(#"{"error":{"message":"invalid x-api-key"}}"#.utf8))
            }
            defer { MockHTTPRegistry.shared.unregister(id: testID401) }

            let client401 = AnthropicClient(
                baseURL: "https://api.anthropic.com/v1",
                model: "claude-sonnet-4-6",
                apiKey: "sk-ant-invalid1234567890",
                session: makeMockSession(testID: testID401),
                retryBaseDelay: .milliseconds(5),
                sleepHandler: { _ in }
            )
            do {
                _ = try await client401.ping()
                Issue.record("Expected Anthropic 401 error")
            } catch {
                #expect(error.localizedDescription == "Anthropic rejected your API key (HTTP 401). Check it in Zeus Settings.")
            }
            #expect(attempt401.value == 1)

            let testIDRetry = UUID().uuidString
            let attemptRetry = NSLockProtectedInt()
            let sleeps = RecordedSleeps()
            MockHTTPRegistry.shared.register(id: testIDRetry) { req in
                let idx = attemptRetry.incrementAndGet()
                if idx <= 2 {
                    return (HTTPURLResponse(url: req.url!, statusCode: 429, httpVersion: nil, headerFields: nil)!, Data("overloaded".utf8))
                }
                let okJSON = #"{"model":"claude-sonnet-4-6","content":[{"type":"tool_use","name":"done","input":{"summary":"Anthropic recovered"}}]}"#
                return (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(okJSON.utf8))
            }
            defer { MockHTTPRegistry.shared.unregister(id: testIDRetry) }

            let clientRetry = AnthropicClient(
                baseURL: "https://api.anthropic.com/v1",
                model: "claude-sonnet-4-6",
                apiKey: "sk-ant-valid1234567890",
                session: makeMockSession(testID: testIDRetry),
                retryBaseDelay: .milliseconds(6),
                sleepHandler: { d in await sleeps.record(d) }
            )
            let res = try await clientRetry.planNextStep(request: request)
            #expect(res.toolCalls.first?.name == "done")
            #expect(attemptRetry.value == 3)
            #expect(await sleeps.durations == [.milliseconds(6), .milliseconds(12)])
        }

        // 5. Direct formatting checks for 403, 404, 429
        let msg403 = ProviderClientError.plainLanguageHTTPError(provider: .gemini, statusCode: 403, responseBody: "").localizedDescription
        #expect(msg403.contains("Gemini") && msg403.contains("HTTP 403"))
        let msg404 = ProviderClientError.plainLanguageHTTPError(provider: .openai, model: "gpt-5.4", statusCode: 404, responseBody: "").localizedDescription
        #expect(msg404.contains("gpt-5.4") && msg404.contains("HTTP 404") && msg404.contains("Zeus Settings"))
        let msg429 = ProviderClientError.plainLanguageHTTPError(provider: .openrouter, statusCode: 429, responseBody: "").localizedDescription
        #expect(msg429.contains("OpenRouter") && msg429.contains("HTTP 429"))
    }

    @Test("SessionTranscript sanitizes secrets/screenshots, persists via AgentSession, and prunes to max 30 most recent files")
    func sessionTranscriptSanitizedPersistenceAndPruning() async throws {
        let tempDir = try makeTempDirectory(prefix: "zeus-transcript")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let sessionsDir = tempDir.appendingPathComponent("sessions", isDirectory: true)

        // 1. Direct sanitization and round-trip check
        let leakyKey = "sk-ant-secret1234567890abcdef"
        let leakyGemini = "AIzaSyD-1234567890abcdefghijklmno"
        let leakyImage = "data:image/jpeg;base64,/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAAgGBgcGBQgHBwcJCQgK"
        var direct = SessionTranscript(
            sessionID: "../unsafe/session-id",
            goal: "Login using key \(leakyKey) and image \(leakyImage)",
            provider: .deepseek,
            model: "deepseek-flash",
            interactionMode: .act,
            reviewMode: .safe
        )
        direct.append(TranscriptStep(
            step: 1,
            actionSummary: "type \"Bearer topsecret1234567890\" with \(leakyGemini)",
            risk: RiskLevel.low.rawValue,
            verdict: "executed",
            logicalX: 320.5,
            logicalY: 180.25,
            frameChanged: true,
            latencyMs: 42,
            steeringDirectives: ["use x-api-key=secretvalue123"]
        ))
        direct.finalize(outcome: "completed", summary: "Finished without leaking \(leakyKey)")
        let savedURL = try direct.save(to: sessionsDir)

        #expect(savedURL.deletingLastPathComponent().standardizedFileURL == sessionsDir.standardizedFileURL)
        let rawJSON = try String(contentsOf: savedURL, encoding: .utf8)
        #expect(!rawJSON.contains(leakyKey))
        #expect(!rawJSON.contains(leakyGemini))
        #expect(!rawJSON.contains("/9j/4AAQSkZJRg"))
        #expect(!rawJSON.contains("topsecret1234567890"))
        #expect(!rawJSON.contains("secretvalue123"))
        #expect(rawJSON.contains("[REDACTED_KEY]"))
        #expect(rawJSON.contains("[REDACTED_IMAGE]"))

        let decoded = try SessionTranscript.load(sessionID: direct.sessionID, from: sessionsDir)
        #expect(decoded.steps.count == 1)
        #expect(decoded.steps[0].logicalX == 320.5)
        #expect(decoded.steps[0].logicalY == 180.25)
        #expect(decoded.steps[0].frameChanged == true)
        #expect(decoded.steps[0].latencyMs == 42)
        #expect(decoded.outcome == "completed")

        // 2. AgentSession persists transcript automatically at session end and redacts secure-field typing
        let agentSessionsDir = tempDir.appendingPathComponent("agent-sessions", isDirectory: true)
        var config = ZeusConfig()
        config.provider = .deepseek
        config.interactionMode = .act
        config.reviewMode = .never
        config.allowDestructiveInNeverMode = true
        config.includeAccessibilityContext = true

        let secureCtx = AccessibilitySnapshot(
            windowContext: WindowContextSnapshot(
                frontmostAppName: "Safari",
                frontmostBundleID: "com.apple.Safari",
                windowTitle: "Login",
                focusedRole: "AXSecureTextField",
                isSecureTextFieldFocused: true
            ),
            elements: []
        )

        let planner = RecordingPlanner { request in
            if request.step == 1 {
                return PlannerResponse(
                    toolCalls: [ToolCallPayload(name: "type_text", argumentsJSON: #"{"text":"SuperSecretPassword99!","submit":true}"#)],
                    assistantText: nil,
                    modelUsed: "mock",
                    latencyMs: 5
                )
            }
            return PlannerResponse(
                toolCalls: [ToolCallPayload(name: "done", argumentsJSON: #"{"summary":"Logged in"}"#)],
                assistantText: nil,
                modelUsed: "mock",
                latencyMs: 5
            )
        }

        let session = AgentSession(
            sessionID: "agent-e2e-transcript",
            goal: "Sign into portal",
            config: config,
            planner: planner,
            capturer: SyntheticScreenCapture(),
            inputDriver: DryRunInputDriver(),
            auditLogger: AuditLogger(logURL: tempDir.appendingPathComponent("audit.jsonl")),
            contextProvider: { _ in secureCtx },
            sessionsDirectory: agentSessionsDir,
            learningStore: SelfLearningStore(memoryURL: tempDir.appendingPathComponent("memory.json"))
        )
        await session.steer("Focus password input")
        let runResult = await session.run(autoDenyConfirmations: true)
        #expect((try? runResult.get()) == "Logged in")

        let persisted = try SessionTranscript.load(sessionID: "agent-e2e-transcript", from: agentSessionsDir)
        #expect(persisted.outcome == "completed")
        #expect(persisted.steps.count == 2)
        #expect(persisted.steps[0].verdict == "executed")
        #expect(persisted.steps[0].steeringDirectives == ["Focus password input"])
        #expect(persisted.steps[0].actionSummary.contains("[REDACTED_SECRET]"))
        let agentJSON = try String(contentsOf: SessionTranscript.fileURL(for: "agent-e2e-transcript", in: agentSessionsDir), encoding: .utf8)
        #expect(!agentJSON.contains("SuperSecretPassword99!"))

        // 3. Pruning retains max 30 most recent .json files out of 35
        let pruneDir = tempDir.appendingPathComponent("prune-sessions", isDirectory: true)
        try FileManager.default.createDirectory(at: pruneDir, withIntermediateDirectories: true)
        // Non-JSON file should never be deleted by pruning
        let keepNoteURL = pruneDir.appendingPathComponent("notes.txt")
        try Data("keep".utf8).write(to: keepNoteURL)

        let baseTime = Date(timeIntervalSince1970: 1_700_000_000)
        for index in 1...35 {
            let sid = String(format: "session-%02d", index)
            var t = SessionTranscript(
                sessionID: sid,
                goal: "Goal \(index)",
                provider: .demo,
                model: "demo-scripted",
                interactionMode: .guide,
                reviewMode: .dryRun
            )
            t.finalize(outcome: "completed", summary: "Done \(index)")
            let url = try t.save(to: pruneDir)
            let mtime = baseTime.addingTimeInterval(Double(index) * 10.0)
            try FileManager.default.setAttributes([.modificationDate: mtime], ofItemAtPath: url.path)
        }
        // Trigger one final prune pass after setting explicit deterministic mtimes
        try SessionTranscript.pruneOldFiles(in: pruneDir, maxRetainedFiles: 30)

        let remainingURLs = SessionTranscript.listTranscriptURLs(in: pruneDir)
        #expect(remainingURLs.count == 30)
        let remainingNames = Set(remainingURLs.map(\.lastPathComponent))
        for oldIndex in 1...5 {
            #expect(!remainingNames.contains(String(format: "session-%02d.json", oldIndex)))
        }
        for recentIndex in 6...35 {
            #expect(remainingNames.contains(String(format: "session-%02d.json", recentIndex)))
        }
        #expect(FileManager.default.fileExists(atPath: keepNoteURL.path))
    }

    @Test("Guide mode reports active annotations to planner and injects finish hint after repeated annotate calls")
    func guideModeActiveAnnotationsAndFinishHint() async throws {
        let geom = DisplayGeometry(logicalWidth: 1440, logicalHeight: 900)
        let ann = ScreenAnnotation(style: .callout, logicalX: 600, logicalY: 320, label: "New thread button")
        let renderedPrompt = PlannerPrompt.frameUserMessage(
            goal: "Highlight New thread",
            step: 2,
            maxSteps: 10,
            geometry: geom,
            windowContext: WindowContextSnapshot(frontmostAppName: "T3 Code", frontmostBundleID: "com.t3"),
            elements: [],
            excludedBlackoutApps: 0,
            recentHistory: ["Step 1: annotate[callout]"],
            steeringDirectives: [],
            correctionFeedback: nil,
            recoveryHint: nil,
            activeAnnotations: [ann]
        )
        #expect(renderedPrompt.contains("[ACTIVE ANNOTATIONS ON SCREEN"))
        #expect(renderedPrompt.contains("New thread button"))

        actor RepeatingAnnotatePlanner: VisionPlannerClient {
            var observedStep2Annotations: [ScreenAnnotation] = []
            var observedStep3RecoveryHint: String?

            func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
                if request.step == 1 {
                    return PlannerResponse(
                        toolCalls: [ToolCallPayload(name: "annotate", argumentsJSON: "{\"target\":{\"x\":500,\"y\":300},\"style\":\"callout\",\"label\":\"First highlight\"}")],
                        assistantText: nil,
                        modelUsed: "mock-guide",
                        latencyMs: 5
                    )
                }
                if request.step == 2 {
                    observedStep2Annotations = request.activeAnnotations
                    return PlannerResponse(
                        toolCalls: [ToolCallPayload(name: "annotate", argumentsJSON: "{\"target\":{\"x\":520,\"y\":320},\"style\":\"circle\",\"label\":\"Second highlight\"}")],
                        assistantText: nil,
                        modelUsed: "mock-guide",
                        latencyMs: 5
                    )
                }
                observedStep3RecoveryHint = request.recoveryHint
                return PlannerResponse(
                    toolCalls: [ToolCallPayload(name: "done", argumentsJSON: "{\"summary\":\"Highlighted UI cleanly.\"}")],
                    assistantText: "Done",
                    modelUsed: "mock-guide",
                    latencyMs: 5
                )
            }

            func ping() async throws -> PingResult {
                PingResult(ok: true, provider: .deepseek, model: "deepseek-flash", latencyMs: 1, message: "OK")
            }
        }

        let planner = RepeatingAnnotatePlanner()
        var config = ZeusConfig()
        config.interactionMode = .guide
        config.reviewMode = .safe
        config.includeAccessibilityContext = false
        config.maxSteps = 5

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zeus-guide-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let session = AgentSession(
            goal: "Highlight New thread",
            config: config,
            planner: planner,
            capturer: SyntheticScreenCapture(),
            inputDriver: DryRunInputDriver(),
            auditLogger: AuditLogger(logURL: tempDir.appendingPathComponent("audit.jsonl")),
            contextProvider: { _ in AccessibilitySnapshot(windowContext: WindowContextSnapshot(), elements: []) },
            sessionsDirectory: tempDir.appendingPathComponent("sessions"),
            learningStore: SelfLearningStore(memoryURL: tempDir.appendingPathComponent("memory.json"))
        )

        let res = await session.run(autoDenyConfirmations: true)
        #expect((try? res.get()) == "Highlighted UI cleanly.")
        let step2Anns = await planner.observedStep2Annotations
        let step3Hint = await planner.observedStep3RecoveryHint
        #expect(step2Anns.count == 1)
        #expect(step2Anns.first?.label == "First highlight")
        #expect(step3Hint?.contains("Do NOT annotate or clear again") == true)
    }
}

private final class NSLockProtectedInt: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = 0

    var value: Int {
        lock.lock()
        let v = storage
        lock.unlock()
        return v
    }

    func increment() {
        lock.lock()
        storage += 1
        lock.unlock()
    }

    func incrementAndGet() -> Int {
        lock.lock()
        storage += 1
        let v = storage
        lock.unlock()
        return v
    }
}
