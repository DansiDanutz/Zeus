import CoreGraphics
import Foundation
import Testing
import ZeusBrain
import ZeusCore
import ZeusDesktop

private func makeSolidImageP11(width: Int = 1000, height: Int = 500) -> CGImage {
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

private func makeFrameP11(width: Int = 1000, height: Int = 500) -> CapturedFrame {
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
        cgImage: makeSolidImageP11(width: width, height: height),
        thumbnail16x16: Array(repeating: 0, count: 256),
        epoch: 1
    )
}

private final class MockOllamaP11URLProtocol: URLProtocol {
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
            headerFields: ["Content-Type": "application/json"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: payload)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite("SkydivePhase11", .serialized)
struct SkydivePhase11Tests {
    @Test("LocalROIGrounder.ollamaNativeBaseURL strips trailing slashes and /v1 cleanly")
    func nativeBaseURLStripping() {
        #expect(LocalROIGrounder.ollamaNativeBaseURL(from: "http://127.0.0.1:11434/v1") == "http://127.0.0.1:11434")
        #expect(LocalROIGrounder.ollamaNativeBaseURL(from: "http://127.0.0.1:11434/v1/") == "http://127.0.0.1:11434")
        #expect(LocalROIGrounder.ollamaNativeBaseURL(from: "http://127.0.0.1:11434/") == "http://127.0.0.1:11434")
        #expect(LocalROIGrounder.ollamaNativeBaseURL(from: "http://127.0.0.1:11434/V1") == "http://127.0.0.1:11434")
    }

    @Test("LocalROIGrounder skips cold chat calls while triggering /api/generate warmup and executes when warm")
    func localROIGrounderColdGuardAndWarmRun() async throws {
        defer { MockOllamaP11URLProtocol.handler = nil }

        let lock = NSLock()
        var pathsCalled: [String] = []
        var warmupPayloads: [[String: Any]] = []
        var warmModelsJSON = Data(#"{"models":[]}"#.utf8)

        MockOllamaP11URLProtocol.handler = { req, bodyData in
            let path = req.url?.path ?? ""
            lock.withLock { pathsCalled.append(path) }

            if path == "/api/ps" {
                let data = lock.withLock { warmModelsJSON }
                return (200, data)
            }
            if path == "/api/generate" {
                if let json = try? JSONSerialization.jsonObject(with: bodyData) as? [String: Any] {
                    lock.withLock { warmupPayloads.append(json) }
                }
                return (200, Data(#"{"done":true}"#.utf8))
            }
            if path == "/v1/chat/completions" {
                let reply = #"{"model":"qwen3-vl:8b-instruct","choices":[{"message":{"content":"{\"x\":340,\"y\":185,\"found\":true}"}}]}"#
                return (200, Data(reply.utf8))
            }
            return (404, Data())
        }

        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [MockOllamaP11URLProtocol.self]
        let mockSession = URLSession(configuration: cfg)

        let coldWarmCheck = await LocalROIGrounder.isModelWarm(
            model: "qwen3-vl:8b-instruct",
            baseURL: "http://mock.ollama.local:11434/v1",
            session: mockSession
        )
        #expect(coldWarmCheck == false)

        let image = makeSolidImageP11()
        let geom = DisplayGeometry(
            displayID: 1,
            logicalOriginX: 0,
            logicalOriginY: 0,
            logicalWidth: 1000,
            logicalHeight: 500,
            pixelWidth: 1000,
            pixelHeight: 500,
            backingScaleFactor: 1.0,
            imageWidth: 1000,
            imageHeight: 500
        )

        let coldResult = await LocalROIGrounder.ground(
            query: "peak candle",
            in: image,
            geometry: geom,
            baseURL: "http://mock.ollama.local:11434/v1",
            model: "qwen3-vl:8b-instruct",
            session: mockSession,
            skipIfCold: true
        )
        #expect(coldResult == nil)

        // Allow background warmup task to fire
        let warmupDeadline = ContinuousClock.now + .seconds(30)
        while ContinuousClock.now < warmupDeadline {
            let hasGenerate = lock.withLock { pathsCalled.contains("/api/generate") }
            if hasGenerate { break }
            try? await Task.sleep(for: .milliseconds(10))
        }

        let coldPaths = lock.withLock { pathsCalled }
        let recordedWarmups = lock.withLock { warmupPayloads }
        #expect(!coldPaths.contains("/v1/chat/completions"))
        #expect(coldPaths.contains("/api/generate"))
        #expect(recordedWarmups.first?["keep_alive"] as? String == "10m")

        // Now mark model warm via /api/ps (also verifying :latest normalization)
        lock.withLock {
            pathsCalled.removeAll()
            warmModelsJSON = Data(#"{"models":[{"name":"qwen3-vl:8b-instruct:latest"}]}"#.utf8)
        }
        #expect(await LocalROIGrounder.isModelWarm(
            model: "qwen3-vl:8b-instruct",
            baseURL: "http://mock.ollama.local:11434/v1",
            session: mockSession
        ) == true)

        let warmResult = await LocalROIGrounder.ground(
            query: "peak candle",
            in: image,
            geometry: geom,
            baseURL: "http://mock.ollama.local:11434/v1",
            model: "qwen3-vl:8b-instruct",
            session: mockSession,
            skipIfCold: true
        )
        #expect(warmResult != nil)
        #expect(abs((warmResult?.normX ?? 0) - 340.0) < 0.01)
        #expect(abs((warmResult?.normY ?? 0) - 185.0) < 0.01)
        #expect(lock.withLock { pathsCalled.contains("/v1/chat/completions") })
    }

    @Test("VisualActionVerifier.makeLocalOllamaEscalator skips /chat/completions when cold and skipIfCold=true")
    func verifierEscalatorColdGuard() async {
        defer { MockOllamaP11URLProtocol.handler = nil }

        let lock = NSLock()
        var pathsCalled: [String] = []
        MockOllamaP11URLProtocol.handler = { req, _ in
            let path = req.url?.path ?? ""
            lock.withLock { pathsCalled.append(path) }
            if path == "/api/ps" {
                return (200, Data(#"{"models":[]}"#.utf8))
            }
            if path == "/api/generate" {
                return (200, Data(#"{"done":true}"#.utf8))
            }
            return (200, Data(#"{"choices":[{"message":{"content":"{\"verdict\":\"confirmed\",\"reason\":\"ok\"}"}}]}"#.utf8))
        }

        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [MockOllamaP11URLProtocol.self]
        let mockSession = URLSession(configuration: cfg)

        let escalator = VisualActionVerifier.makeLocalOllamaEscalator(
            baseURL: "http://mock.ollama.local:11434/v1",
            model: "qwen3-vl:8b-instruct",
            session: mockSession,
            skipIfCold: true
        )
        let frame = makeFrameP11()
        let verdict = await escalator("click Save", frame, frame)
        #expect(verdict == nil)

        let escalatorDeadline = ContinuousClock.now + .seconds(30)
        while ContinuousClock.now < escalatorDeadline {
            let sawWarmup = lock.withLock { pathsCalled.contains("/api/generate") }
            if sawWarmup { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        let recorded = lock.withLock { pathsCalled }
        #expect(!recorded.contains("/v1/chat/completions"))
        #expect(recorded.contains("/api/ps"))
    }

    @Test("OpenAIResponsesClient handles response.failed SSE and non-streaming failed status with session reset")
    func openAIResponsesFailedStatusHandling() async throws {
        defer { MockOllamaP11URLProtocol.handler = nil }

        let sseFailed = OpenAIResponsesClient.parseResponsesSSEEvent([
            "type": "response.failed",
            "response": [
                "id": "resp_err_1",
                "model": "gpt-6-luna",
                "status": "failed",
                "error": ["message": "Rate limit exceeded on stream"],
            ],
        ])
        #expect(sseFailed.responseID == "resp_err_1")
        #expect(sseFailed.errorMessage == "Rate limit exceeded on stream")
        #expect(sseFailed.endsStream == true)

        let lock = NSLock()
        var turnCounter = 0
        MockOllamaP11URLProtocol.handler = { _, _ in
            let current = lock.withLock {
                turnCounter += 1
                return turnCounter
            }
            if current == 1 {
                let okBody = #"{"id":"resp_step_1","model":"gpt-6-luna","status":"completed","output_text":"done \"ok\""}"#
                return (200, Data(okBody.utf8))
            }
            let failedBody = #"{"id":"resp_step_2","model":"gpt-6-luna","status":"failed","error":{"message":"Upstream failure"}}"#
            return (200, Data(failedBody.utf8))
        }

        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [MockOllamaP11URLProtocol.self]
        let mockSession = URLSession(configuration: cfg)

        let client = OpenAIResponsesClient(
            baseURL: "https://mock.openai.local/v1",
            model: "gpt-6-luna",
            apiKey: "sk-test",
            session: mockSession
        )
        let frame = makeFrameP11()
        let req1 = PlannerRequest(
            goal: "Test fail reset",
            step: 1,
            maxSteps: 4,
            interactionMode: .act,
            frame: frame,
            windowContext: WindowContextSnapshot(),
            elements: [],
            history: [],
            steeringDirectives: [],
            correctionFeedback: nil,
            useCoordinateGrid: false,
            useStreamingCommands: false
        )
        _ = try await client.planNextStep(request: req1)
        #expect(client.currentPreviousResponseID() == "resp_step_1")

        let req2 = PlannerRequest(
            goal: "Test fail reset",
            step: 2,
            maxSteps: 4,
            interactionMode: .act,
            frame: frame,
            windowContext: WindowContextSnapshot(),
            elements: [],
            history: [],
            steeringDirectives: [],
            correctionFeedback: nil,
            useCoordinateGrid: false,
            useStreamingCommands: false
        )
        var threwFailedError = false
        do {
            _ = try await client.planNextStep(request: req2)
        } catch {
            threwFailedError = error.localizedDescription.contains("Upstream failure")
        }
        #expect(threwFailedError == true)
        #expect(client.currentPreviousResponseID() == nil)
    }
}
