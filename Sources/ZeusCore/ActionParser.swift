import Foundation

public enum ActionParseError: Error, LocalizedError, Sendable, Equatable {
    case invalidJSON(String)
    case missingActionName
    case unknownAction(String)
    case invalidTarget(String)
    case missingRequiredArgument(String)
    case argumentOutOfRange(String)

    public var errorDescription: String? {
        switch self {
        case let .invalidJSON(msg): "Invalid JSON action payload: \(msg)"
        case .missingActionName: "Action payload is missing a tool/action name."
        case let .unknownAction(name): "Unsupported desktop action: \(name)"
        case let .invalidTarget(reason): "Invalid target specification: \(reason)"
        case let .missingRequiredArgument(arg): "Missing required argument: \(arg)"
        case let .argumentOutOfRange(detail): "Argument out of range: \(detail)"
        }
    }
}

public struct ToolCallPayload: Sendable, Equatable {
    public let name: String
    public let argumentsJSON: String

    public init(name: String, argumentsJSON: String) {
        self.name = name
        self.argumentsJSON = argumentsJSON
    }
}

public struct ParsedPlannerTurn: Sendable, Equatable {
    public let actions: [DesktopAction]
    public let thought: String

    public init(actions: [DesktopAction], thought: String = "") {
        self.actions = actions
        self.thought = thought
    }
}

/// Parses OpenAI tool calls and raw/fenced JSON payloads into validated `DesktopAction`s.
/// Fixes DeskDive PR #103 by normalizing flattened `{"x":..., "y":...}` targets alongside
/// nested `point`, arrays, `box_2d`, Set-of-Marks `element_id`, and semantic `query` targets.
public enum ActionParser {
    /// Largest magnitude accepted for any number in an action. Real coordinates, scroll amounts,
    /// radii and durations are orders of magnitude smaller; anything beyond this is a malformed
    /// or hostile payload that would overflow integer conversions further down the pipeline.
    public static let maxNumericMagnitude: Double = 1_000_000

    public static func parse(
        toolCalls: [ToolCallPayload],
        assistantText: String?
    ) throws -> ParsedPlannerTurn {
        if !toolCalls.isEmpty {
            var actions: [DesktopAction] = []
            for call in toolCalls {
                let dict = try decodeDictionary(from: call.argumentsJSON)
                actions.append(contentsOf: try parseActions(name: call.name, args: dict))
            }
            return ParsedPlannerTurn(actions: actions, thought: assistantText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
        }

        let trimmed = assistantText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmed.isEmpty else {
            throw ActionParseError.missingActionName
        }

        if let jsonSnippet = extractJSONSnippet(from: trimmed) {
            if let data = jsonSnippet.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) {
                if let dict = obj as? [String: Any] {
                    if let steps = dict["actions"] as? [[String: Any]], !steps.isEmpty {
                        let parsed = try steps.flatMap { try parseActionObject($0) }
                        let thought = (dict["thought"] as? String) ?? ""
                        return ParsedPlannerTurn(actions: parsed, thought: thought)
                    }
                    let actions = try parseActionObject(dict)
                    let thought = (dict["thought"] as? String) ?? ""
                    return ParsedPlannerTurn(actions: actions, thought: thought)
                }
                if let arr = obj as? [[String: Any]], !arr.isEmpty {
                    let parsed = try arr.flatMap { try parseActionObject($0) }
                    return ParsedPlannerTurn(actions: parsed)
                }
            }
            // JSON existed in response but was malformed.
            throw ActionParseError.invalidJSON("Malformed JSON action block in assistant text.")
        }

        // A prose answer is not proof that a desktop task completed. Only an explicit
        // structured `done` action (or a valid JSON fallback) can finish a session.
        // The caller feeds this error back to the model for a bounded correction retry.
        throw ActionParseError.missingActionName
    }

    public static func parseAction(name rawName: String, args: [String: Any]) throws -> DesktopAction {
        try validateNumericRange(args, path: "arguments")
        let name = normalizeActionName(rawName)
        switch name {
        case "click", "left_click":
            let target = try extractTarget(from: args).named(args["name"] as? String)
            let button = MouseButton(rawValue: (args["button"] as? String)?.lowercased() ?? "left") ?? .left
            let clicks = max(1, min(3, intValue(args["clicks"]) ?? 1))
            return .click(target: target, button: button, clicks: clicks)

        case "double_click", "doubleclick":
            return .doubleClick(target: try extractTarget(from: args).named(args["name"] as? String))

        case "triple_click", "tripleclick":
            return .tripleClick(target: try extractTarget(from: args))

        case "right_click", "rightclick", "context_click":
            return .rightClick(target: try extractTarget(from: args).named(args["name"] as? String))

        case "move", "hover", "mouse_move":
            return .move(target: try extractTarget(from: args))

        case "drag":
            let from = try extractTarget(from: args, key: "from", allowTopLevelFallback: false)
            let to = try extractTarget(from: args, key: "to", allowTopLevelFallback: false)
            return .drag(from: from, to: to)

        case "draw_path":
            guard let pts = try parsePointsArray(args["points"]), pts.count >= 2 else {
                throw ActionParseError.missingRequiredArgument("points")
            }
            return .drawPath(points: pts)

        case "draw_circle", "draw_arc":
            guard let x = doubleValue(args["x"] ?? args["cx"]),
                  let y = doubleValue(args["y"] ?? args["cy"]),
                  let radius = doubleValue(args["radius"] ?? args["r"]),
                  radius >= 1, radius <= 450 else {
                throw ActionParseError.missingRequiredArgument("x/y/radius")
            }
            let unit = parseUnit(args["unit"])
            let resolvedUnit: CoordinateUnit = (unit == .auto) ? .grid1000 : unit
            let startDeg = (name == "draw_circle") ? 0.0 : (doubleValue(args["start_deg"] ?? args["startDeg"]) ?? 0.0)
            let endDeg = (name == "draw_circle") ? 360.0 : (doubleValue(args["end_deg"] ?? args["endDeg"]) ?? 360.0)
            return .drawArc(
                center: PointSpec(x: x, y: y, unit: resolvedUnit),
                radius: radius,
                startDeg: startDeg,
                endDeg: endDeg
            )

        case "type_text", "type", "write", "input_text":
            guard let text = (args["text"] as? String) ?? (args["content"] as? String) else {
                throw ActionParseError.missingRequiredArgument("text")
            }
            let submit = (args["submit"] as? Bool) ?? (args["press_enter"] as? Bool) ?? false
            return .typeText(text: text, submit: submit)

        case "hotkey", "key_combo", "press", "shortcut":
            if let keys = args["keys"] as? [String], !keys.isEmpty {
                return .hotkey(keys: keys)
            }
            if let combo = (args["keys"] as? String) ?? (args["shortcut"] as? String) ?? (args["key"] as? String) {
                let parts = combo
                    .split(whereSeparator: { $0 == "+" || $0 == " " })
                    .map { String($0).trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
                if !parts.isEmpty {
                    return .hotkey(keys: parts)
                }
            }
            throw ActionParseError.missingRequiredArgument("keys")

        case "scroll":
            let target = try? extractTarget(from: args)
            let dx = doubleValue(args["delta_x"] ?? args["deltaX"] ?? args["dx"]) ?? 0
            let dy = doubleValue(args["delta_y"] ?? args["deltaY"] ?? args["dy"]) ?? -240
            return .scroll(target: target, deltaX: dx, deltaY: dy)

        case "open_app", "launch", "open_application":
            guard let app = (args["name"] as? String) ?? (args["app"] as? String) ?? (args["application"] as? String),
                  !app.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ActionParseError.missingRequiredArgument("name")
            }
            return .openApp(name: app.trimmingCharacters(in: .whitespacesAndNewlines))

        case "menu", "menu_command", "select_menu":
            guard let path = (args["path"] as? String) ?? (args["command"] as? String),
                  !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ActionParseError.missingRequiredArgument("path")
            }
            return .menu(path: path.trimmingCharacters(in: .whitespacesAndNewlines))

        case "page", "web_page":
            let value = (args["value"] as? String) ?? (args["value"] as? Bool).map { $0 ? "on" : "off" } ?? doubleValue(args["value"]).map { $0 == $0.rounded() && abs($0) < 1e15 ? String(Int($0)) : String($0) }
            guard let operation = args["operation"] as? String, let target = args["target"] as? String,
                  let command = PageCommand(operation: operation, target: target, value: value) else {
                throw ActionParseError.missingRequiredArgument("operation/target/value")
            }
            return .page(command)

        case "mac", "native":
            return .mac(try NativeCommand(arguments: args))

        case "orchestrate", "run_tool":
            let kind = (args["kind"] as? String) ?? ""
            let target = (args["target"] as? String)
                ?? (args["command"] as? String)
                ?? (args["task"] as? String)
                ?? (args["name"] as? String)
                ?? (args["script"] as? String)
                ?? ""
            let input: String?
            if let s = args["input"] as? String {
                input = s
            } else if let s = args["arguments_json"] as? String {
                input = s
            } else if let dict = (args["input"] ?? args["arguments"]) as? [String: Any],
                      let data = try? JSONSerialization.data(withJSONObject: dict) {
                input = String(decoding: data, as: UTF8.self)
            } else if let s = args["arguments"] as? String {
                input = s
            } else {
                input = nil
            }
            let cwd = args["cwd"] as? String
            let timeout = doubleValue(args["timeout_seconds"]).map { Int(min(max($0, 1), Double(OrchestrateCommand.longestSeconds))) }
            guard let command = OrchestrateCommand(kind: kind, target: target, input: input, cwd: cwd, timeoutSeconds: timeout) else {
                throw ActionParseError.missingRequiredArgument("kind/target")
            }
            return .orchestrate(command)

        case "open_url", "open_link", "navigate":
            guard let raw = (args["url"] as? String) ?? (args["value"] as? String),
                  let url = URL(string: raw), let scheme = url.scheme?.lowercased(),
                  (scheme == "https" || scheme == "http"), url.host != nil else {
                throw ActionParseError.missingRequiredArgument("url")
            }
            return .openURL(url: raw)

        case "spotlight", "spotlight_search":
            guard let query = (args["query"] as? String) ?? (args["text"] as? String),
                  !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ActionParseError.missingRequiredArgument("query")
            }
            return .spotlight(query: query.trimmingCharacters(in: .whitespacesAndNewlines))

        case "paste", "paste_text":
            guard let text = args["text"] as? String, !text.isEmpty else {
                throw ActionParseError.missingRequiredArgument("text")
            }
            return .paste(text: text)

        case "space_left", "desktop_left", "previous_desktop", "prev_desktop":
            return .hotkey(keys: ["ctrl", "left"])

        case "space_right", "desktop_right", "next_desktop":
            return .hotkey(keys: ["ctrl", "right"])

        case "release", "release_all", "release_keys":
            return .releaseAll

        case "confirm", "confirm_pause", "review":
            let rawMs = intValue(args["milliseconds"] ?? args["ms"] ?? args["duration_ms"]) ?? 1_000
            let ms = min(30_000, max(100, rawMs))
            let target = try? extractTarget(from: args)
            return .confirmPause(target: target, milliseconds: ms)

        case "screenshot", "refresh", "look":
            return .inspect(reason: "screenshot")

        case "hangup", "hang_up":
            return .hangup

        case "glide", "glide_scroll":
            let dir = ((args["direction"] as? String) ?? "down").lowercased()
            let speed = ((args["speed"] as? String) ?? "slow").lowercased()
            let validDir = dir == "up" ? "up" : "down"
            let validSpeed = ["slow", "medium", "fast", "stop"].contains(speed) ? speed : "slow"
            return .glideScroll(direction: validDir, speed: validSpeed)

        case "open_notification_center", "notification_center", "notifications":
            return .openNotificationCenter

        case "ink", "draw_ink", "canvas":
            guard let raw = (args["command"] as? String) ?? (args["text"] as? String),
                  let command = InkDSLParser.parse(line: raw) else {
                throw ActionParseError.missingRequiredArgument("command")
            }
            return .ink(command: command)

        case "wait", "sleep":
            let seconds = min(30.0, max(0.1, doubleValue(args["seconds"] ?? args["duration"]) ?? 1.0))
            return .wait(seconds: seconds)

        case "inspect":
            let reason = (args["reason"] as? String) ?? "Refreshing screen state"
            return .inspect(reason: reason)

        case "zoom_inspect", "inspect_region", "zoom":
            let rawBox = args["box_2d"] ?? args["box"] ?? args["target"]
            if let rawBox {
                let target = try parseTarget(from: rawBox is [Any] ? ["box_2d": rawBox] : rawBox)
                if case let .box(box) = target {
                    let reason = (args["reason"] as? String) ?? "Inspecting zoomed detail"
                    return .zoomInspect(box: box, reason: reason)
                }
            }
            throw ActionParseError.missingRequiredArgument("box_2d")

        case "say", "speak":
            guard let text = (args["text"] as? String) ?? (args["message"] as? String),
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ActionParseError.missingRequiredArgument("text")
            }
            return .say(text: text.trimmingCharacters(in: .whitespacesAndNewlines))

        case "annotate", "highlight", "callout", "draw":
            let rawStyle = ((args["style"] as? String) ?? (name == "highlight" ? "highlight" : "callout")).lowercased()
            let style = parseAnnotationStyle(rawStyle)
            let parsedPoints = try parsePointsArray(args["points"])
            let target: ActionTarget
            if let firstPt = parsedPoints?.first, args["target"] == nil && args["x"] == nil && args["point"] == nil && args["box_2d"] == nil && args["element_id"] == nil && args["query"] == nil {
                target = .point(firstPt)
            } else {
                target = try extractTarget(from: args)
            }
            let toTarget = args["to"] != nil
                ? try extractTarget(from: args, key: "to", allowTopLevelFallback: false)
                : nil
            let label = (args["label"] as? String) ?? (args["text"] as? String) ?? ""
            let duration = doubleValue(args["duration_seconds"] ?? args["duration"])
            let colorHex = parseAnnotationColor(args["color"] as? String)
            let stepNum = intValue(args["step"] ?? args["step_number"])
            let rawIDArg = args["id"] ?? args["annotation_id"]
            let normalizedAnnotationID: String?
            if let rawIDArg {
                guard let idString = rawIDArg as? String else {
                    throw ActionParseError.invalidJSON("Annotation id must be a non-empty identifier.")
                }
                let normalized = ScreenAnnotation.normalizeID(idString)
                guard !normalized.isEmpty else {
                    throw ActionParseError.invalidJSON("Annotation id must be a non-empty identifier.")
                }
                normalizedAnnotationID = normalized
            } else {
                normalizedAnnotationID = nil
            }
            let options = AnnotationOptions(
                annotationID: normalizedAnnotationID,
                keep: (args["keep"] as? Bool) ?? false,
                iconName: args["icon"] as? String,
                lineWidth: doubleValue(args["width"] ?? args["line_width"]).map { min(24.0, max(1.0, $0)) },
                straight: (args["straight"] as? Bool) ?? false
            )
            return .annotate(
                target: target,
                style: style,
                label: label,
                durationSeconds: duration,
                toTarget: toTarget,
                colorHex: colorHex,
                stepNumber: stepNum,
                points: parsedPoints,
                options: (options == AnnotationOptions()) ? nil : options
            )

        case "erase_annotation", "erase":
            guard let id = (args["id"] as? String) ?? (args["annotation_id"] as? String) else {
                throw ActionParseError.missingRequiredArgument("id")
            }
            let normalized = ScreenAnnotation.normalizeID(id)
            guard !normalized.isEmpty else {
                throw ActionParseError.missingRequiredArgument("id")
            }
            return .eraseAnnotation(id: normalized)

        case "clear_annotations":
            return .clearAnnotations

        case "done", "finish", "complete":
            let summary = (args["summary"] as? String) ?? (args["message"] as? String) ?? "Task completed."
            return .done(summary: summary)

        case "ask_user", "ask":
            guard let question = (args["question"] as? String) ?? (args["message"] as? String) else {
                throw ActionParseError.missingRequiredArgument("question")
            }
            return .askUser(question: question)

        default:
            throw ActionParseError.unknownAction(rawName)
        }
    }

    public static func parseTarget(from rawValue: Any) throws -> ActionTarget {
        if let str = rawValue as? String {
            let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                throw ActionParseError.invalidTarget("Empty string query target.")
            }
            return .query(trimmed)
        }

        if let arr = rawValue as? [Any] {
            return try parseCoordinateArray(arr, unit: .auto)
        }

        guard let dict = rawValue as? [String: Any] else {
            throw ActionParseError.invalidTarget("Target must be a coordinate object, box_2d, element_id, or query.")
        }

        let hasQuery = dict["query"] != nil
        let hasPoint = dict["point"] != nil
        let hasFlatXY = dict["x"] != nil || dict["y"] != nil
        let hasBox = dict["box_2d"] != nil || dict["box"] != nil
        let hasCoord = dict["coordinate"] != nil || dict["coordinates"] != nil
        let hasElementID = dict["element_id"] != nil || dict["id"] != nil

        let variantCount = [hasQuery, hasPoint, hasFlatXY, hasBox, hasCoord, hasElementID].filter { $0 }.count
        if variantCount == 0 {
            throw ActionParseError.invalidTarget("Target object has no point, x/y, box_2d, element_id, or query.")
        }
        if variantCount > 1 {
            throw ActionParseError.invalidTarget("Target must specify exactly one of point, flat x/y, box_2d, element_id, or query.")
        }

        let unit = parseUnit(dict["unit"])

        if let queryVal = dict["query"] {
            let allowed: Set<String> = ["query"]
            let extra = Set(dict.keys).subtracting(allowed)
            if !extra.isEmpty {
                throw ActionParseError.invalidTarget("Unexpected extra fields alongside query: \(extra.sorted().joined(separator: ", "))")
            }
            guard let queryStr = queryVal as? String, !queryStr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ActionParseError.invalidTarget("query must be a non-empty string.")
            }
            return .query(queryStr.trimmingCharacters(in: .whitespacesAndNewlines))
        }

        if let rawID = dict["element_id"] ?? dict["id"] {
            let allowed: Set<String> = ["element_id", "id"]
            let extra = Set(dict.keys).subtracting(allowed)
            if !extra.isEmpty {
                throw ActionParseError.invalidTarget("Unexpected extra fields alongside element_id.")
            }
            guard let id = intValue(rawID), id > 0 else {
                throw ActionParseError.invalidTarget("element_id must be a positive integer.")
            }
            return .elementID(id)
        }

        if let pointVal = dict["point"] {
            let allowed: Set<String> = ["point", "unit"]
            let extra = Set(dict.keys).subtracting(allowed)
            if !extra.isEmpty {
                throw ActionParseError.invalidTarget("Unexpected extra fields alongside point.")
            }
            if let pointArr = pointVal as? [Any] {
                return try parseCoordinateArray(pointArr, unit: unit)
            }
            guard let pointDict = pointVal as? [String: Any] else {
                throw ActionParseError.invalidTarget("point must be {\"x\": ..., \"y\": ...} or [x, y].")
            }
            return try parseFlatPoint(pointDict, fallbackUnit: unit)
        }

        if hasFlatXY {
            return try parseFlatPoint(dict, fallbackUnit: unit)
        }

        if let coordArr = (dict["coordinate"] ?? dict["coordinates"]) as? [Any] {
            return try parseCoordinateArray(coordArr, unit: unit)
        }

        if let boxArr = (dict["box_2d"] ?? dict["box"]) as? [Any] {
            guard boxArr.count == 4,
                  let ymin = doubleValue(boxArr[0]),
                  let xmin = doubleValue(boxArr[1]),
                  let ymax = doubleValue(boxArr[2]),
                  let xmax = doubleValue(boxArr[3]),
                  ymin.isFinite, xmin.isFinite, ymax.isFinite, xmax.isFinite,
                  ymin >= 0, xmin >= 0, xmax >= xmin, ymax >= ymin else {
                throw ActionParseError.invalidTarget("box_2d must be four non-negative numbers [ymin, xmin, ymax, xmax].")
            }
            return .box(Box2D(ymin: ymin, xmin: xmin, ymax: ymax, xmax: xmax, unit: unit))
        }

        throw ActionParseError.invalidTarget("Unrecognized target shape.")
    }

    // MARK: - Internal Helpers

    private static func parseActionObject(_ dict: [String: Any]) throws -> [DesktopAction] {
        let namedByTool = (dict["action"] as? String) ?? (dict["tool"] as? String)
        guard let rawName = namedByTool ?? (dict["name"] as? String) else {
            throw ActionParseError.missingActionName
        }
        let args = (dict["arguments"] as? [String: Any])
            ?? (dict["args"] as? [String: Any])
            // "name" is what the control is called, unless it already said what to do.
            ?? (namedByTool == nil ? dict.filter { $0.key != "name" } : dict)
        return try parseActions(name: rawName, args: args)
    }

    private static func parseActions(name rawName: String, args: [String: Any]) throws -> [DesktopAction] {
        let name = normalizeActionName(rawName)
        if name == "ink" || name == "draw_ink" || name == "canvas" {
            if let commands = args["commands"] as? [String], !commands.isEmpty {
                return try commands.map { line in
                    guard let command = InkDSLParser.parse(line: line) else {
                        throw ActionParseError.invalidJSON("Invalid ink command: \(line)")
                    }
                    return .ink(command: command)
                }
            }
        }
        let action = try parseAction(name: rawName, args: args)
        if case .typeText = action, let target = args["target"] ?? args["element_id"].map({ ["element_id": $0] }) {
            return [.click(target: try parseTarget(from: target), button: .left, clicks: 1), action]
        }
        return [action]
    }

    private static func extractTarget(
        from args: [String: Any],
        key: String = "target",
        allowTopLevelFallback: Bool = true
    ) throws -> ActionTarget {
        if let rawTarget = args[key] {
            return try parseTarget(from: rawTarget)
        }

        guard allowTopLevelFallback else {
            throw ActionParseError.missingRequiredArgument(key)
        }

        // Top-level fallbacks emitted by chat models without a `target` wrapper.
        if let elementID = intValue(args["element_id"]), elementID > 0 {
            return .elementID(elementID)
        }
        if let query = args["query"] as? String, !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .query(query.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        if let point = args["point"] {
            return try parseTarget(from: ["point": point, "unit": args["unit"] as Any].compactMapValues { $0 is NSNull ? nil : $0 })
        }
        if let coord = args["coordinate"] ?? args["coordinates"] {
            return try parseTarget(from: ["coordinate": coord])
        }
        if let box = args["box_2d"] {
            return try parseTarget(from: ["box_2d": box])
        }
        if args["x"] != nil && args["y"] != nil {
            var flat: [String: Any] = ["x": args["x"]!, "y": args["y"]!]
            if let unit = args["unit"] { flat["unit"] = unit }
            return try parseFlatPoint(flat, fallbackUnit: .auto)
        }

        throw ActionParseError.missingRequiredArgument(key)
    }

    private static func parseFlatPoint(_ dict: [String: Any], fallbackUnit: CoordinateUnit) throws -> ActionTarget {
        let allowed: Set<String> = ["x", "y", "unit"]
        let extra = Set(dict.keys).subtracting(allowed)
        if !extra.isEmpty {
            throw ActionParseError.invalidTarget("Unexpected extra fields in point object: \(extra.sorted().joined(separator: ", "))")
        }
        guard let rawX = dict["x"], let rawY = dict["y"],
              let x = doubleValue(rawX), let y = doubleValue(rawY),
              x.isFinite, y.isFinite else {
            throw ActionParseError.invalidTarget("Point must have numeric finite x and y.")
        }
        guard x >= 0, y >= 0 else {
            throw ActionParseError.invalidTarget("Point coordinates must be non-negative.")
        }
        let unit = dict["unit"] != nil ? parseUnit(dict["unit"]) : fallbackUnit
        return .point(PointSpec(x: x, y: y, unit: unit))
    }

    private static func parseCoordinateArray(_ arr: [Any], unit: CoordinateUnit) throws -> ActionTarget {
        guard arr.count == 2,
              let x = doubleValue(arr[0]),
              let y = doubleValue(arr[1]),
              x.isFinite, y.isFinite, x >= 0, y >= 0 else {
            throw ActionParseError.invalidTarget("Coordinate array must contain two non-negative numbers [x, y].")
        }
        return .point(PointSpec(x: x, y: y, unit: unit))
    }

    private static func parseUnit(_ raw: Any?) -> CoordinateUnit {
        guard let str = (raw as? String)?.lowercased() else { return .auto }
        switch str {
        case "px", "pixel", "pixels": return .pixels
        case "grid1000", "0..1000", "1000": return .grid1000
        case "unit", "unit01", "0..1", "normalized": return .unit01
        default: return .auto
        }
    }

    private static func normalizeActionName(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "-", with: "_")
    }

    private static func decodeDictionary(from json: String) throws -> [String: Any] {
        let trimmed = json.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return [:] }
        func decode(_ text: String) -> [String: Any]? {
            try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
        }
        // DeepSeek sometimes writes `"point" string="false">{…}`, its own call format, inside the JSON.
        guard let object = decode(trimmed) ?? decode(trimmed.replacing(#/"\s+string="false">/#, with: "\":")) else {
            throw ActionParseError.invalidJSON(trimmed)
        }
        return object
    }

    private static func extractJSONSnippet(from text: String) -> String? {
        if let start = text.range(of: "```json"),
           let end = text.range(of: "```", range: start.upperBound..<text.endIndex) {
            return String(text[start.upperBound..<end.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let start = text.range(of: "```"),
           let end = text.range(of: "```", range: start.upperBound..<text.endIndex) {
            let candidate = String(text[start.upperBound..<end.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            if candidate.hasPrefix("{") || candidate.hasPrefix("[") {
                return candidate
            }
        }
        if let firstBrace = text.firstIndex(of: "{"),
           let lastBrace = text.lastIndex(of: "}"),
           firstBrace <= lastBrace {
            return String(text[firstBrace...lastBrace])
        }
        if let firstBracket = text.firstIndex(of: "["),
           let lastBracket = text.lastIndex(of: "]"),
           firstBracket <= lastBracket {
            return String(text[firstBracket...lastBracket])
        }
        return nil
    }

    /// Rejects NaN, infinity and absurdly large numbers anywhere in the arguments, before any
    /// of them reaches an `Int` conversion (which traps) or the input driver.
    private static func validateNumericRange(_ value: Any, path: String) throws {
        if let dict = value as? [String: Any] {
            for (key, nested) in dict {
                try validateNumericRange(nested, path: "\(path).\(key)")
            }
        } else if let array = value as? [Any] {
            for (index, nested) in array.enumerated() {
                try validateNumericRange(nested, path: "\(path)[\(index)]")
            }
        } else if let number = doubleValue(value), !(number.magnitude <= maxNumericMagnitude) {
            // `!(x <= limit)` is also true for NaN, which every ordered comparison rejects.
            throw ActionParseError.argumentOutOfRange(
                "\(path) must be a finite number within ±\(Int(maxNumericMagnitude))."
            )
        }
    }

    private static func doubleValue(_ any: Any?) -> Double? {
        switch any {
        case let d as Double: return d
        case let i as Int: return Double(i)
        case let n as NSNumber:
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return nil }
            return n.doubleValue
        default:
            return nil
        }
    }

    private static func intValue(_ any: Any?) -> Int? {
        switch any {
        case let i as Int: return i
        case let d as Double: return Int(exactly: d)
        case let n as NSNumber:
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return nil }
            return n.intValue
        default:
            return nil
        }
    }

    private static func parseAnnotationStyle(_ raw: String) -> AnnotationStyle {
        if let direct = AnnotationStyle(rawValue: raw) {
            return direct
        }
        switch raw {
        case "rect", "rectangle": return .box
        case "oval": return .ellipse
        case "pen", "polyline", "path": return .stroke
        case "highlighter": return .marker
        case "badge": return .step
        case "answer", "note", "bubble": return .card
        default: return .callout
        }
    }

    private static func parseAnnotationColor(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        if trimmed.hasPrefix("#") && (trimmed.count == 7 || trimmed.count == 9) {
            return trimmed.uppercased()
        }
        switch trimmed.lowercased() {
        case "gold", "amber", "yellow": return "#F5B82E"
        case "green", "emerald", "mint": return "#10D97B"
        case "red", "crimson", "warning": return "#FF4D5A"
        case "cyan", "aqua": return "#3CE5FF"
        case "blue", "sky": return "#38BDF8"
        case "orange": return "#F97316"
        case "purple", "violet": return "#A855F7"
        case "pink": return "#EC4899"
        case "white": return "#F8FAFC"
        default: return nil
        }
    }

    private static func parsePointsArray(_ raw: Any?) throws -> [PointSpec]? {
        guard let list = raw as? [Any], !list.isEmpty else { return nil }
        var out: [PointSpec] = []
        out.reserveCapacity(list.count)
        for item in list.prefix(48) {
            if let pair = item as? [Any], case let .point(pt) = try parseCoordinateArray(pair, unit: .auto) {
                out.append(pt)
            } else if let dict = item as? [String: Any], case let .point(pt) = try parseFlatPoint(dict, fallbackUnit: .auto) {
                out.append(pt)
            } else {
                throw ActionParseError.invalidTarget("Each entry in points must be [x, y] or {x, y}.")
            }
        }
        return out.isEmpty ? nil : out
    }
}
