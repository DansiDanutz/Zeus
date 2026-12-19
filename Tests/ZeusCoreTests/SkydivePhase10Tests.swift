import CoreGraphics
import Foundation
import Testing
import ZeusBrain
import ZeusCore
import ZeusDesktop
import ZeusVoice

private func makeSolidImageP10(width: Int = 1280, height: Int = 720) -> CGImage {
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
    ctx.setFillColor(CGColor(red: 0.1, green: 0.12, blue: 0.16, alpha: 1.0))
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return ctx.makeImage()!
}

private func makeFrameP10(width: Int = 1280, height: Int = 720) -> CapturedFrame {
    let geom = DisplayGeometry(
        displayID: 1,
        logicalOriginX: 0,
        logicalOriginY: 0,
        logicalWidth: Double(width),
        logicalHeight: Double(height),
        pixelWidth: width,
        pixelHeight: height,
        backingScaleFactor: 1.0,
        imageWidth: width,
        imageHeight: height
    )
    return CapturedFrame(
        geometry: geom,
        imageData: Data([0xFF, 0xD8, 0xFF, 0xD9]),
        mimeType: "image/jpeg",
        cgImage: makeSolidImageP10(width: width, height: height),
        thumbnail16x16: Array(repeating: 0, count: 256),
        epoch: 1
    )
}

private actor StaticCapturerP10: ScreenCapturing {
    let frame: CapturedFrame
    init(frame: CapturedFrame) { self.frame = frame }
    func capture(maxDimension: Int, blackoutBundleIDs: [String]) async throws -> CapturedFrame { frame }
    func invalidateCachedFrame() async {}
    func clearFrameBarrier() async {}
    func currentFrameEpoch() async -> UInt64 { frame.epoch }
    func waitForSettledFrame(afterEpoch: UInt64, maxWaitMs: Int, maxDimension: Int, blackoutBundleIDs: [String]) async throws -> CapturedFrame { frame }
}

private actor RecordingDriverP10: DesktopInputDriver {
    private(set) var clickedPoints: [CGPoint] = []
    func move(to point: CGPoint) async throws {}
    func click(at point: CGPoint, button: MouseButton, clicks: Int) async throws { clickedPoints.append(point) }
    func holdMouse(button: MouseButton) async throws {}
    func releaseMouse(button: MouseButton) async throws {}
    func drag(from start: CGPoint, to end: CGPoint) async throws {}
    func drawPath(_ points: [CGPoint]) async throws {}
    func scroll(at point: CGPoint?, deltaX: Double, deltaY: Double) async throws {}
    func typeText(_ text: String, submit: Bool) async throws {}
    func hotkey(_ keys: [String]) async throws {}
    func openApp(_ name: String) async throws {}
    func openURL(_ urlString: String) async throws {}
}

private actor ScriptedQueryPlannerP10: VisionPlannerClient {
    private var called = 0
    func ping() async throws -> PingResult {
        PingResult(ok: true, provider: .demo, model: "query-p10", latencyMs: 1, message: "OK")
    }
    func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
        PlannerResponse(toolCalls: [], assistantText: nil, modelUsed: "query-p10", latencyMs: 1)
    }
    nonisolated func streamNextStep(request: PlannerRequest) -> AsyncThrowingStream<PlannerStreamEvent, Error> {
        AsyncThrowingStream { cont in
            Task {
                let idx = await self.nextTurn()
                if idx == 0 {
                    cont.yield(.action(.click(target: .query("Invisible Button"), button: .left, clicks: 1)))
                }
                cont.yield(.action(.done(summary: "Clicked invisible target")))
                cont.yield(.completed(modelUsed: "query-p10", latencyMs: 1, ttftMs: 1, usage: nil, rawAssistantText: nil))
                cont.finish()
            }
        }
    }
    private func nextTurn() -> Int {
        defer { called += 1 }
        return called
    }
}

private final class MockResponsesURLProtocolP10: URLProtocol {
    nonisolated(unsafe) static var handler: ((URLRequest, Data) -> (Int, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var bodyData = request.httpBody ?? Data()
        if bodyData.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buf = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let read = stream.read(&buf, maxLength: buf.count)
                if read > 0 {
                    bodyData.append(buf, count: read)
                } else {
                    break
                }
            }
        }
        let (status, payload) = Self.handler?(request, bodyData) ?? (500, Data())
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: status,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "text/event-stream"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: payload)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite("SkydivePhase10", .serialized)
struct SkydivePhase10Tests {
    @Test("VoiceTranscriber.makeSilentWarmupWAV produces valid 16kHz mono PCM16 WAV header and size")
    func silentWarmupWAVHeaderAndSize() throws {
        let data = VoiceTranscriber.makeSilentWarmupWAV(durationMs: 250, sampleRate: 16_000)
        #expect(data.count == 44 + (250 * 16 * 2))
        func u16(_ offset: Int) -> Int { Int(data[offset]) + (Int(data[offset + 1]) << 8) }
        func u32(_ offset: Int) -> Int { u16(offset) + (u16(offset + 2) << 16) }

        #expect(data.prefix(4) == Data("RIFF".utf8))
        #expect(u32(4) == data.count - 8)
        #expect(data[8..<16] == Data("WAVEfmt ".utf8))
        #expect(u32(16) == 16)
        #expect(u16(20) == 1)
        #expect(u16(22) == 1)
        #expect(u32(24) == 16_000)
        #expect(u32(28) == 32_000)
        #expect(u16(32) == 2)
        #expect(u16(34) == 16)
        #expect(data[36..<40] == Data("data".utf8))
        #expect(u32(40) == data.count - 44)
        #expect(data.dropFirst(44).allSatisfy { $0 == 0 })
    }

    @Test("OpenAIResponsesClient builds payloads, parses SSE deltas/completions, and manages previous_response_id lifecycle")
    func openAIResponsesPayloadSSEAndState() async throws {
        let frame = makeFrameP10()
        let req1 = PlannerRequest(
            goal: "Open settings",
            step: 1,
            maxSteps: 10,
            interactionMode: .act,
            frame: frame,
            windowContext: WindowContextSnapshot(),
            elements: [],
            history: [],
            steeringDirectives: [],
            correctionFeedback: nil,
            useCoordinateGrid: false,
            useStreamingCommands: true
        )
        let p1 = OpenAIResponsesClient.buildResponsesPayload(
            request: req1,
            model: "gpt-6-luna",
            previousResponseID: nil,
            streaming: true
        )
        #expect(p1["previous_response_id"] == nil)
        #expect(p1["store"] as? Bool == true)
        #expect(p1["stream"] as? Bool == true)
        #expect(p1["max_output_tokens"] as? Int == 512)

        let req2 = PlannerRequest(
            goal: "Open settings",
            step: 2,
            maxSteps: 10,
            interactionMode: .act,
            frame: frame,
            windowContext: WindowContextSnapshot(),
            elements: [],
            history: [],
            steeringDirectives: [],
            correctionFeedback: nil,
            useCoordinateGrid: false,
            useStreamingCommands: true,
            omitImageBecauseUnchanged: true
        )
        let p2 = OpenAIResponsesClient.buildResponsesPayload(
            request: req2,
            model: "gpt-6-luna",
            previousResponseID: "resp_turn_1",
            streaming: true
        )
        #expect(p2["previous_response_id"] as? String == "resp_turn_1")
        let inputItems = try #require(p2["input"] as? [[String: Any]])
        let contentBlocks = try #require(inputItems.first?["content"] as? [[String: Any]])
        #expect(contentBlocks.count == 1)
        #expect(contentBlocks.first?["type"] as? String == "input_text")

        // SSE event parsing checks
        let deltaEvt = OpenAIResponsesClient.parseResponsesSSEEvent([
            "type": "response.output_text.delta",
            "delta": "done \"ok\"\n",
        ])
        #expect(deltaEvt.text == "done \"ok\"\n")

        let refusalEvt = OpenAIResponsesClient.parseResponsesSSEEvent([
            "type": "response.refusal.delta",
            "delta": "Cannot access private info",
        ])
        #expect(refusalEvt.refusal == "Cannot access private info")

        let incompleteEvt = OpenAIResponsesClient.parseResponsesSSEEvent([
            "type": "response.incomplete",
            "response": [
                "id": "resp_inc",
                "model": "gpt-6-luna",
                "status": "incomplete",
                "incomplete_details": ["reason": "max_output_tokens"],
            ],
        ])
        #expect(incompleteEvt.finishedCleanly == false)
        #expect(incompleteEvt.finishReason == "max_output_tokens")

        let completedEvt = OpenAIResponsesClient.parseResponsesSSEEvent([
            "type": "response.completed",
            "response": [
                "id": "resp_42",
                "model": "gpt-6-luna",
                "status": "completed",
                "usage": [
                    "input_tokens": 900,
                    "output_tokens": 12,
                    "input_tokens_details": ["cached_tokens": 640],
                ],
            ],
        ])
        #expect(completedEvt.responseID == "resp_42")
        #expect(completedEvt.finishedCleanly == true)
        #expect(completedEvt.usage?.inputTokens == 900)
        #expect(completedEvt.usage?.cachedTokens == 640)

        // End-to-end stateful previous_response_id chaining & steering reset over URLProtocol
        var recordedPreviousIDs: [String?] = []
        MockResponsesURLProtocolP10.handler = { _, bodyData in
            let bodyJSON = (try? JSONSerialization.jsonObject(with: bodyData) as? [String: Any]) ?? [:]
            recordedPreviousIDs.append(bodyJSON["previous_response_id"] as? String)
            let turnIndex = recordedPreviousIDs.count
            let sse = """
            data: {"type":"response.output_text.delta","delta":"done \\"step \(turnIndex)\\"\\n"}

            data: {"type":"response.completed","response":{"id":"resp_\(turnIndex)","model":"gpt-6-luna","status":"completed","usage":{"input_tokens":500,"output_tokens":6,"input_tokens_details":{"cached_tokens":256}}}}

            """
            return (200, Data(sse.utf8))
        }
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [MockResponsesURLProtocolP10.self]
        let mockSession = URLSession(configuration: cfg)
        let client = OpenAIResponsesClient(
            baseURL: "https://mock.openai.local/v1",
            model: "gpt-6-luna",
            apiKey: "sk-test",
            session: mockSession
        )

        for try await _ in client.streamNextStep(request: req1) {}
        for try await _ in client.streamNextStep(request: req2) {}

        let steeredReq3 = PlannerRequest(
            goal: "Open settings",
            step: 3,
            maxSteps: 10,
            interactionMode: .act,
            frame: frame,
            windowContext: WindowContextSnapshot(),
            elements: [],
            history: [],
            steeringDirectives: ["Switch to sidebar"],
            correctionFeedback: nil,
            useCoordinateGrid: false,
            useStreamingCommands: true
        )
        for try await _ in client.streamNextStep(request: steeredReq3) {}

        let newGoalReq = PlannerRequest(
            goal: "Different goal",
            step: 1,
            maxSteps: 10,
            interactionMode: .act,
            frame: frame,
            windowContext: WindowContextSnapshot(),
            elements: [],
            history: [],
            steeringDirectives: [],
            correctionFeedback: nil,
            useCoordinateGrid: false,
            useStreamingCommands: true
        )
        for try await _ in client.streamNextStep(request: newGoalReq) {}

        #expect(recordedPreviousIDs.count == 4)
        #expect(recordedPreviousIDs[0] == nil)
        #expect(recordedPreviousIDs[1] == "resp_1")
        #expect(recordedPreviousIDs[2] == nil)
        #expect(recordedPreviousIDs[3] == nil)
        MockResponsesURLProtocolP10.handler = nil
    }

    @Test("LocalROIGrounder remaps ROI coordinates, parses model JSON cleanly, and AgentSession falls back to localGrounderProvider")
    func localROIGrounderAndSessionFallback() async throws {
        let geom = DisplayGeometry(
            displayID: 2,
            logicalOriginX: 1440,
            logicalOriginY: 100,
            logicalWidth: 1000,
            logicalHeight: 500,
            pixelWidth: 2000,
            pixelHeight: 1000,
            backingScaleFactor: 2.0,
            imageWidth: 1000,
            imageHeight: 500
        )

        let full = LocalROIGrounder.remapROIPoint(roiNormX: 500, roiNormY: 200, roi: nil, geometry: geom)
        #expect(abs(full.fullNormX - 500.0) < 0.001)
        #expect(abs(full.fullNormY - 200.0) < 0.001)
        #expect(abs(full.logicalPoint.x - 1940.0) < 0.001)
        #expect(abs(full.logicalPoint.y - 200.0) < 0.001)

        let roi = Box2D(ymin: 200, xmin: 400, ymax: 600, xmax: 800, unit: .grid1000)
        let cropped = LocalROIGrounder.remapROIPoint(roiNormX: 500, roiNormY: 500, roi: roi, geometry: geom)
        #expect(abs(cropped.fullNormX - 600.0) < 0.001)
        #expect(abs(cropped.fullNormY - 400.0) < 0.001)
        #expect(abs(cropped.logicalPoint.x - 2040.0) < 0.001)
        #expect(abs(cropped.logicalPoint.y - 300.0) < 0.001)

        let directParsed = LocalROIGrounder.parseGroundingJSON(#"<think>checking</think>```json{"x": 340, "y": 185, "found": true}```"#)
        #expect(directParsed?.x == 340 && directParsed?.y == 185)
        let nestedParsed = LocalROIGrounder.parseGroundingJSON(#"{"point":{"x":120,"y":880}}"#)
        #expect(nestedParsed?.x == 120 && nestedParsed?.y == 880)
        let arrayParsed = LocalROIGrounder.parseGroundingJSON(#"{"point":[450, 625]}"#)
        #expect(arrayParsed?.x == 450 && arrayParsed?.y == 625)
        #expect(LocalROIGrounder.parseGroundingJSON(#"{"found":false}"#) == nil)
        #expect(LocalROIGrounder.parseGroundingJSON(#"{"x":1200,"y":500}"#) == nil)

        // End-to-end AgentSession `.query("Invisible Button")` falling back to localGrounderProvider when AX & OCR miss
        var cfg = ZeusConfig()
        cfg.provider = .demo
        cfg.interactionMode = .act
        cfg.reviewMode = .never
        cfg.fastCommandRoutingEnabled = false
        cfg.selfLearningEnabled = false
        cfg.useStreamingCommands = true
        cfg.enableVisualActionVerifier = false
        cfg.maxSteps = 2

        let driver = RecordingDriverP10()
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("zeus-p10-ground-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let session = AgentSession(
            goal: "Click Invisible Button",
            config: cfg,
            planner: ScriptedQueryPlannerP10(),
            capturer: StaticCapturerP10(frame: makeFrameP10(width: 1000, height: 1000)),
            inputDriver: driver,
            auditLogger: AuditLogger(logURL: tempDir.appendingPathComponent("audit.jsonl")),
            contextProvider: { _ in AccessibilitySnapshot(windowContext: WindowContextSnapshot(), elements: []) },
            ocrProvider: { _, _ in [] },
            sessionsDirectory: tempDir,
            closeButtonInspector: { _ in nil },
            localGrounderProvider: { query, _, _ in
                query == "Invisible Button" ? CGPoint(x: 412, y: 288) : nil
            }
        )
        let res = await session.run(autoDenyConfirmations: true)
        if case .failure(let err) = res {
            Issue.record("Expected local grounder fallback to click target, got \(err)")
        }
        #expect(await driver.clickedPoints == [CGPoint(x: 412, y: 288)])
    }

    @Test("VisualActionVerifier handles Tier-1 local verdicts and escalates ONLY on .uncertain")
    func visualActionVerifierTiering() async {
        let frame = makeFrameP10(width: 640, height: 360)
        let sameWindow = WindowContextSnapshot(frontmostAppName: "Safari", frontmostBundleID: "com.apple.Safari", windowTitle: "Home")
        let changedWindow = WindowContextSnapshot(frontmostAppName: "Safari", frontmostBundleID: "com.apple.Safari", windowTitle: "Settings")

        let winConfirmed = VisualActionVerifier.evaluateLocal(ActionVerificationContext(
            actionSummary: "click Settings",
            beforeWindow: sameWindow,
            afterWindow: changedWindow,
            lumaDelta: 0.0,
            changedTileFraction: 0.0,
            beforeFrame: frame,
            afterFrame: frame
        ))
        #expect({ if case .confirmed = winConfirmed { return true }; return false }())

        let zeroChange = VisualActionVerifier.evaluateLocal(ActionVerificationContext(
            actionSummary: "click Dead Button",
            beforeWindow: sameWindow,
            afterWindow: sameWindow,
            lumaDelta: 0.0005,
            changedTileFraction: 0.0,
            beforeFrame: frame,
            afterFrame: frame
        ))
        #expect({ if case .contradicted = zeroChange { return true }; return false }())

        let ambiguousCtx = ActionVerificationContext(
            actionSummary: "toggle Small Switch",
            beforeWindow: sameWindow,
            afterWindow: sameWindow,
            lumaDelta: 0.012,
            changedTileFraction: 0.0625,
            beforeFrame: frame,
            afterFrame: frame
        )
        #expect({ if case .uncertain = VisualActionVerifier.evaluateLocal(ambiguousCtx) { return true }; return false }())

        actor EscCounter {
            var count = 0
            func inc() { count += 1 }
        }
        let counter = EscCounter()
        _ = await VisualActionVerifier.verify(ActionVerificationContext(
            actionSummary: "click Dead Button",
            beforeWindow: sameWindow,
            afterWindow: sameWindow,
            lumaDelta: 0.0001,
            changedTileFraction: 0.0,
            beforeFrame: frame,
            afterFrame: frame
        )) { _, _, _ in
            await counter.inc()
            return .confirmed(reason: "should not run")
        }
        #expect(await counter.count == 0)

        let finalVerdict = await VisualActionVerifier.verify(ambiguousCtx) { _, _, _ in
            await counter.inc()
            return .confirmed(reason: "Switch toggled on")
        }
        #expect(await counter.count == 1)
        #expect(finalVerdict == .confirmed(reason: "Switch toggled on"))

        #expect(VisualActionVerifier.parseVisualVerdictJSON(#"<think>x</think>{"verdict":"contradicted","reason":"Dialog remained open"}"#) == .contradicted(reason: "Dialog remained open"))
    }

    @Test("ZeusConfig decodes P10 fields backward-compatibly and EvalOptions parses --local-grounder")
    func configDefaultsAndEvalOptions() throws {
        let decoded = try JSONDecoder().decode(ZeusConfig.self, from: Data("{}".utf8))
        #expect(decoded.useOpenAIResponsesAPI == true)
        #expect(decoded.enableLocalROIGrounder == false)
        #expect(decoded.localGrounderModel == "qwen3-vl:8b-instruct")
        #expect(decoded.enableVisualActionVerifier == true)

        let opts = EvalOptions.parse(["--local-grounder", "--json"])
        #expect(opts.localGrounder == true)
        #expect(opts.json == true)
    }
}
