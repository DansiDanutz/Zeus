import CoreGraphics
import Foundation
import Testing
import ZeusBrain
import ZeusCore
import ZeusDesktop

private func makeBlankCGImage(width: Int = 1280, height: Int = 720) -> CGImage {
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
    ctx.setFillColor(CGColor(red: 0.08, green: 0.1, blue: 0.14, alpha: 1.0))
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return ctx.makeImage()!
}

private struct Phase6MockCapturer: ScreenCapturing {
    let frame: CapturedFrame

    func capture(maxDimension: Int, blackoutBundleIDs: [String]) async throws -> CapturedFrame {
        frame
    }

    func invalidateCachedFrame() async {}
    func clearFrameBarrier() async {}
    func currentFrameEpoch() async -> UInt64 { 1 }
    func waitForSettledFrame(
        afterEpoch: UInt64,
        maxWaitMs: Int,
        maxDimension: Int,
        blackoutBundleIDs: [String]
    ) async throws -> CapturedFrame? {
        nil
    }
}

private actor Phase6MockDriver: DesktopInputDriver {
    private(set) var clickedPoints: [CGPoint] = []
    private(set) var releaseAllHeldCalled = false

    func move(to point: CGPoint) async throws {}
    func click(at point: CGPoint, button: MouseButton, clicks: Int) async throws {
        clickedPoints.append(point)
    }
    func holdMouse(button: MouseButton) async throws {}
    func releaseMouse(button: MouseButton) async throws {}
    func drag(from start: CGPoint, to end: CGPoint) async throws {}
    func drawPath(_ points: [CGPoint]) async throws {}
    func scroll(at point: CGPoint?, deltaX: Double, deltaY: Double) async throws {}
    func typeText(_ text: String, submit: Bool) async throws {}
    func hotkey(_ keys: [String]) async throws {}
    func openApp(_ name: String) async throws {}
    func openURL(_ urlString: String) async throws {}
    func releaseAllHeld() async {
        releaseAllHeldCalled = true
    }
}

private final class MockLiveBackend: LiveMultimodalBackend, @unchecked Sendable {
    let backendName = "mock-live"
    let maxVideoFPS: Double = 1.0
    let audioSampleRate: Int = 16_000
    let events: AsyncStream<LiveMultimodalEvent>

    private let continuation: AsyncStream<LiveMultimodalEvent>.Continuation
    private let lock = NSLock()
    private(set) var connectedCount = 0
    private(set) var disconnected = false
    private(set) var toolResponses: [(callID: String, name: String, json: String)] = []

    init() {
        var cont: AsyncStream<LiveMultimodalEvent>.Continuation!
        self.events = AsyncStream { c in cont = c }
        self.continuation = cont
    }

    func connect(interactionMode: InteractionMode, speakAudio: Bool) async throws {
        lock.withLock { connectedCount += 1 }
        continuation.yield(.connected(backend: backendName))
    }

    func sendAudioPCM16(_ pcmData: Data, sampleRate: Int) async {}
    func sendVideoFrame(_ jpegData: Data) async {}
    func sendText(_ text: String) async {}

    func sendToolResponse(callID: String, name: String, responseJSON: String) async {
        lock.withLock {
            toolResponses.append((callID, name, responseJSON))
        }
    }

    func disconnect() async {
        lock.withLock { disconnected = true }
        continuation.finish()
    }

    func emit(_ event: LiveMultimodalEvent) {
        continuation.yield(event)
    }

    func snapshotToolResponses() -> [(callID: String, name: String, json: String)] {
        lock.withLock { toolResponses }
    }

    func isDisconnected() -> Bool {
        lock.withLock { disconnected }
    }
}

private actor LockedBox<Value> {
    var value: Value
    init(_ value: Value) { self.value = value }
    func append<T>(_ item: T) where Value == [T] { value.append(item) }
}

@Suite("SkydivePhase6")
struct SkydivePhase6Tests {
    @Test("SemanticTargetResolver scores AX elements, role hints, and ordinals")
    func semanticAXResolution() {
        let elements = [
            UIElementSummary(
                elementID: 1,
                role: "AXStaticText",
                title: "Search",
                frameX: 50,
                frameY: 40,
                frameWidth: 100,
                frameHeight: 20,
                normalizedCenterX: 0.1,
                normalizedCenterY: 0.05
            ),
            UIElementSummary(
                elementID: 2,
                role: "AXSearchField",
                title: "Search messages",
                frameX: 120,
                frameY: 80,
                frameWidth: 260,
                frameHeight: 32,
                normalizedCenterX: 0.25,
                normalizedCenterY: 0.1
            ),
            UIElementSummary(
                elementID: 3,
                role: "AXButton",
                title: "Export",
                frameX: 400,
                frameY: 100,
                frameWidth: 80,
                frameHeight: 30,
                normalizedCenterX: 0.44,
                normalizedCenterY: 0.12
            ),
            UIElementSummary(
                elementID: 4,
                role: "AXButton",
                title: "Export",
                frameX: 400,
                frameY: 220,
                frameWidth: 80,
                frameHeight: 30,
                normalizedCenterX: 0.44,
                normalizedCenterY: 0.24
            ),
        ]

        let searchHit = SemanticTargetResolver.resolveAX(query: "Search box", in: elements)
        #expect(searchHit?.elementID == 2)
        #expect(searchHit?.via == "ax")

        let secondExport = SemanticTargetResolver.resolveAX(query: "second Export button", in: elements)
        #expect(secondExport?.elementID == 4)

        let lastButton = SemanticTargetResolver.resolveAX(query: "last Export", in: elements)
        #expect(lastButton?.elementID == 4)
    }

    @Test("SemanticTargetResolver resolves OCR fallback and ordinals")
    func semanticOCRResolution() {
        let items = [
            OCRTextItem(
                text: "Open Report",
                confidence: 0.96,
                logicalX: 100,
                logicalY: 120,
                logicalWidth: 90,
                logicalHeight: 20,
                normalizedCenterX: 0.14,
                normalizedCenterY: 0.13
            ),
            OCRTextItem(
                text: "Open Invoice",
                confidence: 0.95,
                logicalX: 100,
                logicalY: 260,
                logicalWidth: 100,
                logicalHeight: 20,
                normalizedCenterX: 0.15,
                normalizedCenterY: 0.27
            ),
        ]
        let secondOpen = SemanticTargetResolver.resolveOCR(query: "2nd Open", in: items)
        #expect(secondOpen?.via == "ocr")
        #expect(secondOpen?.label == "Open Invoice")
        #expect(secondOpen?.logicalPoint.y == 270)
    }

    @Test("CLISubscriptionHelpers lockdown args, sanitized env, and stream parsing")
    func cliSubscriptionHelpers() {
        let codexArgs = CLISubscriptionHelpers.codexArguments(framePath: "/tmp/f.jpg", model: "gpt-6-luna")
        #expect(codexArgs.contains("--ephemeral"))
        #expect(codexArgs.contains("--skip-git-repo-check"))
        #expect(codexArgs.contains("read-only"))
        #expect(codexArgs.contains("--json"))
        #expect(codexArgs.contains("/tmp/f.jpg"))
        #expect(codexArgs.contains("gpt-6-luna"))

        let claudeArgs = CLISubscriptionHelpers.claudeArguments(systemPrompt: "sys", model: "sonnet")
        #expect(claudeArgs.contains("--restricted"))
        #expect(claudeArgs.contains("--strict-mcp-config"))
        #expect(claudeArgs.contains("--no-session-persistence"))
        #expect(claudeArgs.contains("none"))
        if let toolsIdx = claudeArgs.firstIndex(of: "--tools") {
            #expect(claudeArgs[toolsIdx + 1] == "")
        } else {
            Issue.record("Missing --tools flag")
        }

        let cleanEnv = CLISubscriptionHelpers.sanitizedEnvironment(base: [
            "HOME": "/Users/tester",
            "PATH": "/usr/bin:/bin",
            "OPENAI_API_KEY": "sk-secret",
            "ANTHROPIC_API_KEY": "ak-secret",
            "CODEX_TOKEN": "ct",
            "CLAUDE_SESSION": "cs",
            "DEEPSEEK_API_KEY": "ds",
        ])
        #expect(cleanEnv["OPENAI_API_KEY"] == nil)
        #expect(cleanEnv["ANTHROPIC_API_KEY"] == nil)
        #expect(cleanEnv["CODEX_TOKEN"] == nil)
        #expect(cleanEnv["CLAUDE_SESSION"] == nil)
        #expect(cleanEnv["DEEPSEEK_API_KEY"] == nil)
        #expect(cleanEnv["PATH"]?.contains("/Users/tester/.local/bin") == true)
        #expect(cleanEnv["PATH"]?.contains("/opt/homebrew/bin") == true)

        let codexDelta = CLISubscriptionHelpers.parseCodexJSONLine(#"{"type":"agent_message.delta","delta":"click 100"}"#)
        #expect(codexDelta.textDelta == "click 100")
        let codexDone = CLISubscriptionHelpers.parseCodexJSONLine(#"{"type":"item.completed","item":{"type":"agent_message","text":"done \"ok\""}}"#)
        #expect(codexDone.completedText == #"done "ok""#)
        let codexErr = CLISubscriptionHelpers.parseCodexJSONLine(#"{"type":"turn.failed","error":{"message":"rate limit"}}"#)
        #expect(codexErr.errorMessage == "rate limit")

        let claudeDelta = CLISubscriptionHelpers.parseClaudeJSONLine(#"{"type":"stream_event","event":{"delta":{"text":"arrow 1 2 3 4"}}}"#)
        #expect(claudeDelta.textDelta == "arrow 1 2 3 4")
        let claudeResult = CLISubscriptionHelpers.parseClaudeJSONLine(#"{"type":"result","is_error":false,"result":"done \"Finished\""}"#)
        #expect(claudeResult.completedText == #"done "Finished""#)
        let claudeErr = CLISubscriptionHelpers.parseClaudeJSONLine(#"{"type":"result","is_error":true,"result":"auth missing"}"#)
        #expect(claudeErr.errorMessage == "auth missing")

        let store = KeychainStore()
        let codexCred = store.resolveCredential(for: .chatgptCLI, environment: [:], allowKeychain: false)
        let claudeCred = store.resolveCredential(for: .claudeCodeCLI, environment: [:], allowKeychain: false)
        #expect(!ProviderKind.chatgptCLI.requiresAPIKey)
        #expect(!ProviderKind.claudeCodeCLI.requiresAPIKey)
        #expect(codexCred.apiKey == nil)
        #expect(codexCred.source == "cli-subscription")
        #expect(claudeCred.apiKey == nil)
        #expect(claudeCred.source == "cli-subscription")
    }

    @Test("Gemini & OpenAI live WebSocket payload builders and event parsers")
    func liveSocketPayloadsAndParsers() throws {
        let setupAct = GeminiLiveMultimodalClient.buildSetupPayload(
            model: "gemini-4-live",
            interactionMode: .act,
            speakAudio: false
        )
        let setupDict = try #require(setupAct["setup"] as? [String: Any])
        #expect(setupDict["model"] as? String == "models/gemini-4-live")
        #expect(setupDict["contextWindowCompression"] != nil)
        #expect(setupDict["sessionResumption"] != nil)
        let genCfg = try #require(setupDict["generationConfig"] as? [String: Any])
        #expect(genCfg["mediaResolution"] as? String == "MEDIA_RESOLUTION_LOW")
        let actDecls = GeminiLiveMultimodalClient.toolDeclarations(interactionMode: .act).compactMap { $0["name"] as? String }
        let guideDecls = GeminiLiveMultimodalClient.toolDeclarations(interactionMode: .guide).compactMap { $0["name"] as? String }
        #expect(actDecls.contains("act"))
        #expect(!guideDecls.contains("act"))

        let geminiToolJSON = #"{"toolCall":{"functionCalls":[{"id":"c1","name":"act","args":{"lines":["click @\"t1\""]}}]}}"#
        let parsedGemini = GeminiLiveMultimodalClient.parseServerMessage(data: Data(geminiToolJSON.utf8))
        #expect(parsedGemini == [.toolCall(LiveToolCallPayload(
            id: "c1",
            name: "act",
            lines: [#"click @"t1""#],
            argumentsJSON: parsedGemini.first.flatMap { if case let .toolCall(c) = $0 { return c.argumentsJSON } else { return nil } } ?? "{}"
        ))])

        let geminiCancel = GeminiLiveMultimodalClient.parseServerMessage(data: Data(#"{"toolCallCancellation":{"ids":["c1"]}}"#.utf8))
        #expect(geminiCancel == [.toolCancelled(ids: ["c1"])])

        let openAIUpdate = OpenAIRealtimeMultimodalClient.buildSessionUpdatePayload(interactionMode: .guide, speakAudio: true)
        let openAISession = try #require(openAIUpdate["session"] as? [String: Any])
        let openAITools = (openAISession["tools"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
        #expect(!openAITools.contains("act"))
        #expect(openAITools.contains("draw"))

        let imgPayload = OpenAIRealtimeMultimodalClient.buildImageItemPayload(Data([0xFF, 0xD8, 0xFF]), itemID: "img-1")
        let imgItem = try #require(imgPayload["item"] as? [String: Any])
        let imgContent = try #require((imgItem["content"] as? [[String: Any]])?.first)
        #expect(imgContent["detail"] as? String == "low")

        let openaiToolMsg = #"{"type":"response.output_item.done","item":{"type":"function_call","call_id":"call_42","name":"find","arguments":"{\"target\":\"Save\"}"}}"#
        let parsedOpenAI = OpenAIRealtimeMultimodalClient.parseServerEvent(data: Data(openaiToolMsg.utf8))
        #expect(parsedOpenAI.count == 1)
        if case let .toolCall(call) = parsedOpenAI.first {
            #expect(call.id == "call_42")
            #expect(call.name == "find")
            #expect(call.target == "Save")
        } else {
            Issue.record("Expected OpenAI function_call event")
        }
    }

    @Test("LiveMultimodalCoordinator executes draw, say, and voice stop kill switch")
    func liveCoordinatorLoopAndKillSwitch() async throws {
        let geom = DisplayGeometry(
            displayID: 1,
            logicalOriginX: 0,
            logicalOriginY: 0,
            logicalWidth: 1000,
            logicalHeight: 1000,
            backingScaleFactor: 2.0,
            imageWidth: 1280,
            imageHeight: 720
        )
        let frame = CapturedFrame(
            geometry: geom,
            imageData: Data([0xFF, 0xD8, 0xFF, 0xD9]),
            mimeType: "image/jpeg",
            cgImage: makeBlankCGImage(),
            thumbnail16x16: Array(repeating: 0, count: 256)
        )
        let backend = MockLiveBackend()
        let driver = Phase6MockDriver()
        let drawn = LockedBox<[ScreenAnnotation]>([])
        let captions = LockedBox<[String]>([])

        var cfg = ZeusConfig()
        cfg.interactionMode = .act
        cfg.reviewMode = .never

        let coordinator = LiveMultimodalCoordinator(
            backend: backend,
            capturer: Phase6MockCapturer(frame: frame),
            inputDriver: driver,
            config: cfg,
            onCaption: { txt in Task { await captions.append(txt) } },
            onAnnotate: { ann in Task { await drawn.append(ann) } },
            snapshotProvider: { _ in AccessibilitySnapshot(windowContext: WindowContextSnapshot(), elements: []) },
            closeButtonInspector: { _ in nil }
        )

        try await coordinator.start()

        backend.emit(.toolCall(LiveToolCallPayload(
            id: "draw-1",
            name: "draw",
            lines: [#"ellipse 500 500 120 60 "Peak" color=gold @g1 keep"#]
        )))
        backend.emit(.toolCall(LiveToolCallPayload(
            id: "say-1",
            name: "say",
            text: "Highlighted peak"
        )))
        backend.emit(.toolCall(LiveToolCallPayload(
            id: "act-1",
            name: "act",
            lines: ["click 250 400"]
        )))

        let waitDeadline = ContinuousClock.now + .seconds(20)
        while ContinuousClock.now < waitDeadline {
            if backend.snapshotToolResponses().count >= 3,
               await drawn.value.count >= 1,
               await captions.value.count >= 1 {
                break
            }
            try await Task.sleep(for: .milliseconds(10))
        }

        let responses = backend.snapshotToolResponses()
        #expect(responses.count == 3)
        #expect(await drawn.value.count == 1)
        #expect(await drawn.value.first?.style == .ellipse)
        #expect(await drawn.value.first?.annotationID == "g1")
        #expect(await drawn.value.first?.keep == true)
        #expect(await captions.value == ["Highlighted peak"])
        #expect(await driver.clickedPoints == [CGPoint(x: 250, y: 400)])

        backend.emit(.inputTranscript("stop"))
        let stopDeadline = ContinuousClock.now + .seconds(20)
        while !backend.isDisconnected() && ContinuousClock.now < stopDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }

        #expect(backend.isDisconnected())
        #expect(await driver.releaseAllHeldCalled)
    }

    @Test("DexterMotorClient validates URLs strictly and decodes v106 handshake")
    func dexterValidationAndProtocol() throws {
        let normalized = try DexterMotorClient.validateURL("ws://127.0.0.1:8765")
        #expect(normalized.absoluteString == "ws://127.0.0.1:8765/ws")

        let wss = try DexterMotorClient.validateURL("wss://dexter.danslab.local/ws")
        #expect(wss.absoluteString == "wss://dexter.danslab.local/ws")

        #expect(throws: DexterClientError.self) {
            _ = try DexterMotorClient.validateURL("ws://user:secret@127.0.0.1:8765/ws")
        }
        #expect(throws: DexterClientError.self) {
            _ = try DexterMotorClient.validateURL("http://127.0.0.1:8765/ws")
        }
        #expect(throws: DexterClientError.self) {
            _ = try DexterMotorClient.validateURL("ws://127.0.0.1:8765/ws?token=leak")
        }

        let frame = try DexterMotorClient.encodeConfigFrame()
        #expect(frame.contains("106"))

        let okJSON = #"{"protocol_version":106,"control_hz":30,"combine":{"name":"play_steps"}}"#
        let parsed = try DexterMotorClient.parseServerConfig(from: Data(okJSON.utf8))
        #expect(parsed == DexterServerConfig(protocolVersion: 106, controlHz: 30, combineName: "play_steps"))

        #expect(throws: DexterClientError.self) {
            _ = try DexterMotorClient.parseServerConfig(from: Data(#"{"protocol_version":99,"control_hz":30,"combine":{"name":"play_steps"}}"#.utf8))
        }
    }

    @Test("StreamCommandParser parses semantic targets, relative ink, and trailing metadata")
    func streamCommandParserPhase6() {
        #expect(StreamCommandParser.parse(line: #"click @"Save Draft""#) == .click(target: .query("Save Draft"), button: .left, clicks: 1))
        #expect(StreamCommandParser.parse(line: #"double @"Report.pdf""#) == .doubleClick(target: .query("Report.pdf")))
        #expect(StreamCommandParser.parse(line: #"right @"Trash""#) == .rightClick(target: .query("Trash")))
        #expect(StreamCommandParser.parse(line: #"move @"Help""#) == .move(target: .query("Help")))
        #expect(StreamCommandParser.parse(line: #"scroll @"Timeline" 0 -5"#) == .scroll(target: .query("Timeline"), deltaX: 0, deltaY: -5))

        let ellipse = StreamCommandParser.parse(line: #"ellipse 500 500 120 80 "Zone" color=cyan @e1 keep icon=sparkles width=4"#)
        if case let .annotate(_, style, label, _, _, colorHex, _, _, options) = ellipse {
            #expect(style == .ellipse)
            #expect(label == "Zone")
            #expect(colorHex == "#3CE5FF")
            #expect(options?.annotationID == "e1")
            #expect(options?.keep == true)
            #expect(options?.iconName == "sparkles")
            #expect(options?.lineWidth == 4)
        } else {
            Issue.record("Failed to parse ellipse")
        }

        let pen = StreamCommandParser.parse(line: "pen 100 200 10 -5 15 10 color=red width=6 straight @p1")
        if case let .annotate(_, style, _, _, _, colorHex, _, points, options) = pen {
            #expect(style == .pen)
            #expect(colorHex == "#FF4D5A")
            #expect(points == [
                PointSpec(x: 100, y: 200, unit: .grid1000),
                PointSpec(x: 110, y: 195, unit: .grid1000),
                PointSpec(x: 125, y: 205, unit: .grid1000),
            ])
            #expect(options?.lineWidth == 6)
            #expect(options?.straight == true)
            #expect(options?.annotationID == "p1")
        } else {
            Issue.record("Failed to parse pen")
        }

        let marker = StreamCommandParser.parse(line: "marker 50 50 20 0 0 20")
        if case let .annotate(_, style, _, _, _, _, _, points, _) = marker {
            #expect(style == .marker)
            #expect(points?.count == 3)
        } else {
            Issue.record("Failed to parse marker")
        }

        let lbl = StreamCommandParser.parse(line: #"label @"Cancel" "Skip step" color=green"#)
        if case let .annotate(target, style, label, _, _, colorHex, _, _, _) = lbl {
            #expect(target == .query("Cancel"))
            #expect(style == .label)
            #expect(label == "Skip step")
            #expect(colorHex == "#10D97B")
        } else {
            Issue.record("Failed to parse semantic label")
        }

        let elemCircle = StreamCommandParser.parse(line: #"circle #3 "Look here" gold"#)
        if case let .annotate(target, style, label, _, _, colorHex, _, _, _) = elemCircle {
            #expect(target == .elementID(3))
            #expect(style == .circle)
            #expect(label == "Look here")
            #expect(colorHex == "#F5B82E")
        } else {
            Issue.record("Failed to parse #element circle")
        }

        #expect(StreamCommandParser.parse(line: "erase @p1") == .eraseAnnotation(id: "p1"))
        #expect(StreamCommandParser.parse(line: "erase all") == .clearAnnotations)
    }

    @Test("Backward-compatible Codable decoding and streaming prompt budget")
    func backwardCompatibilityAndPromptBudget() throws {
        let legacyAnnJSON = #"{"style":"circle","logicalX":100,"logicalY":200,"label":"Legacy"}"#
        let decodedAnn = try JSONDecoder().decode(ScreenAnnotation.self, from: Data(legacyAnnJSON.utf8))
        #expect(decodedAnn.annotationID == nil)
        #expect(decodedAnn.keep == false)
        #expect(decodedAnn.iconName == nil)
        #expect(decodedAnn.lineWidth == nil)
        #expect(decodedAnn.straight == false)

        let decodedConfig = try JSONDecoder().decode(ZeusConfig.self, from: Data("{}".utf8))
        #expect(decodedConfig.dexterServerURL == "")
        #expect(decodedConfig.voiceInputDeviceUID == "")
        #expect(decodedConfig.useLiveMultimodalSocket == true)

        #expect(PlannerPrompt.streamingSystemPrompt(interactionMode: .act).count < 1500)
        #expect(PlannerPrompt.streamingSystemPrompt(interactionMode: .guide).count < 1500)
    }
}
