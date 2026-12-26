import CoreGraphics
import Foundation
import Testing
import ZeusBrain
import ZeusCore
import ZeusDesktop

private func makeSolidCGImage(width: Int, height: Int) -> CGImage {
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
    ctx.setFillColor(CGColor(red: 0.1, green: 0.15, blue: 0.2, alpha: 1.0))
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return ctx.makeImage()!
}

private struct StaticFrameCapturer: ScreenCapturing {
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

private actor CountingMockPlanner: VisionPlannerClient {
    private(set) var callCount = 0
    private let streamActions: [DesktopAction]

    init(streamActions: [DesktopAction] = [.done(summary: "Done")]) {
        self.streamActions = streamActions
    }

    func planNextStep(request: PlannerRequest) async throws -> PlannerResponse {
        callCount += 1
        return PlannerResponse(
            toolCalls: [],
            assistantText: #"done "Done""#,
            modelUsed: "mock-vlm",
            latencyMs: 1
        )
    }

    nonisolated func streamNextStep(request: PlannerRequest) -> AsyncThrowingStream<PlannerStreamEvent, Error> {
        let actions = streamActions
        return AsyncThrowingStream { cont in
            Task {
                await self.increment()
                for act in actions {
                    cont.yield(.action(act))
                }
                cont.yield(.completed(modelUsed: "mock-vlm", latencyMs: 1, ttftMs: 1, usage: nil, rawAssistantText: nil))
                cont.finish()
            }
        }
    }

    private func increment() { callCount += 1 }
    func ping() async throws -> PingResult {
        PingResult(ok: true, provider: .demo, model: "mock-vlm", latencyMs: 1, message: "OK")
    }
}

private actor DrawCaptureDriver: DesktopInputDriver {
    private(set) var drawnPaths: [[CGPoint]] = []
    private(set) var clicks: [CGPoint] = []

    func move(to point: CGPoint) async throws {}
    func click(at point: CGPoint, button: MouseButton, clicks: Int) async throws { self.clicks.append(point) }
    func holdMouse(button: MouseButton) async throws {}
    func releaseMouse(button: MouseButton) async throws {}
    func drag(from start: CGPoint, to end: CGPoint) async throws {}
    func drawPath(_ points: [CGPoint]) async throws { drawnPaths.append(points) }
    func scroll(at point: CGPoint?, deltaX: Double, deltaY: Double) async throws {}
    func typeText(_ text: String, submit: Bool) async throws {}
    func hotkey(_ keys: [String]) async throws {}
    func openApp(_ name: String) async throws {}
    func openURL(_ urlString: String) async throws {}
}

@Suite("SkydiveSpeedP5")
struct SkydiveSpeedP5Tests {
    @Test("FastCommandRouter OCR fast-path matches single exact hit and rejects ambiguous or disallowed goals")
    func contextualOCRMatcherRules() {
        let exportHit = OCRTextItem(
            text: "Export",
            confidence: 0.98,
            logicalX: 100,
            logicalY: 200,
            logicalWidth: 60,
            logicalHeight: 24,
            normalizedCenterX: 0.25,
            normalizedCenterY: 0.40
        )
        let dupA = OCRTextItem(
            text: "Save",
            confidence: 0.99,
            logicalX: 100,
            logicalY: 100,
            logicalWidth: 40,
            logicalHeight: 20,
            normalizedCenterX: 0.1,
            normalizedCenterY: 0.1
        )
        let dupB = OCRTextItem(
            text: "Save",
            confidence: 0.97,
            logicalX: 500,
            logicalY: 100,
            logicalWidth: 40,
            logicalHeight: 20,
            normalizedCenterX: 0.5,
            normalizedCenterY: 0.1
        )

        #expect(FastCommandRouter.looksLikeSingleTargetClickOrPoint("click Export", interactionMode: .act))
        #expect(FastCommandRouter.looksLikeSingleTargetClickOrPoint("point to Export", interactionMode: .guide))
        #expect(!FastCommandRouter.looksLikeSingleTargetClickOrPoint("press tab", interactionMode: .act))
        #expect(!FastCommandRouter.looksLikeSingleTargetClickOrPoint("click Save", interactionMode: .guide))

        let actClick = FastCommandRouter.matchContextualOCR(
            goal: "click Export",
            interactionMode: .act,
            ocrItems: [exportHit]
        )
        #expect(actClick == .click(target: .point(PointSpec(x: 0.25, y: 0.40, unit: .unit01)), button: .left, clicks: 1))

        let guideAnnotate = FastCommandRouter.matchContextualOCR(
            goal: "point to Export",
            interactionMode: .guide,
            ocrItems: [exportHit]
        )
        #expect(guideAnnotate == .annotate(
            target: .point(PointSpec(x: 0.25, y: 0.40, unit: .unit01)),
            style: .circle,
            label: "Export",
            durationSeconds: nil
        ))

        #expect(FastCommandRouter.matchContextualOCR(
            goal: "click Save",
            interactionMode: .act,
            ocrItems: [dupA, dupB]
        ) == nil)
        #expect(FastCommandRouter.matchContextualOCR(
            goal: "press tab",
            interactionMode: .act,
            ocrItems: [exportHit]
        ) == nil)
        #expect(FastCommandRouter.matchContextualOCR(
            goal: "click Export",
            interactionMode: .guide,
            ocrItems: [exportHit]
        ) == nil)
    }

    @Test("AgentSession executes exact single-hit OCR click with 0 VLM calls")
    func agentSessionOCRFastPathZeroVLM() async {
        let geom = DisplayGeometry(
            logicalWidth: 1440,
            logicalHeight: 900,
            pixelWidth: 2880,
            pixelHeight: 1800,
            backingScaleFactor: 2.0,
            imageWidth: 960,
            imageHeight: 600
        )
        let cgImg = makeSolidCGImage(width: 960, height: 600)
        let frame = CapturedFrame(
            geometry: geom,
            imageData: Data("FRAME".utf8),
            mimeType: "image/jpeg",
            cgImage: cgImg,
            thumbnail16x16: []
        )
        let hit = OCRTextItem(
            text: "Export",
            confidence: 0.99,
            logicalX: 700,
            logicalY: 200,
            logicalWidth: 80,
            logicalHeight: 30,
            normalizedCenterX: 0.50,
            normalizedCenterY: 0.25
        )
        let planner = CountingMockPlanner()
        let driver = DryRunInputDriver()
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("zeus-p5-ocr-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        var config = ZeusConfig()
        config.interactionMode = .act
        config.reviewMode = .safe
        config.fastCommandRoutingEnabled = true
        config.selfLearningEnabled = false
        config.maxSteps = 1

        let session = AgentSession(
            goal: "click Export",
            config: config,
            planner: planner,
            capturer: StaticFrameCapturer(frame: frame),
            inputDriver: driver,
            auditLogger: AuditLogger(logURL: tempDir.appendingPathComponent("audit.jsonl")),
            contextProvider: { DisplayGeometry.emptySnapshot(geometry: $0) },
            ocrProvider: { _, _ in [hit] },
            sessionsDirectory: tempDir,
            learningStore: nil,
            backgroundPressProvider: { _, _ in false }
        )

        let result = await session.run()
        if case let .failure(err) = result {
            Issue.record("Unexpected OCR fast-path failure: \(String(describing: err))")
        }
        let vlmCalls = await planner.callCount
        let ops = await driver.recordedOperations
        let trace = await session.lastTranscript?.latencyTraces.first

        #expect(vlmCalls == 0)
        #expect(trace?.usedFastPath == true)
        #expect(trace?.modelUsed == "fast-path-ocr")
        #expect(ops.count == 1)
    }

    @Test("OpenAI unchanged-screen delta turns omit current image only when a prior turn holds an image")
    func unchangedScreenDeltaTurnsAndSlidingWindowGuard() throws {
        let geom = DisplayGeometry(
            logicalWidth: 1440,
            logicalHeight: 900,
            pixelWidth: 2880,
            pixelHeight: 1800,
            backingScaleFactor: 2.0,
            imageWidth: 960,
            imageHeight: 600
        )
        let frame = CapturedFrame(
            geometry: geom,
            imageData: Data("CURRENT-FRAME".utf8),
            mimeType: "image/jpeg",
            cgImage: nil,
            thumbnail16x16: []
        )
        let sys = PlannerPrompt.streamingSystemPrompt(interactionMode: .act)
        let priorWithImage = AppendOnlyTurn(
            userText: "TURN 1 TEXT",
            frameJPEGData: Data("TURN1-JPEG".utf8),
            assistantText: "move 100 100\n"
        )
        let reqDelta = PlannerRequest(
            goal: "Test delta",
            step: 2,
            maxSteps: 4,
            interactionMode: .act,
            frame: frame,
            windowContext: WindowContextSnapshot(frontmostAppName: "Finder", frontmostBundleID: "com.apple.finder"),
            elements: [],
            history: [],
            steeringDirectives: [],
            correctionFeedback: nil,
            useCoordinateGrid: false,
            deepSeekFastMode: true,
            useStreamingCommands: true,
            priorTurns: [priorWithImage],
            omitImageBecauseUnchanged: true
        )

        let msgs = OpenAICompatibleClient.buildOpenAIMessages(request: reqDelta, systemPrompt: sys)
        let currentUserContent = try #require(msgs.last?["content"] as? [[String: Any]])
        #expect(currentUserContent.count == 1)
        let currentText = try #require(currentUserContent.first?["text"] as? String)
        #expect(currentText.contains("[SCREEN UNCHANGED — same frame as previous turn]"))
        let priorUserContent = try #require(msgs[1]["content"] as? [[String: Any]])
        #expect(priorUserContent.contains { ($0["type"] as? String) == "image_url" })

        let priorAllNil = [
            AppendOnlyTurn(userText: "T1", frameJPEGData: nil, assistantText: "a1"),
            AppendOnlyTurn(userText: "T2", frameJPEGData: nil, assistantText: "a2"),
            AppendOnlyTurn(userText: "T3", frameJPEGData: nil, assistantText: "a3"),
        ]
        let reqFallback = PlannerRequest(
            goal: "Test nil window",
            step: 4,
            maxSteps: 5,
            interactionMode: .act,
            frame: frame,
            windowContext: WindowContextSnapshot(frontmostAppName: "Finder", frontmostBundleID: "com.apple.finder"),
            elements: [],
            history: [],
            steeringDirectives: [],
            correctionFeedback: nil,
            useCoordinateGrid: false,
            deepSeekFastMode: true,
            useStreamingCommands: true,
            priorTurns: priorAllNil,
            omitImageBecauseUnchanged: true
        )
        let fallbackMsgs = OpenAICompatibleClient.buildOpenAIMessages(request: reqFallback, systemPrompt: sys)
        let fallbackContent = try #require(fallbackMsgs.last?["content"] as? [[String: Any]])
        #expect(fallbackContent.contains { ($0["type"] as? String) == "image_url" })
    }

    @Test("Smooth Skydive drawing verbs parse cleanly, rate elevated risk, and preserve circularity on ultrawide")
    func smoothDrawingParsingRiskAndUltrawideCircularity() async throws {
        let p1 = StreamCommandParser.parse(line: "draw_path 100 100 200 200 300 150")
        let p2 = StreamCommandParser.parse(line: "draw_circle 500 500 80")
        let p3 = StreamCommandParser.parse(line: "draw_arc 500 520 60 20 160")
        let p4 = StreamCommandParser.parse(line: #"stroke 100 100 200 200 "Curve""#)
        let p5 = StreamCommandParser.parse(line: #"circle 400 300 50 "Peak""#)

        #expect(p1 == .drawPath(points: [
            PointSpec(x: 100, y: 100, unit: .grid1000),
            PointSpec(x: 200, y: 200, unit: .grid1000),
            PointSpec(x: 300, y: 150, unit: .grid1000),
        ]))
        #expect(p2 == .drawArc(center: PointSpec(x: 500, y: 500, unit: .grid1000), radius: 80, startDeg: 0, endDeg: 360))
        #expect(p3 == .drawArc(center: PointSpec(x: 500, y: 520, unit: .grid1000), radius: 60, startDeg: 20, endDeg: 160))
        if case let .annotate(_, style, _, _, _, _, _, pts, _) = p4 {
            #expect(style == .stroke)
            #expect(pts?.count == 2)
        } else {
            Issue.record("Expected .annotate(.stroke)")
        }
        if case let .annotate(target, style, label, _, _, _, _, _, _) = p5, case let .box(box) = target {
            #expect(style == .circle)
            #expect(label == "Peak")
            #expect(box.xmin == 350 && box.xmax == 450)
        } else {
            Issue.record("Expected .annotate(.box) for circle with radius")
        }

        let jsonParsed = try ActionParser.parse(toolCalls: [
            ToolCallPayload(name: "draw_circle", argumentsJSON: #"{"x":500,"y":500,"radius":100}"#),
            ToolCallPayload(name: "draw_arc", argumentsJSON: #"{"x":500,"y":520,"radius":60,"start_deg":20,"end_deg":160}"#),
            ToolCallPayload(name: "draw_path", argumentsJSON: #"{"points":[[100,100],[200,200]]}"#),
        ], assistantText: nil)
        #expect(jsonParsed.actions.count == 3)

        let ctx = WindowContextSnapshot(frontmostAppName: "Freeform", frontmostBundleID: "com.apple.freeform")
        #expect(SafetyGate.classifyRisk(action: p1!, context: ctx) == .elevated)
        #expect(SafetyGate.classifyRisk(action: p2!, context: ctx) == .elevated)

        let geom = DisplayGeometry(
            logicalWidth: 2560,
            logicalHeight: 1440,
            pixelWidth: 5120,
            pixelHeight: 2880,
            backingScaleFactor: 2.0,
            imageWidth: 1280,
            imageHeight: 720
        )
        let frame = CapturedFrame(
            geometry: geom,
            imageData: Data("CANVAS".utf8),
            mimeType: "image/jpeg",
            cgImage: nil,
            thumbnail16x16: []
        )
        let planner = CountingMockPlanner(streamActions: [
            .drawArc(center: PointSpec(x: 500, y: 500, unit: .grid1000), radius: 100, startDeg: 0, endDeg: 360),
            .done(summary: "Drew circle"),
        ])
        let drawDriver = DrawCaptureDriver()
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("zeus-p5-draw-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        var config = ZeusConfig()
        config.interactionMode = .act
        config.reviewMode = .safe
        config.selfLearningEnabled = false
        config.maxSteps = 1

        let session = AgentSession(
            goal: "draw a circle in the center",
            config: config,
            planner: planner,
            capturer: StaticFrameCapturer(frame: frame),
            inputDriver: drawDriver,
            auditLogger: AuditLogger(logURL: tempDir.appendingPathComponent("audit.jsonl")),
            contextProvider: { _ in AccessibilitySnapshot(windowContext: ctx, elements: []) },
            sessionsDirectory: tempDir,
            learningStore: nil
        )
        _ = await session.run()
        let paths = await drawDriver.drawnPaths
        let path = try #require(paths.first)
        #expect(path.count >= 21)

        let xs = path.map(\.x)
        let ys = path.map(\.y)
        let widthPt = (xs.max() ?? 0) - (xs.min() ?? 0)
        let heightPt = (ys.max() ?? 0) - (ys.min() ?? 0)
        #expect(abs(widthPt - heightPt) <= 3.0)
        #expect(abs(widthPt - 288.0) <= 6.0)
    }

    @Test("ScreenCaptureUtilities downscales 1280x720 to 960x540 cleanly and keeps <=960 unchanged")
    func downscale960Behavior() {
        let img1280 = makeSolidCGImage(width: 1280, height: 720)
        let down = ScreenCaptureUtilities.downscale(img1280, maxDimension: 960)
        #expect(down.width == 960)
        #expect(down.height == 540)

        let unchanged = ScreenCaptureUtilities.downscale(down, maxDimension: 960)
        #expect(unchanged.width == 960)
        #expect(unchanged.height == 540)
    }

    @Test("AccessibilityInspector enforces 25-element ceiling")
    func accessibilityInspectorBoundedCeiling() {
        let geom = DisplayGeometry(
            logicalWidth: 1440,
            logicalHeight: 900,
            pixelWidth: 2880,
            pixelHeight: 1800,
            backingScaleFactor: 2.0,
            imageWidth: 960,
            imageHeight: 600
        )
        let snap = AccessibilityInspector.captureSnapshot(geometry: geom)
        #expect(snap.elements.count <= AccessibilityInspector.defaultMaxElements)
    }
}

private extension DisplayGeometry {
    static func emptySnapshot(geometry: DisplayGeometry) -> AccessibilitySnapshot {
        AccessibilitySnapshot(
            windowContext: WindowContextSnapshot(frontmostAppName: "TestApp", frontmostBundleID: "com.test.app"),
            elements: []
        )
    }
}
