import CoreGraphics
import Foundation
import Testing
import ZeusBrain
import ZeusCore
import ZeusDesktop
import ZeusVoice

private final class P1StreamVerifyProtocol: URLProtocol {
    nonisolated(unsafe) static var lastBody: [String: Any]?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let data: Data
        if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buf = [UInt8](repeating: 0, count: 4096)
            var out = Data()
            while stream.hasBytesAvailable {
                let n = stream.read(&buf, maxLength: buf.count)
                if n <= 0 { break }
                out.append(buf, count: n)
            }
            data = out
        } else {
            data = request.httpBody ?? Data()
        }
        P1StreamVerifyProtocol.lastBody = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        let sse = "data: {\"model\":\"deepseek-chat\",\"choices\":[{\"delta\":{\"content\":\"done \\\"ok\\\"\\n\"},\"finish_reason\":\"stop\"}],\"usage\":{\"prompt_tokens\":900,\"prompt_cache_hit_tokens\":0,\"completion_tokens\":6}}\n\ndata: [DONE]\n\n"
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(sse.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Suite("SkydiveSpeedP1")
struct SkydiveSpeedP1Tests {
    @Test func streamingRequestSetsCompactCapAndAutoDetail() async throws {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [P1StreamVerifyProtocol.self]
        let session = URLSession(configuration: cfg)
        let client = OpenAICompatibleClient(
            provider: .deepseek,
            baseURL: "https://api.deepseek.com/v1",
            model: "deepseek-chat",
            apiKey: "test-key",
            session: session
        )
        let frame = try await SyntheticScreenCapture().capture(maxDimension: 1280)
        let req = PlannerRequest(
            goal: "Click top center",
            step: 1,
            maxSteps: 1,
            interactionMode: .act,
            frame: frame,
            windowContext: WindowContextSnapshot(),
            elements: [],
            history: [],
            steeringDirectives: [],
            correctionFeedback: nil,
            deepSeekFastMode: true,
            useStreamingCommands: true
        )
        for try await _ in client.streamNextStep(request: req) {}
        let body = P1StreamVerifyProtocol.lastBody ?? [:]
        #expect((body["max_tokens"] as? NSNumber)?.intValue == 512)
        let thinking = body["thinking"] as? [String: String]
        #expect(thinking?["type"] == "disabled")
        let messages = body["messages"] as? [[String: Any]] ?? []
        let content = messages.last?["content"] as? [[String: Any]] ?? []
        let details = content.compactMap { ($0["image_url"] as? [String: String])?["detail"] }
        #expect(details == ["auto"])
    }

    @Test func streamingPromptUnder1500CharsAndControlsAreCapped() {
        #expect(PlannerPrompt.streamingSystemPrompt(interactionMode: .act).count < 1500)
        #expect(PlannerPrompt.streamingSystemPrompt(interactionMode: .guide).count < 1500)

        let elements = (1...70).map { idx in
            UIElementSummary(
                elementID: idx,
                role: "AXButton",
                title: "Item \(idx)",
                label: "Item \(idx)",
                value: "",
                frameX: Double(idx * 10),
                frameY: 100,
                frameWidth: 40,
                frameHeight: 20,
                normalizedCenterX: 100,
                normalizedCenterY: 100
            )
        }
        let msg = PlannerPrompt.frameUserMessage(
            goal: "Click item",
            step: 1,
            maxSteps: 4,
            geometry: DisplayGeometry(logicalWidth: 1440, logicalHeight: 900, pixelWidth: 2880, pixelHeight: 1800, backingScaleFactor: 2.0, imageWidth: 1280, imageHeight: 800),
            windowContext: WindowContextSnapshot(),
            elements: elements,
            excludedBlackoutApps: 0,
            recentHistory: [],
            steeringDirectives: [],
            correctionFeedback: nil
        )
        #expect(msg.contains("[#60]"))
        #expect(!msg.contains("[#61]"))
    }

    /// The checks just before a click only ask which window is in front.
    @Test func aWindowOnlyLookReadsNoControls() {
        let geometry = DisplayGeometry(logicalWidth: 1440, logicalHeight: 900, pixelWidth: 2880, pixelHeight: 1800, backingScaleFactor: 2.0, imageWidth: 1280, imageHeight: 800)
        #expect(AccessibilityInspector.captureSnapshot(geometry: geometry, maxElements: 0).elements.isEmpty)
    }

    @Test func configDefaultsAndGoalGridDetection() {
        let cfg = ZeusConfig()
        #expect(cfg.showVLMCoordinateGrid == false)
        #expect(cfg.useLiveOnDeviceSpeech == false)

        #expect(AgentSession.goalNeedsCoordinateGrid("Point the top and bottom of this ETHUSDT chart"))
        #expect(AgentSession.goalNeedsCoordinateGrid("Draw a circle in Freeform"))
        #expect(!AgentSession.goalNeedsCoordinateGrid("Click the Reply button in Mail"))
    }

    @Test func nonUIFixesSelfLearningVoiceAndDryRunRelease() async throws {
        #expect(SelfLearningStore.isDurablePreferenceDirective("Always confirm before sending email"))
        #expect(!SelfLearningStore.isDurablePreferenceDirective("why did it fail?"))
        #expect(!SelfLearningStore.isHealthyPlaybook(goal: "draw", steps: ["Sorry, I cannot draw"]))
        #expect(SelfLearningStore.isHealthyPlaybook(goal: "open notes", steps: ["open Notes", "done: opened"]))

        #expect(VoiceTranscriber.normalizeRecognizedTranscript("open 3 t code and free form with deep seek") == "open T3 Code and Freeform with DeepSeek")

        let driver = DryRunInputDriver()
        try await driver.holdMouse(button: .left)
        try await driver.move(to: CGPoint(x: 120, y: 240))
        await driver.releaseAllHeld()
        let ops = await driver.recordedOperations
        #expect(ops == ["holdMouse(left)", "dragMove(120, 240, left)", "releaseMouse(left)"])
    }
}
