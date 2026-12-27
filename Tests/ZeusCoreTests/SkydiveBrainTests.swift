import CoreGraphics
import Foundation
import ImageIO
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
                  body["max_tokens"] == nil,
                  let messages = body["messages"] as? [[String: Any]],
                  let blocks = messages.last?["content"] as? [[String: Any]],
                  blocks.compactMap({ ($0["image_url"] as? [String: String])?["detail"] }) == ["auto", "high"],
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
            let jpeg = try #require(CGImageSourceCreateWithData(crop.jpegData as CFData, nil))
            let image = try #require(CGImageSourceCreateImageAtIndex(jpeg, 0, nil))
            #expect(image.width == 1280 && image.height == 800)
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
        let planner = ChartPlanner("zoom", [[zoom], [zoom], [zoom], [finish]])
        _ = try await run(planner)
        let crops = await planner.requests.map { $0.zoomedCropImageData != nil }
        #expect(crops == [false, true, true, false])
    }

    @Test func blockedZoomEscapesGracefullyWithAskUser() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let fullZoom = ToolCallPayload(name: "zoom_inspect", argumentsJSON: #"{"box_2d":[0,0,1000,1000]}"#)
        let planner = ChartPlanner("zoom", [[fullZoom], [fullZoom], [fullZoom], [finish]])
        var config = ZeusConfig()
        config.interactionMode = .act
        config.provider = .deepseek
        config.model = "primary"
        config.includeAccessibilityContext = false
        config.speedProfile = .fastest
        config.maxSteps = 8
        let session = AgentSession(
            sessionID: UUID().uuidString,
            goal: "Click the composer",
            config: config,
            planner: planner,
            capturer: SyntheticScreenCapture(),
            inputDriver: DryRunInputDriver(),
            auditLogger: AuditLogger(logURL: dir.appendingPathComponent("audit.jsonl")),
            contextProvider: { _ in AccessibilitySnapshot(windowContext: WindowContextSnapshot(), elements: []) },
            sessionsDirectory: dir.appendingPathComponent("sessions"),
            learningStore: SelfLearningStore(memoryURL: dir.appendingPathComponent("memory.json"))
        )

        let summary = try await session.run(autoDenyConfirmations: true).get()
        #expect(summary.contains("clarify") || summary.contains("locate") || summary.contains("point"))
        #expect(await planner.requests.count == 2)
        var events: [SessionEvent] = []
        for await event in session.events { events.append(event) }
        #expect(events.contains {
            if case .askedUser = $0 { return true }
            return false
        })
    }

    @Test func redundantOpenAppSkippedWhenAlreadyFrontmost() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let planner = ChartPlanner("open-skip", [
            [.init(name: "open_app", argumentsJSON: #"{"app":"T3 Code (Beta)"}"#)],
            [finish],
        ])
        let driver = DryRunInputDriver()
        var config = ZeusConfig()
        config.interactionMode = .act
        config.reviewMode = .safe
        config.speedProfile = .fastest
        config.maxSteps = 5
        let t3Context = WindowContextSnapshot(
            frontmostAppName: "T3 Code (Beta)",
            frontmostBundleID: "com.t3tools.t3code",
            windowTitle: "Zeus Thread"
        )
        let session = AgentSession(
            sessionID: UUID().uuidString,
            goal: "Write hello",
            config: config,
            planner: planner,
            capturer: SyntheticScreenCapture(),
            inputDriver: driver,
            auditLogger: AuditLogger(logURL: dir.appendingPathComponent("audit.jsonl")),
            contextProvider: { _ in AccessibilitySnapshot(windowContext: t3Context, elements: []) },
            sessionsDirectory: dir.appendingPathComponent("sessions"),
            learningStore: SelfLearningStore(memoryURL: dir.appendingPathComponent("memory.json"))
        )
        _ = try await session.run(autoDenyConfirmations: true).get()
        #expect(await driver.recordedOperations.isEmpty)
        let requests = await planner.requests
        try #require(requests.count == 2)
        #expect(requests[1].recoveryHint?.contains("ALREADY the frontmost window") == true)
    }

    @Test func duplicateAnnotationsDeduplicated() async throws {
        let dupAnnotate = ToolCallPayload(name: "annotate", argumentsJSON: #"{"style":"circle","target":{"x":541,"y":955},"label":"T3 Dock"}"#)
        let planner = ChartPlanner("dup-ann", [[dupAnnotate], [dupAnnotate], [finish]])
        let events = try await run(planner)
        let marks = events.compactMap { event -> ScreenAnnotation? in
            if case let .annotated(m) = event { return m }
            return nil
        }
        #expect(marks.count == 1)
    }

    @Test func conversationHistoryInjectedAndAskUserEmitsAskedUserEvent() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let planner = ChartPlanner("ask", [[.init(name: "ask_user", argumentsJSON: #"{"question":"What text should I type?"}"#)]])
        var config = ZeusConfig()
        config.interactionMode = .act
        config.speedProfile = .fastest
        let prior = [
            ConversationTurn(role: .user, text: "Open TextEdit and write something"),
            ConversationTurn(role: .assistant, text: "What should I write?", isQuestion: true),
        ]
        let session = AgentSession(
            sessionID: UUID().uuidString,
            goal: "Write Zeus is online",
            config: config,
            planner: planner,
            capturer: SyntheticScreenCapture(),
            inputDriver: DryRunInputDriver(),
            auditLogger: AuditLogger(logURL: dir.appendingPathComponent("audit.jsonl")),
            contextProvider: { _ in AccessibilitySnapshot(windowContext: WindowContextSnapshot(), elements: []) },
            sessionsDirectory: dir.appendingPathComponent("sessions"),
            learningStore: SelfLearningStore(memoryURL: dir.appendingPathComponent("memory.json")),
            conversationContext: prior
        )
        let reply = try await session.run(autoDenyConfirmations: true).get()
        #expect(reply == "What text should I type?")
        let reqs = await planner.requests
        #expect(reqs.first?.conversationContext == prior)

        var events: [SessionEvent] = []
        for await ev in session.events { events.append(ev) }
        #expect(events.contains {
            if case let .askedUser(q) = $0 { return q == "What text should I type?" }
            return false
        })

        let sampleFrame = try await SyntheticScreenCapture().capture()
        let rendered = PlannerPrompt.frameUserMessage(
            goal: "Write Zeus is online", step: 1, maxSteps: 10,
            geometry: sampleFrame.geometry, windowContext: WindowContextSnapshot(),
            elements: [], excludedBlackoutApps: 0, recentHistory: [],
            steeringDirectives: [], correctionFeedback: nil,
            conversationContext: prior
        )
        #expect(rendered.contains("[CONVERSATION HISTORY (SAME LIVE THREAD)]"))
        #expect(rendered.contains("User: Open TextEdit and write something"))
        #expect(rendered.contains("Zeus asked: What should I write?"))
    }

    @Test func cmdWIsClassifiedDestructive() {
        let risk = SafetyGate.classifyRisk(
            action: .hotkey(keys: ["cmd", "w"]),
            context: WindowContextSnapshot(frontmostAppName: "T3 Code", frontmostBundleID: "com.t3tools.t3code")
        )
        #expect(risk == .destructive)
    }

    @Test func typeTextSummaryPreservesSentencesAndFocusedFieldContext() async throws {
        let text = "Hello! This is a full 68-character TextEdit sentence without cutoff."
        let action = DesktopAction.typeText(text: text, submit: false)
        #expect(action.summary == "type \"\(text)\"")

        let sampleFrame = try await SyntheticScreenCapture().capture()
        let textAreaCtx = WindowContextSnapshot(
            frontmostAppName: "TextEdit",
            frontmostBundleID: "com.apple.TextEdit",
            windowTitle: "Untitled",
            focusedRole: "AXTextArea",
            isSecureTextFieldFocused: false,
            focusedValuePreview: "Zeus Skydive UX test passed"
        )
        let renderedArea = PlannerPrompt.frameUserMessage(
            goal: "Done typing?", step: 2, maxSteps: 10,
            geometry: sampleFrame.geometry, windowContext: textAreaCtx,
            elements: [], excludedBlackoutApps: 0, recentHistory: [],
            steeringDirectives: [], correctionFeedback: nil
        )
        #expect(renderedArea.contains("focused_field: AXTextArea value=\"Zeus Skydive UX test passed\""))

        let secureCtx = WindowContextSnapshot(
            frontmostAppName: "Keychain",
            frontmostBundleID: "com.apple.keychainaccess",
            windowTitle: "Password",
            focusedRole: "AXSecureTextField",
            isSecureTextFieldFocused: true,
            focusedValuePreview: "should-never-appear"
        )
        let renderedSecure = PlannerPrompt.frameUserMessage(
            goal: "Check focus", step: 1, maxSteps: 10,
            geometry: sampleFrame.geometry, windowContext: secureCtx,
            elements: [], excludedBlackoutApps: 0, recentHistory: [],
            steeringDirectives: [], correctionFeedback: nil
        )
        #expect(renderedSecure.contains("focused_field: AXSecureTextField [SECURE]"))
        #expect(!renderedSecure.contains("should-never-appear"))
    }

    @Test func fastestProfile() {
        #expect(SpeedProfile.fastest.stepSettleMilliseconds == 50)
    }
}
