import CoreGraphics
import Foundation
import Testing
import ZeusBrain
import ZeusCore
import ZeusDesktop
import ZeusMCP
@testable import ZeusUI

private func inkTempDirectory(_ label: String) throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("zeus-\(label)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func inkDecodeJSON(_ text: String?) -> [String: Any]? {
    guard let text, let data = text.data(using: .utf8) else { return nil }
    return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
}

private func inkDecodeToolPayload(_ rpcText: String?) -> [String: Any]? {
    guard let rpc = inkDecodeJSON(rpcText),
          let result = rpc["result"] as? [String: Any],
          let content = result["content"] as? [[String: Any]],
          let firstText = content.first?["text"] as? String else {
        return nil
    }
    return inkDecodeJSON(firstText)
}

private func inkCall(
    _ server: MCPServer,
    id: Int,
    tool: String,
    arguments: [String: Any]
) async -> String? {
    let request: [String: Any] = [
        "jsonrpc": "2.0",
        "id": id,
        "method": "tools/call",
        "params": ["name": tool, "arguments": arguments],
    ]
    guard let data = try? JSONSerialization.data(withJSONObject: request) else { return nil }
    return await server.handleLine(String(decoding: data, as: UTF8.self))
}

// MARK: - Ink DSL Parser

@Suite("InkDSLParser")
struct InkDSLParserTests {
    @Test func parsesShapesAndColors() {
        #expect(InkDSLParser.parse(line: "circle 500,400,120 red fill gold stroke white width 6 id ring") == .circle(
            cx: 500,
            cy: 400,
            radius: 120,
            options: InkShapeOptions(colorHex: "#FF453A", fillHex: "#F5B82E", strokeHex: "#FFFFFF", width: 6, id: "ring")
        ))
        #expect(InkDSLParser.parse(line: "line 10,20,300,400 #0A84FF stroke red width 3 @ln") == .line(
            x1: 10,
            y1: 20,
            x2: 300,
            y2: 400,
            options: InkShapeOptions(colorHex: "#0A84FF", strokeHex: "#FF453A", width: 3, id: "ln")
        ))
        #expect(InkDSLParser.parse(line: "rect 800,700,200,100 fill #11223380 stroke green width 2 id box1") == .box(
            x1: 800,
            y1: 700,
            x2: 200,
            y2: 100,
            options: InkShapeOptions(fillHex: "#11223380", strokeHex: "#30D158", width: 2, id: "box1")
        ))
        #expect(InkDSLParser.parse(line: "polyline 10,10 100,100 200,50 blue width 5 id zig") == .polyline(
            points: [InkPoint(x: 10, y: 10), InkPoint(x: 100, y: 100), InkPoint(x: 200, y: 50)],
            options: InkShapeOptions(colorHex: "#0A84FF", width: 5, id: "zig")
        ))
        #expect(InkDSLParser.parse(line: "arc 500,500,150,0,180 red stroke white width 4 id half") == .arc(
            cx: 500,
            cy: 500,
            radius: 150,
            startDegrees: 0,
            endDegrees: 180,
            options: InkShapeOptions(colorHex: "#FF453A", strokeHex: "#FFFFFF", width: 4, id: "half")
        ))
        #expect(InkDSLParser.parse(line: "platter 100,200,900,600 tint #0B0F1ACC radius 24 id tray") == .platter(
            x1: 100,
            y1: 200,
            x2: 900,
            y2: 600,
            tintHex: "#0B0F1ACC",
            radius: 24,
            options: InkShapeOptions(id: "tray")
        ))
        #expect(InkDSLParser.parse(line: "platter 100,200,900,600") == .platter(
            x1: 100,
            y1: 200,
            x2: 900,
            y2: 600,
            tintHex: nil,
            radius: nil,
            options: InkShapeOptions(id: nil)
        ))
    }

    @Test func parsesLabelsTextAndStrokeTools() {
        #expect(InkDSLParser.parse(line: "label 300,200 red style headline emphasized font \"Helvetica Neue\" id title : Big Title") == .label(
            x: 300,
            y: 200,
            text: "Big Title",
            options: InkLabelOptions(
                colorHex: "#FF453A",
                style: "headline",
                fontName: "Helvetica Neue",
                emphasized: true,
                id: "title"
            )
        ))
        #expect(InkDSLParser.parse(line: "label 10,20 style caption1 blue : Note: with colon") == .label(
            x: 10,
            y: 20,
            text: "Note: with colon",
            options: InkLabelOptions(colorHex: "#0A84FF", style: "caption1")
        ))
        #expect(InkDSLParser.parse(line: "text1 red 24 100,200:Hello") == .text1(
            x: 100,
            y: 200,
            text: "Hello",
            colorHex: "#FF453A",
            size: 24
        ))
        #expect(InkDSLParser.parse(line: "text1 300,400:Hi") == .text1(
            x: 300,
            y: 400,
            text: "Hi",
            colorHex: nil,
            size: nil
        ))
        #expect(InkDSLParser.parse(line: "pen1 100,100 200,200 @p1") == .pen(
            index: 1,
            points: [InkPoint(x: 100, y: 100), InkPoint(x: 200, y: 200)],
            id: "p1"
        ))
        #expect(InkDSLParser.parse(line: "pen4 id p4") == .pen(index: 4, points: nil, id: "p4"))
        #expect(InkDSLParser.parse(line: "pen") == .pen(index: 1, points: nil, id: nil))
        #expect(InkDSLParser.parse(line: "eraser @1") == .eraser(points: nil, id: "1"))
        #expect(InkDSLParser.parse(line: "eraser 10,10 20,20") == .eraser(
            points: [InkPoint(x: 10, y: 10), InkPoint(x: 20, y: 20)],
            id: nil
        ))
    }

    @Test func parsesBackgroundSelectionAndUtilityCommands() {
        #expect(InkDSLParser.parse(line: "bg on blue id shade") == .background(.on(colorHex: "#0A84FF", id: "shade")))
        #expect(InkDSLParser.parse(line: "bg on") == .background(.on(colorHex: nil, id: nil)))
        #expect(InkDSLParser.parse(line: "bg off") == .background(.off))
        #expect(InkDSLParser.parse(line: "bg down") == .background(.down))
        #expect(InkDSLParser.parse(line: "bg up") == .background(.up))
        #expect(InkDSLParser.parse(line: "bg move @fast 100,200") == .background(.move(x: 100, y: 200, speed: "fast", id: nil)))
        #expect(InkDSLParser.parse(line: "bg move 100,200 id b") == .background(.move(x: 100, y: 200, speed: nil, id: "b")))
        #expect(InkDSLParser.parse(line: "selection copy") == .selection(.copy))
        #expect(InkDSLParser.parse(line: "selection cut") == .selection(.cut))
        #expect(InkDSLParser.parse(line: "selection paste") == .selection(.paste(x: nil, y: nil)))
        #expect(InkDSLParser.parse(line: "selection paste 100,200") == .selection(.paste(x: 100, y: 200)))
        #expect(InkDSLParser.parse(line: "up") == .up(x: nil, y: nil))
        #expect(InkDSLParser.parse(line: "up 100,200") == .up(x: 100, y: 200))
        #expect(InkDSLParser.parse(line: "clear") == .clear)
        #expect(InkDSLParser.parse(line: "sleep 0") == .sleep(milliseconds: 0))
        #expect(InkDSLParser.parse(line: "sleep 250") == .sleep(milliseconds: 250))
    }

    @Test func inkPrefixBatchAndIDNormalization() {
        #expect(InkDSLParser.parse(line: "ink circle 500,500,100") == .circle(
            cx: 500,
            cy: 500,
            radius: 100,
            options: InkShapeOptions()
        ))
        let batch = InkDSLParser.parseBatch("// comment\ncircle 1,2,10\nbad command\nsleep 50\n\npen2 1,1 2,2")
        #expect(batch.map(\.lineNumber) == [2, 4, 6])
        #expect(batch.count == 3)

        #expect(InkDSLParser.normalizeID("@1") == "1")
        #expect(InkDSLParser.normalizeID("@10000") == "10000")
        #expect(InkDSLParser.normalizeID("ring_1") == "ring_1")
        for invalid in ["", "   ", "@", "@0", "@10001", "has space", "bad/id"] {
            #expect(InkDSLParser.normalizeID(invalid) == nil, "Expected \(invalid) to be rejected")
        }
    }

    @Test func rejectsInvalidGrammar() {
        let invalidLines = [
            "", "unknown 1,2", "circle 500,500", "circle 1001,500,10", "circle 500,500,0",
            "circle 500,500,100 notacolor", "line 100,100,100,100", "box 10,10,10,50",
            "polyline 10,10", "polyline 10,10 10,10", "arc 500,500,0,0,90", "arc 500,500,100,0,400",
            "platter 10,10,10,50", "platter 10,10,200,200 radius -1", "platter 10,10,200,200 tint bogus",
            "label 10,20 red : ", "label 10,20 style huge : hi", "label 10,20 style body size 20 : hi",
            "label 10,20 font \"bad:font\" : hi", "text1 red large 100,200:hi",
            "pen8", "pen1 100,100,not", "bg off extra", "bg move @warp 100,200", "bg move 100",
            "selection paste 100", "up 100", "clear now", "sleep", "sleep -5", "sleep 60001", "sleep 10 extra",
        ]
        for line in invalidLines {
            #expect(InkDSLParser.parse(line: line) == nil, "Expected \(line) to be rejected")
        }
    }

    @Test func streamingPromptIncludesInkWithinBudget() {
        for mode in [InteractionMode.act, InteractionMode.guide] {
            let prompt = PlannerPrompt.streamingSystemPrompt(interactionMode: mode)
            #expect(prompt.count < 1500)
            #expect(prompt.contains("ink circle/line/box"))
        }
        #expect(PlannerPrompt.systemPrompt(interactionMode: .act).contains("Skydive Ink DSL"))
        #expect(PlannerPrompt.toolSpecs.contains { $0.name == "ink" })
    }
}

// MARK: - Ink Canvas State

@Suite("InkCanvasState")
struct InkCanvasStateTests {
    @Test func assignsAndReplacesAnnotationIDs() {
        var canvas = InkCanvasState()
        let first = canvas.apply(.circle(cx: 500, cy: 500, radius: 100, options: InkShapeOptions()))
        #expect(first.createdAnnotationIDs == ["1"])
        #expect(canvas.items.count == 1)
        #expect(canvas.item(annotationID: "@1") != nil)

        let second = canvas.apply(.line(x1: 0, y1: 0, x2: 100, y2: 100, options: InkShapeOptions(id: "1")))
        #expect(second.removedAnnotationIDs == ["1"])
        #expect(canvas.items.count == 1)
        #expect(canvas.items.first?.content == .line(x1: 0, y1: 0, x2: 100, y2: 100, strokeHex: "#F5B82E", width: 4))

        let third = canvas.apply(.circle(cx: 100, cy: 100, radius: 20, options: InkShapeOptions(id: "@ring")))
        #expect(third.createdAnnotationIDs == ["ring"])
        let fourth = canvas.apply(.circle(cx: 200, cy: 200, radius: 20, options: InkShapeOptions()))
        #expect(fourth.createdAnnotationIDs == ["2"])
    }

    @Test func appliesShapesStylesClampingAndDefaults() {
        var canvas = InkCanvasState()
        let clamped = canvas.apply(.circle(cx: 1_500, cy: -50, radius: 100, options: InkShapeOptions(colorHex: "#112233")))
        #expect(clamped.changed)
        #expect(canvas.items.first?.content == .circle(cx: 1_000, cy: 0, radius: 100, strokeHex: "#112233", fillHex: nil, width: 4))

        _ = canvas.apply(.box(x1: 800, y1: 700, x2: 200, y2: 100, options: InkShapeOptions(colorHex: "#FF453A", width: 2)))
        #expect(canvas.items.last?.content == .box(minX: 200, minY: 100, maxX: 800, maxY: 700, strokeHex: "#FF453A", fillHex: nil, width: 2))

        _ = canvas.apply(.polyline(
            points: [InkPoint(x: 10, y: 10), InkPoint(x: 1_200, y: 100), InkPoint(x: 50, y: 200)],
            options: InkShapeOptions(colorHex: "#30D158", width: 3, id: "zig")
        ))
        #expect(canvas.items.last?.content == .polyline(
            points: [InkPoint(x: 10, y: 10), InkPoint(x: 1_000, y: 100), InkPoint(x: 50, y: 200)],
            strokeHex: "#30D158",
            width: 3
        ))

        _ = canvas.apply(.arc(cx: 500, cy: 500, radius: 100, startDegrees: 0, endDegrees: 180, options: InkShapeOptions(colorHex: "#0A84FF")))
        #expect(canvas.items.last?.content == .arc(cx: 500, cy: 500, radius: 100, startDegrees: 0, endDegrees: 180, strokeHex: "#0A84FF", width: 4))

        _ = canvas.apply(.platter(x1: 900, y1: 600, x2: 100, y2: 200, tintHex: nil, radius: nil, options: InkShapeOptions(id: "tray")))
        #expect(canvas.items.last?.annotationID == "tray")
        #expect(canvas.items.last?.content == .platter(
            minX: 100,
            minY: 200,
            maxX: 900,
            maxY: 600,
            tintHex: InkPalette.defaultPlatterTintHex,
            cornerRadius: InkPalette.defaultPlatterRadius
        ))

        _ = canvas.apply(.label(x: 100, y: 200, text: "Headline", options: InkLabelOptions(style: "largetitle", emphasized: false)))
        guard case let .label(_, _, text, _, fontSize, style, _, _) = canvas.items.last?.content else {
            Issue.record("Expected label content")
            return
        }
        #expect(text == "Headline")
        #expect(style == "largetitle")
        #expect(fontSize == 32)

        _ = canvas.apply(.label(x: 100, y: 200, text: "Sized", options: InkLabelOptions(fontSize: 44)))
        guard case let .label(_, _, _, _, explicitSize, _, _, _) = canvas.items.last?.content else {
            Issue.record("Expected sized label content")
            return
        }
        #expect(explicitSize == 44)
    }

    @Test func penEraserAndLiftBehaviour() {
        var canvas = InkCanvasState()
        let stroke = canvas.apply(.pen(
            index: 2,
            points: [InkPoint(x: 100, y: 100), InkPoint(x: 200, y: 200)],
            id: "p2"
        ))
        #expect(stroke.createdAnnotationIDs == ["p2"])
        #expect(canvas.tool == .pen(index: 2))
        #expect(canvas.penColorHex == InkPalette.penColor(index: 2))
        #expect(canvas.toolPosition == InkPoint(x: 200, y: 200))
        guard case let .stroke(points, colorHex, _, isEraser, penIndex) = canvas.items.first?.content else {
            Issue.record("Expected stroke content")
            return
        }
        #expect(points.count == 2)
        #expect(colorHex == InkPalette.penColor(index: 2))
        #expect(isEraser == false)
        #expect(penIndex == 2)

        let removed = canvas.apply(.eraser(points: nil, id: "@p2"))
        #expect(removed.changed)
        #expect(removed.removedAnnotationIDs == ["p2"])
        #expect(canvas.items.isEmpty)

        let missing = canvas.apply(.eraser(points: nil, id: "404"))
        #expect(missing.changed == false)
        #expect(missing.message?.contains("404") == true)

        let erased = canvas.apply(.eraser(points: [InkPoint(x: 50, y: 50), InkPoint(x: 75, y: 75)], id: nil))
        #expect(erased.changed)
        #expect(canvas.tool == .eraser)
        guard case let .stroke(_, _, _, isEraserStroke, _) = canvas.items.last?.content else {
            Issue.record("Expected eraser stroke")
            return
        }
        #expect(isEraserStroke)

        let lifted = canvas.apply(.up(x: 300, y: 400))
        #expect(lifted.changed)
        #expect(canvas.tool == .none)
        #expect(canvas.toolPosition == InkPoint(x: 300, y: 400))

        let invalidPen = canvas.apply(.pen(index: 9, points: [InkPoint(x: 0, y: 0), InkPoint(x: 10, y: 10)], id: nil))
        #expect(invalidPen.changed == false)
        #expect(invalidPen.message?.contains("Invalid pen index") == true)
    }

    @Test func backgroundLayerOrderAndMovement() {
        var canvas = InkCanvasState()
        let on = canvas.apply(.background(.on(colorHex: "#FF453A", id: "bg1")))
        #expect(on.createdAnnotationIDs == ["bg1"])
        #expect(canvas.backgroundVisible)
        #expect(canvas.backgroundPosition == InkPoint(x: 500, y: 500))
        #expect(canvas.items.first?.annotationID == "bg1")

        _ = canvas.apply(.circle(cx: 300, cy: 300, radius: 50, options: InkShapeOptions(id: "dot")))
        #expect(canvas.items.map(\.annotationID) == ["bg1", "dot"])

        #expect(canvas.apply(.background(.up)).changed)
        #expect(canvas.items.map(\.annotationID) == ["dot", "bg1"])
        #expect(canvas.apply(.background(.down)).changed)
        #expect(canvas.items.map(\.annotationID) == ["bg1", "dot"])
        #expect(canvas.apply(.background(.down)).changed == false)

        #expect(canvas.apply(.background(.move(x: 300, y: 400, speed: "fast", id: nil))).changed)
        #expect(canvas.backgroundPosition == InkPoint(x: 300, y: 400))
        #expect(canvas.backgroundSpeed == "fast")

        let off = canvas.apply(.background(.off))
        #expect(off.changed)
        #expect(off.removedAnnotationIDs == ["bg1"])
        #expect(canvas.backgroundVisible == false)
        #expect(canvas.items.map(\.annotationID) == ["dot"])
    }

    @Test func selectionCopyCutPasteAndClamping() {
        var canvas = InkCanvasState()
        #expect(canvas.apply(.selection(.copy)).changed == false)
        #expect(canvas.apply(.selection(.paste(x: nil, y: nil))).changed == false)

        _ = canvas.apply(.circle(cx: 500, cy: 500, radius: 100, options: InkShapeOptions(id: "a")))
        _ = canvas.apply(.line(x1: 10, y1: 10, x2: 60, y2: 60, options: InkShapeOptions(id: "b")))

        #expect(canvas.apply(.selection(.copy)).changed)
        #expect(canvas.clipboard.map(\.annotationID) == ["b"])
        let cut = canvas.apply(.selection(.cut))
        #expect(cut.changed)
        #expect(cut.removedAnnotationIDs == ["b"])
        #expect(canvas.items.map(\.annotationID) == ["a"])

        let pasted = canvas.apply(.selection(.paste(x: 500, y: 500)))
        #expect(pasted.changed)
        #expect(pasted.createdAnnotationIDs.count == 1)
        guard case let .line(x1, y1, x2, y2, _, _) = canvas.items.last?.content else {
            Issue.record("Expected pasted line")
            return
        }
        #expect(x1 == 500 && y1 == 500)
        #expect(x2 == 550 && y2 == 550)

        _ = canvas.apply(.selection(.copy))
        let clamped = canvas.apply(.selection(.paste(x: 1_000, y: 500)))
        #expect(clamped.changed)
        guard case let .line(cx1, _, cx2, _, _, _) = canvas.items.last?.content else {
            Issue.record("Expected clamped pasted line")
            return
        }
        #expect(cx2 <= 1_000)
        #expect(cx1 == 950)
    }

    @Test func clearAndSleep() {
        var canvas = InkCanvasState()
        _ = canvas.apply(.pen(index: 1, points: [InkPoint(x: 1, y: 1), InkPoint(x: 2, y: 2)], id: nil))
        #expect(canvas.apply(.clear).changed)
        #expect(canvas.items.isEmpty)
        #expect(canvas.tool == .none)
        #expect(canvas.selectedAnnotationID == nil)
        #expect(canvas.apply(.clear).changed == false)

        let slept = canvas.apply(.sleep(milliseconds: 250))
        #expect(slept.changed == false)
        #expect(slept.sleepMilliseconds == 250)
        let clampedSleep = canvas.apply(.sleep(milliseconds: 999_999))
        #expect(clampedSleep.sleepMilliseconds == 60_000)
    }
}

// MARK: - Stream Parser Integration

@Suite("StreamCommandParserInk")
struct StreamCommandParserInkTests {
    @Test func routesBareInkVertsToDesktopActionInk() {
        #expect(StreamCommandParser.parse(line: "ink circle 500,400,120 red") == .ink(
            command: .circle(cx: 500, cy: 400, radius: 120, options: InkShapeOptions(colorHex: "#FF453A"))
        ))
        #expect(StreamCommandParser.parse(line: "pen3 100,100 200,200") == .ink(
            command: .pen(index: 3, points: [InkPoint(x: 100, y: 100), InkPoint(x: 200, y: 200)], id: nil)
        ))
        #expect(StreamCommandParser.parse(line: "eraser @1") == .ink(command: .eraser(points: nil, id: "1")))
        #expect(StreamCommandParser.parse(line: "text1 red 20 100,200:Hi") == .ink(
            command: .text1(x: 100, y: 200, text: "Hi", colorHex: "#FF453A", size: 20)
        ))
        #expect(StreamCommandParser.parse(line: "bg on red") == .ink(
            command: .background(.on(colorHex: "#FF453A", id: nil))
        ))
        #expect(StreamCommandParser.parse(line: "selection copy") == .ink(command: .selection(.copy)))
        #expect(StreamCommandParser.parse(line: "up") == .ink(command: .up(x: nil, y: nil)))
        #expect(StreamCommandParser.parse(line: "up 100,200") == .ink(command: .up(x: 100, y: 200)))
        #expect(StreamCommandParser.parse(line: "ink clear") == .ink(command: .clear))
    }

    @Test func keepsAnnotationVerbsAndFlagsMalformedInk() {
        #expect(StreamCommandParser.parse(line: "clear") == .clearAnnotations)
        if case .annotate = StreamCommandParser.parse(line: "circle 500 400 100") {
            // Annotation grammar stays intact for bare circle.
        } else {
            Issue.record("Expected bare circle to remain an annotation")
        }
        #expect(StreamCommandParser.isMalformedCommand(line: "ink bogus"))
        #expect(StreamCommandParser.isMalformedCommand(line: "pen1 100"))
        #expect(StreamCommandParser.isMalformedCommand(line: "bg off extra"))
        #expect(StreamCommandParser.isMalformedCommand(line: "selection paste 100"))
    }
}

// MARK: - History Console & AppController

@Suite("HistoryConsole")
struct HistoryConsoleTests {
    private func makeTranscripts() throws -> URL {
        let dir = try inkTempDirectory("history-console")
        let sessions = dir.appendingPathComponent("sessions", isDirectory: true)
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        let s1 = SessionTranscript(
            sessionID: "s1",
            goal: "Book flight to Paris",
            provider: .deepseek,
            model: "mock",
            interactionMode: .act,
            reviewMode: .safe,
            outcome: "completed",
            finalSummary: "Booked",
            steps: [
                TranscriptStep(step: 1, actionSummary: "click 720 450", risk: "low", verdict: "executed", logicalX: 720, logicalY: 450, latencyMs: 12),
                TranscriptStep(step: 2, actionSummary: "type \"Paris\"", risk: "low", verdict: "confirmed", logicalX: 800, logicalY: 500, latencyMs: 30, steeringDirectives: ["use the cheap one"]),
            ]
        )
        let s2 = SessionTranscript(
            sessionID: "s2",
            goal: "Crop screenshot",
            provider: .openai,
            model: "mock",
            interactionMode: .act,
            reviewMode: .never,
            outcome: "failed",
            steps: [TranscriptStep(step: 1, actionSummary: "drag 100 100 200 200", risk: "medium", verdict: "failed")]
        )
        let s3 = SessionTranscript(
            sessionID: "s3",
            goal: "Find flight receipt",
            provider: .deepseek,
            model: "mock",
            interactionMode: .guide,
            reviewMode: .safe,
            outcome: "completed",
            steps: [
                TranscriptStep(step: 1, actionSummary: "annotate circle", risk: "low", verdict: "executed"),
                TranscriptStep(step: 2, actionSummary: "say done", risk: "low", verdict: "executed"),
                TranscriptStep(step: 3, actionSummary: "done", risk: "low", verdict: "executed"),
            ]
        )
        try s1.save(to: sessions)
        try s2.save(to: sessions)
        try s3.save(to: sessions)
        return sessions
    }

    @Test func modelFiltersLoadsAndReplaysSteps() throws {
        let dir = try makeTranscripts()
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        let model = HistoryConsoleModel(store: HistoryStore(directory: dir))

        #expect(model.sessions(query: "").count == 3)
        #expect(Set(model.sessions(query: "flight").map(\.id)) == Set(["s1", "s3"]))
        #expect(model.sessions(query: "crop").map(\.id) == ["s2"])
        #expect(model.sessions(query: "nothing-matches").isEmpty)

        let transcript = try #require(model.transcript(sessionID: "s1"))
        #expect(transcript.goal == "Book flight to Paris")
        let steps = HistoryConsoleModel.replaySteps(for: transcript)
        #expect(steps.map(\.index) == [0, 1])
        #expect(steps[0].succeeded)
        #expect(steps[0].logicalX == 720 && steps[0].logicalY == 450)
        #expect(steps[1].steeringDirectives == ["use the cheap one"])
        #expect(HistoryConsoleModel.replaySteps(for: SessionTranscript(
            sessionID: "empty",
            goal: "Empty",
            provider: .deepseek,
            model: "mock",
            interactionMode: .act,
            reviewMode: .safe
        )).isEmpty)

        #expect(HistoryConsoleModel.nextReplayIndex(after: nil, stepCount: 3) == 0)
        #expect(HistoryConsoleModel.nextReplayIndex(after: 0, stepCount: 3) == 1)
        #expect(HistoryConsoleModel.nextReplayIndex(after: 2, stepCount: 3) == 2)
        #expect(HistoryConsoleModel.nextReplayIndex(after: nil, stepCount: 0) == nil)
        #expect(HistoryConsoleModel.previousReplayIndex(before: nil, stepCount: 3) == 0)
        #expect(HistoryConsoleModel.previousReplayIndex(before: 0, stepCount: 3) == 0)
        #expect(HistoryConsoleModel.previousReplayIndex(before: 2, stepCount: 3) == 1)
        #expect(HistoryConsoleModel.replayProgress(index: nil, stepCount: 3) == 0)
        #expect(abs(HistoryConsoleModel.replayProgress(index: 0, stepCount: 3) - (1.0 / 3.0)) < 0.0001)
        #expect(HistoryConsoleModel.replayProgress(index: 2, stepCount: 3) == 1)
        #expect(HistoryConsoleModel.replayProgress(index: 1, stepCount: 0) == 0)

        let mapped = HistoryConsoleModel.normalizedReplayPoint(x: 720, y: 450, referenceWidth: 1_440, referenceHeight: 900)
        #expect(mapped?.x == 0.5)
        #expect(mapped?.y == 0.5)
        let clamped = HistoryConsoleModel.normalizedReplayPoint(x: 2_000, y: -10, referenceWidth: 1_440, referenceHeight: 900)
        #expect(clamped?.x == 1)
        #expect(clamped?.y == 0)
        #expect(HistoryConsoleModel.normalizedReplayPoint(x: nil, y: 450) == nil)
        #expect(HistoryConsoleModel.normalizedReplayPoint(x: 100, y: 100, referenceWidth: 0, referenceHeight: 900) == nil)
    }

    @Test @MainActor func controllerOpensSearchesAndReplaysHistory() throws {
        let dir = try makeTranscripts()
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        let controller = AppController(
            configStore: ConfigStore(configURL: dir.deletingLastPathComponent().appendingPathComponent("config.json")),
            learningStore: SelfLearningStore(memoryURL: dir.deletingLastPathComponent().appendingPathComponent("memory.json")),
            historyStore: HistoryStore(directory: dir)
        )

        var requested = false
        controller.onRequestOpenHistoryConsole = { requested = true }
        controller.requestHistoryConsole()
        #expect(requested)
        #expect(controller.isHistoryConsoleOpen)
        #expect(controller.historyConsoleSessions.count == 3)
        #expect(controller.historyConsoleSelectedID != nil)
        #expect(controller.historyConsoleTranscript != nil)

        controller.historyConsoleQuery = "crop"
        #expect(controller.historyConsoleSessions.map(\.id) == ["s2"])
        #expect(controller.historyConsoleSelectedID == "s2")
        #expect(controller.historyConsoleTranscript?.goal == "Crop screenshot")

        controller.historyConsoleQuery = ""
        controller.selectHistorySession("s1")
        #expect(controller.historyConsoleTranscript?.steps.count == 2)
        #expect(controller.historyConsoleReplayIndex == 0)
        controller.setHistoryReplayIndex(99)
        #expect(controller.historyConsoleReplayIndex == 1)
        controller.setHistoryReplayIndex(-4)
        #expect(controller.historyConsoleReplayIndex == 0)
        controller.historyReplayNext()
        #expect(controller.historyConsoleReplayIndex == 1)
        controller.historyReplayNext()
        #expect(controller.historyConsoleReplayIndex == 1)
        controller.historyReplayPrevious()
        #expect(controller.historyConsoleReplayIndex == 0)
        controller.setHistoryReplayIndex(nil)
        #expect(controller.historyConsoleReplayIndex == nil)
        controller.closeHistoryConsole()
        #expect(controller.isHistoryConsoleOpen == false)
    }

    @Test @MainActor func controllerAppliesAndClearsInk() throws {
        let dir = try inkTempDirectory("controller-ink")
        defer { try? FileManager.default.removeItem(at: dir) }
        let controller = AppController(
            configStore: ConfigStore(configURL: dir.appendingPathComponent("config.json")),
            learningStore: SelfLearningStore(memoryURL: dir.appendingPathComponent("memory.json")),
            historyStore: HistoryStore(directory: dir.appendingPathComponent("sessions", isDirectory: true))
        )

        #expect(controller.applyInk(.circle(cx: 500, cy: 500, radius: 100, options: InkShapeOptions())).createdAnnotationIDs == ["1"])
        #expect(controller.applyInk(.label(x: 100, y: 200, text: "Hi", options: InkLabelOptions())).createdAnnotationIDs == ["2"])
        #expect(controller.inkCanvas.items.count == 2)
        let sleepResult = controller.applyInk(.sleep(milliseconds: 40))
        #expect(sleepResult.sleepMilliseconds == 40)
        #expect(controller.inkCanvas.items.count == 2)

        _ = controller.applyInk(.eraser(points: nil, id: "1"))
        #expect(controller.inkCanvas.items.map(\.annotationID) == ["2"])
        controller.clearInkCanvas()
        #expect(controller.inkCanvas.items.isEmpty)

        _ = controller.applyInk(.circle(cx: 200, cy: 200, radius: 40, options: InkShapeOptions()))
        controller.clearAnnotations()
        #expect(controller.inkCanvas.items.isEmpty)
    }
}

// MARK: - Live Overlay IPC + MCP Ink

@Suite("InkOverlayIPCAndMCP")
struct InkOverlayIPCAndMCPTests {
    @Test @MainActor func overlayIPCAppliesInkCommandsLive() async throws {
        let dir = try inkTempDirectory("ipc-ink")
        defer { try? FileManager.default.removeItem(at: dir) }
        let ipcDir = dir.appendingPathComponent("overlay-ipc", isDirectory: true)
        let notif = Notification.Name("dev.danslab.zeus.test.ink.\(UUID().uuidString)")
        let controller = AppController(
            configStore: ConfigStore(configURL: dir.appendingPathComponent("config.json")),
            learningStore: SelfLearningStore(memoryURL: dir.appendingPathComponent("memory.json")),
            historyStore: HistoryStore(directory: dir.appendingPathComponent("sessions", isDirectory: true))
        )
        controller.startOverlayIPC(directory: ipcDir, notificationName: notif)
        defer { controller.stopOverlayIPC() }

        let client = OverlayIPCClient(directory: ipcDir, notificationName: notif, defaultWaitForAckMs: liveOverlayAckTimeoutMs)
        let delivery = await client.send(.ink([
            .circle(cx: 500, cy: 500, radius: 100, options: InkShapeOptions()),
            .label(x: 100, y: 200, text: "Hello", options: InkLabelOptions()),
        ]))
        #expect(delivery.delivered)
        #expect(delivery.ack?.ok == true)
        #expect(delivery.ack?.activeAnnotationCount == 2)
        #expect(controller.inkCanvas.items.count == 2)

        let removal = await client.send(.ink([.eraser(points: nil, id: "1")]))
        #expect(removal.delivered)
        #expect(removal.ack?.activeAnnotationCount == 1)
        #expect(controller.inkCanvas.items.map(\.annotationID) == ["2"])

        #expect(OverlayIPCCommand.ink([]).validationError() != nil)
        #expect(OverlayIPCCommand.ink([.clear]).validationError() == nil)
    }

    @Test @MainActor func mcpInkToolAndTranscriptReplay() async throws {
        let dir = try inkTempDirectory("mcp-ink")
        defer { try? FileManager.default.removeItem(at: dir) }
        let ipcDir = dir.appendingPathComponent("overlay-ipc", isDirectory: true)
        let notif = Notification.Name("dev.danslab.zeus.test.mcpink.\(UUID().uuidString)")
        let sessionsDir = dir.appendingPathComponent("sessions", isDirectory: true)
        try FileManager.default.createDirectory(at: sessionsDir, withIntermediateDirectories: true)
        let transcript = SessionTranscript(
            sessionID: "replay-1",
            goal: "Replay me",
            provider: .deepseek,
            model: "mock",
            interactionMode: .act,
            reviewMode: .safe,
            outcome: "completed",
            steps: [
                TranscriptStep(step: 1, actionSummary: "click 500 500", risk: "low", verdict: "executed", logicalX: 500, logicalY: 500, latencyMs: 9),
                TranscriptStep(step: 2, actionSummary: "done", risk: "low", verdict: "executed"),
            ]
        )
        try transcript.save(to: sessionsDir)

        let store = ConfigStore(configURL: dir.appendingPathComponent("config.json"))
        let controller = AppController(
            configStore: store,
            learningStore: SelfLearningStore(memoryURL: dir.appendingPathComponent("memory.json")),
            historyStore: HistoryStore(directory: sessionsDir)
        )
        controller.startOverlayIPC(directory: ipcDir, notificationName: notif)
        defer { controller.stopOverlayIPC() }

        let server = MCPServer(
            configStore: store,
            capturer: SyntheticScreenCapture(),
            inputDriver: DryRunInputDriver(),
            auditLogger: AuditLogger(logURL: dir.appendingPathComponent("audit.jsonl")),
            learningStore: SelfLearningStore(memoryURL: dir.appendingPathComponent("memory.json")),
            overlayIPC: OverlayIPCClient(directory: ipcDir, notificationName: notif, defaultWaitForAckMs: liveOverlayAckTimeoutMs),
            dryRunByDefault: true,
            historyStore: HistoryStore(directory: sessionsDir)
        )
        _ = await server.handleLine(#"{"jsonrpc":"2.0","id":0,"method":"initialize","params":{}}"#)

        let inkResp = await inkCall(server, id: 1, tool: "zeus_ink", arguments: [
            "commands": [
                "circle 500,500,100 red",
                "label 200,300 style body blue : Look here",
                "pen2 100,100 150,150",
            ],
        ])
        let inkPayload = inkDecodeToolPayload(inkResp)
        #expect(inkPayload?["ok"] as? Bool == true)
        #expect(inkPayload?["applied"] as? Int == 3)
        #expect(inkPayload?["deliveredToOverlay"] as? Bool == true)
        #expect(inkPayload?["activeInkItems"] as? Int == 3)
        #expect(controller.inkCanvas.items.count == 3)

        let clearInkResp = await inkCall(server, id: 2, tool: "zeus_ink", arguments: [
            "commands": ["circle 100,100,20"],
            "clear": true,
        ])
        #expect(inkDecodeToolPayload(clearInkResp)?["activeInkItems"] as? Int == 1)
        #expect(controller.inkCanvas.items.count == 1)

        let badInkResp = await inkCall(server, id: 3, tool: "zeus_ink", arguments: [
            "commands": ["circle 500,500,0"],
        ])
        #expect(badInkResp?.contains("\"isError\":true") == true)
        #expect(controller.inkCanvas.items.count == 1)

        let replayResp = await inkCall(server, id: 4, tool: "zeus_history", arguments: [
            "action": "transcript",
            "session_id": "replay-1",
        ])
        let replayPayload = inkDecodeToolPayload(replayResp)
        let steps = replayPayload?["steps"] as? [[String: Any]] ?? []
        #expect(steps.count == 2)
        #expect(steps.first?["action"] as? String == "click 500 500")
        #expect(steps.first?["logical_x"] as? Double == 500)
        #expect((replayPayload?["session"] as? [String: Any])?["goal"] as? String == "Replay me")

        let missingReplay = await inkCall(server, id: 5, tool: "zeus_history", arguments: [
            "action": "transcript",
            "session_id": "missing",
        ])
        #expect(missingReplay?.contains("\"isError\":true") == true)
    }
}

// MARK: - HUD Top-Corner Snapping

@Suite("HUDSnapPolicy")
struct HUDSnapPolicyTests {
    @Test func snapsNearTopLeftAndTopRightCorners() {
        let visible = CGRect(x: 0, y: 0, width: 1_440, height: 900)
        let size = CGSize(width: 320, height: 44)
        let topY = round(visible.maxY - size.height - 8)

        let left = HUDSnapPolicy.snappedOrigin(for: CGRect(origin: CGPoint(x: 20, y: topY - 10), size: size), in: visible)
        #expect(left?.corner == .topLeft)
        #expect(left?.origin == CGPoint(x: 8, y: topY))

        let rightX = round(visible.maxX - size.width - 8)
        let right = HUDSnapPolicy.snappedOrigin(for: CGRect(origin: CGPoint(x: rightX - 12, y: topY + 6), size: size), in: visible)
        #expect(right?.corner == .topRight)
        #expect(right?.origin == CGPoint(x: rightX, y: topY))

        let centered = HUDSnapPolicy.snappedOrigin(
            for: CGRect(origin: CGPoint(x: visible.midX - size.width / 2, y: topY), size: size),
            in: visible
        )
        #expect(centered == nil)

        let low = HUDSnapPolicy.snappedOrigin(
            for: CGRect(origin: CGPoint(x: 8, y: 300), size: size),
            in: visible
        )
        #expect(low == nil)

        let narrow = HUDSnapPolicy.snappedOrigin(
            for: CGRect(origin: .zero, size: size),
            in: CGRect(x: 0, y: 0, width: 200, height: 900)
        )
        #expect(narrow == nil)
    }
}
