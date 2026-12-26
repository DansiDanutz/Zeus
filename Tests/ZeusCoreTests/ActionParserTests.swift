import Testing
import ZeusCore

@Suite("ActionParser")
struct ActionParserTests {
    @Test("Reads arguments that DeepSeek mixed with its own call format")
    func readsMixedCallFormat() throws {
        let mixed = ToolCallPayload(name: "click", argumentsJSON: #"{"target": {"point" string="false">{"x": 600, "y": 400}}}"#)
        let parsed = try ActionParser.parse(toolCalls: [mixed], assistantText: nil)
        #expect(parsed.actions == [.click(target: .point(PointSpec(x: 600, y: 400)), button: .left, clicks: 1)])
        #expect(throws: ActionParseError.self) {
            try ActionParser.parse(toolCalls: [ToolCallPayload(name: "click", argumentsJSON: #"{"target": {"point" "x": 600}"#)], assistantText: nil)
        }
    }

    @Test("Accepts flattened {x, y} targets from DeepSeek chat models (DeskDive PR #103 fix)")
    func acceptsFlattenedTargetPoints() throws {
        let flat = ToolCallPayload(name: "click", argumentsJSON: "{\"target\":{\"x\":0.5,\"y\":0.5}}")
        let nested = ToolCallPayload(name: "click", argumentsJSON: "{\"target\":{\"point\":{\"x\":0.5,\"y\":0.5}}}")

        let parsedFlat = try ActionParser.parse(toolCalls: [flat], assistantText: nil)
        let parsedNested = try ActionParser.parse(toolCalls: [nested], assistantText: nil)

        #expect(parsedFlat.actions == parsedNested.actions)
        #expect(parsedFlat.actions.first == .click(target: .point(PointSpec(x: 0.5, y: 0.5)), button: .left, clicks: 1))
    }

    @Test("Accepts top-level coordinates, array coordinates, box_2d, element_id, and query targets")
    func acceptsAllValidTargetVariants() throws {
        let topLevel = try ActionParser.parse(
            toolCalls: [ToolCallPayload(name: "click", argumentsJSON: "{\"x\":500,\"y\":300}")],
            assistantText: nil
        )
        #expect(topLevel.actions.first == .click(target: .point(PointSpec(x: 500, y: 300)), button: .left, clicks: 1))

        let arrayCoord = try ActionParser.parse(
            toolCalls: [ToolCallPayload(name: "click", argumentsJSON: "{\"coordinate\":[250,750]}")],
            assistantText: nil
        )
        #expect(arrayCoord.actions.first == .click(target: .point(PointSpec(x: 250, y: 750)), button: .left, clicks: 1))

        let elementID = try ActionParser.parse(
            toolCalls: [ToolCallPayload(name: "click", argumentsJSON: "{\"target\":{\"element_id\":14}}")],
            assistantText: nil
        )
        #expect(elementID.actions.first == .click(target: .elementID(14), button: .left, clicks: 1))

        let semantic = try ActionParser.parse(
            toolCalls: [ToolCallPayload(name: "click", argumentsJSON: "{\"target\":{\"query\":\"API Platform\"}}")],
            assistantText: nil
        )
        #expect(semantic.actions.first == .click(target: .query("API Platform"), button: .left, clicks: 1))
    }

    @Test("Parses Skydive annotate and clear_annotations actions")
    func parsesSkydiveAnnotate() throws {
        let call = ToolCallPayload(
            name: "annotate",
            argumentsJSON: "{\"target\":{\"x\":420,\"y\":180},\"style\":\"circle\",\"label\":\"Click Dark Mode toggle\",\"duration_seconds\":10}"
        )
        let parsed = try ActionParser.parse(toolCalls: [call], assistantText: nil)
        #expect(parsed.actions.first == .annotate(
            target: .point(PointSpec(x: 420, y: 180)),
            style: .circle,
            label: "Click Dark Mode toggle",
            durationSeconds: 10
        ))

        let clear = try ActionParser.parse(toolCalls: [ToolCallPayload(name: "clear_annotations", argumentsJSON: "{}")], assistantText: nil)
        #expect(clear.actions.first == .clearAnnotations)
    }

    @Test("Parses markdown-fenced JSON fallback from local models without native tools")
    func parsesMarkdownFencedJSON() throws {
        let text = """
        I will highlight the settings button first.
        ```json
        {"action": "click", "target": {"x": 640, "y": 400}}
        ```
        """
        let parsed = try ActionParser.parse(toolCalls: [], assistantText: text)
        #expect(parsed.actions.first == .click(target: .point(PointSpec(x: 640, y: 400)), button: .left, clicks: 1))
    }

    @Test("Strictly rejects malformed extra fields, mixed targets, and negative coordinates")
    func rejectsMalformedTargets() {
        #expect(throws: ActionParseError.self) {
            _ = try ActionParser.parse(
                toolCalls: [ToolCallPayload(name: "click", argumentsJSON: "{\"target\":{\"x\":0.5,\"y\":0.5,\"extra\":2}}")],
                assistantText: nil
            )
        }
        #expect(throws: ActionParseError.self) {
            _ = try ActionParser.parse(
                toolCalls: [ToolCallPayload(name: "click", argumentsJSON: "{\"target\":{\"query\":\"OK\",\"x\":10,\"y\":20}}")],
                assistantText: nil
            )
        }
        #expect(throws: ActionParseError.self) {
            _ = try ActionParser.parse(
                toolCalls: [ToolCallPayload(name: "click", argumentsJSON: "{\"target\":{\"x\":-5,\"y\":20}}")],
                assistantText: nil
            )
        }
    }
}
