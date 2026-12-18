import CoreGraphics
import Foundation
import Testing
import ZeusBrain
import ZeusCore
import ZeusDesktop

private final class FastModeProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        do {
            let raw: Any
            if let stream = request.httpBodyStream {
                stream.open()
                defer { stream.close() }
                raw = try JSONSerialization.jsonObject(with: stream)
            } else {
                raw = try JSONSerialization.jsonObject(with: request.httpBody ?? Data())
            }
            guard let body = raw as? [String: Any],
                  let thinking = body["thinking"] as? [String: String], thinking["type"] == "disabled",
                  body["max_tokens"] as? Int == 8192,
                  let messages = body["messages"] as? [[String: Any]],
                  let blocks = messages.last?["content"] as? [[String: Any]],
                  blocks.compactMap({ ($0["image_url"] as? [String: String])?["detail"] }) == ["high", "high"],
                  (blocks.first?["text"] as? String)?.contains("[ZOOMED CROP INSPECTION] detail") == true,
                  let url = request.url,
                  let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
            else { throw URLError(.badServerResponse) }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(#"{"choices":[{"message":{"content":"ok"}}]}"#.utf8))
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }
}

private let finish = ToolCallPayload(name: "done", argumentsJSON: #"{"summary":"Finished"}"#)

private actor ChartPlanner: VisionPlannerClient {
    let model: String
    let turns: [[ToolCallPayload]]
    private(set) var requests: [PlannerRequest] = []

    init(_ model: String, _ turns: [[ToolCallPayload]] = []) {
        self.model = model
        self.turns = turns
    }

    func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
        requests.append(request)
        if model == "cancel" { throw CancellationError() }
        guard request.step <= turns.count else { throw URLError(.cannotConnectToHost) }
        return PlannerResponse(toolCalls: turns[request.step - 1], assistantText: nil, modelUsed: model, latencyMs: 1)
    }

    func ping() async throws -> PingResult {
        PingResult(ok: true, provider: .deepseek, model: model, latencyMs: 1, message: "OK")
    }
}

@Suite("SkydiveBrain")
struct SkydiveBrainTests {
    private func run(_ planner: VisionPlannerClient) async throws -> [SessionEvent] {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        var config = ZeusConfig()
        config.interactionMode = .act
        config.provider = .deepseek
        config.model = "primary"
        config.includeAccessibilityContext = false
        config.speedProfile = .fastest
        config.maxSteps = 5
        let driver = DryRunInputDriver()
        let session = AgentSession(
            sessionID: UUID().uuidString, goal: "Point out the top and button on this chart", config: config,
            planner: planner, capturer: SyntheticScreenCapture(), inputDriver: driver,
            auditLogger: AuditLogger(logURL: dir.appendingPathComponent("audit.jsonl")),
            contextProvider: { _ in AccessibilitySnapshot(windowContext: WindowContextSnapshot(), elements: []) },
            sessionsDirectory: dir.appendingPathComponent("sessions"),
            learningStore: SelfLearningStore(memoryURL: dir.appendingPathComponent("memory.json"))
        )
        let summary = try await session.run(autoDenyConfirmations: true).get()
        #expect(summary == "Finished")
        #expect(await driver.recordedOperations.isEmpty)
        var events: [SessionEvent] = []
        for await event in session.events { events.append(event) }
        return events
    }

    @Test func gridAndCrop() async throws {
        let frame = try await SyntheticScreenCapture().capture()
        let source = try #require(frame.cgImage)
        let grid = CoordinateGridOverlay.render(onto: source)
        #expect(grid.width == source.width && grid.height == source.height)
        let before = try #require(source.dataProvider?.data)
        let after = try #require(grid.dataProvider?.data)
        #expect((before as Data) != (after as Data))
        for box in [
            Box2D(ymin: 350, xmin: 200, ymax: 750, xmax: 600),
            Box2D(ymin: 0.35, xmin: 0.2, ymax: 0.75, xmax: 0.6, unit: .unit01),
            Box2D(ymin: 315, xmin: 288, ymax: 675, xmax: 864, unit: .pixels)
        ] {
            let crop = try #require(CoordinateGridOverlay.cropAndCalibrate(from: source, box: box, geometry: frame.geometry))
            #expect(crop.image.width == 1280 && crop.image.height == 800)
            #expect(crop.jpegData.starts(with: [0xff, 0xd8]))
            #expect(crop.cropSummary == "Zoomed crop covers global 0..1000 X:[200..600] Y:[350..750]")
        }
        let tiny = Box2D(ymin: 0, xmin: 0, ymax: 10, xmax: 10, unit: .pixels)
        #expect(CoordinateGridOverlay.cropAndCalibrate(from: source, box: tiny, geometry: frame.geometry) == nil)
    }

    private func request() async throws -> PlannerRequest {
        let frame = try await SyntheticScreenCapture().capture()
        return PlannerRequest(goal: "Point", step: 1, maxSteps: 3, interactionMode: .act, frame: frame,
                              windowContext: WindowContextSnapshot(), elements: [], history: [],
                              steeringDirectives: [], correctionFeedback: nil, deepSeekFastMode: true,
                              zoomedCropImageData: frame.imageData, zoomedCropNote: "detail")
    }

    @Test func fastModePayload() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FastModeProtocol.self]
        let client = OpenAICompatibleClient(provider: .deepseek, baseURL: "https://example.invalid",
                                            model: "flash", apiKey: "mock", session: URLSession(configuration: config),
                                            maxRetries: 0)
        let result = try await client.planNextStep(request: request())
        #expect(result.assistantText == "ok")
    }

    @Test func fallbackOrderAndEvent() async throws {
        let primary = ChartPlanner("primary")
        let sonnet = ChartPlanner("claude-sonnet-5-5")
        let luna = ChartPlanner("gpt-6-luna")
        let kimi = ChartPlanner("kimi-k2.5")
        let free = ChartPlanner("auto:free-only", [[finish]])
        let client = FallbackVisionPlannerClient(primaryName: "primary", primary: primary, fallbacks: [
            (.anthropic, sonnet.model, sonnet), (.openai, luna.model, luna),
            (.kimi, kimi.model, kimi), (.freellmapi, free.model, free)
        ])
        let events = try await run(client)
        for planner in [primary, sonnet, luna, kimi, free] { #expect(await planner.requests.count == 1) }
        #expect(events.contains {
            if case let .fallbackActivated(from, to, reason) = $0 {
                return from == "primary" && to == free.model && reason.contains("after primary failed:")
            }
            return false
        })
        #expect(try await client.ping().model == "primary")
    }

    @Test func cancellationStopsFallback() async throws {
        let spare = ChartPlanner("spare", [[finish]])
        let client = FallbackVisionPlannerClient(primaryName: "primary", primary: ChartPlanner("cancel"),
                                                  fallbacks: [(.openai, "spare", spare)])
        await #expect(throws: CancellationError.self) { try await client.planNextStep(request: request()) }
        #expect(await spare.requests.isEmpty)
    }

    @Test func chartInOneTurn() async throws {
        let planner = ChartPlanner("chart", [[
            .init(name: "annotate", argumentsJSON: #"{"style":"arrow","target":{"x":200,"y":100},"label":"TOP"}"#),
            .init(name: "annotate", argumentsJSON: #"{"style":"circle","target":{"x":500,"y":800},"label":"BOTTOM"}"#),
            .init(name: "annotate", argumentsJSON: #"{"style":"line","target":{"x":100,"y":800},"to":{"x":750,"y":800},"label":"Support","duration_seconds":60}"#),
            .init(name: "say", argumentsJSON: #"{"text":"Marked both."}"#), finish
        ]])
        let events = try await run(planner)
        #expect(await planner.requests.count == 1)
        let marks = events.compactMap { event -> ScreenAnnotation? in
            if case let .annotated(mark) = event { return mark }
            return nil
        }
        #expect(marks.map(\.label) == ["TOP", "BOTTOM", "Support"])
        #expect(marks.last?.endLogicalX == 1080 && marks.last?.endLogicalY == 720)
        #expect(marks.last?.ttlSeconds == 45)
        #expect(events.contains { if case .spoke("Marked both.") = $0 { return true }; return false })
    }

    @Test func zoomOnNextRequest() async throws {
        let planner = ChartPlanner("zoom", [
            [.init(name: "zoom_inspect", argumentsJSON: #"{"box_2d":[350,200,750,600],"reason":"Find peak"}"#)],
            [.init(name: "say", argumentsJSON: #"{"text":"Checking"}"#)], [finish]
        ])
        _ = try await run(planner)
        let requests = await planner.requests
        try #require(requests.count == 3)
        #expect(requests[0].zoomedCropImageData == nil)
        #expect(requests[1].zoomedCropImageData?.starts(with: [0xff, 0xd8]) == true)
        #expect(requests[1].zoomedCropNote == "Zoomed crop covers global 0..1000 X:[200..600] Y:[350..750]")
        #expect(requests[2].zoomedCropImageData == nil)
    }

    @Test func repeatedZoomStopsAfterTwoCrops() async throws {
        let zoom = ToolCallPayload(name: "zoom_inspect", argumentsJSON: #"{"box_2d":[350,200,750,600]}"#)
        let planner = ChartPlanner("zoom", [[zoom], [zoom], [zoom], [zoom], [finish]])
        _ = try await run(planner)
        let crops = await planner.requests.map { $0.zoomedCropImageData != nil }
        #expect(crops == [false, true, true, false, false])
    }

    @Test func fastestProfile() {
        #expect(SpeedProfile.fastest.stepSettleMilliseconds == 50)
    }
}
