import Foundation
import ZeusCore

/// Pure parser for Freefall-style single-line desktop commands streamed by a model.
///
/// The grammar is deliberately strict: a line either matches a command exactly or yields `nil`,
/// so conversational prose and half-received lines never turn into desktop input.
public enum StreamCommandParser {
    public static let answerCardPoint = PointSpec(x: 500, y: 260, unit: .grid1000)

    /// `mac create_event {"title":"Dentist","start":"2027-01-12T15:00"}`
    private static func nativeAction(_ line: String) -> DesktopAction? {
        guard let match = line.trimmingCharacters(in: .whitespaces).wholeMatch(of: #/mac\s+([a-z_]+)\s*(\{.*\})?/#),
              let fields = try? JSONSerialization.jsonObject(with: Data((match.2 ?? "{}").utf8)) as? [String: Any] else { return nil }
        return (try? NativeCommand(arguments: fields.merging(["operation": String(match.1)]) { $1 })).map { .mac($0) }
    }

    public static func parse(line: String) -> DesktopAction? {
        if let native = nativeAction(line) { return native }
        guard let command = Command(line: line), let args = Arguments(command.rest) else { return nil }

        if let ink = inkAction(verb: command.verb, rest: command.rest) {
            return .ink(command: ink)
        }

        switch command.verb {
        case "click", "double", "right":
            return pointerAction(verb: command.verb, args: args)
        case "double-click":
            return pointerAction(verb: "double", args: args)
        case "right-click":
            return pointerAction(verb: "right", args: args)
        case "move":
            if let semantic = extractAtQuotedTarget(from: command.rest), semantic.remainder.isEmpty {
                return .move(target: .query(semantic.query))
            }
            // Skydive: `move X,Y [SPEED]` — SPEED is an optional preset or points/second value.
            guard args.isUnquoted, (2...3).contains(args.head.count),
                  let values = coordinates(Array(args.head.prefix(2)), count: 2) else { return nil }
            if args.head.count == 3 {
                let speed = args.head[2].lowercased()
                let presets: Set<String> = ["deliberate", "balanced", "fast", "slow", "normal", "instant"]
                guard presets.contains(speed) || (Double(speed).map { $0.isFinite && $0 > 0 } ?? false) else { return nil }
            }
            return .move(target: point(values[0], values[1]))
        case "drag":
            guard args.isUnquoted, let values = coordinates(args.head, count: 4) else { return nil }
            return .drag(from: point(values[0], values[1]), to: point(values[2], values[3]))
        case "draw_path":
            return drawPathAction(args)
        case "draw_circle":
            return drawCircleAction(args)
        case "draw_arc":
            return drawArcAction(args)
        case "hold", "release":
            return mouseButtonAction(verb: command.verb, args: args)
        case "scroll":
            return scrollAction(args)
        case "confirm":
            return confirmAction(args)
        case "type":
            return typeAction(args)
        case "press", "hotkey":
            return args.isUnquoted ? hotkeyAction(command.rest) : nil
        case "open", "launch":
            return openAction(args)
        case "menu":
            guard args.head.isEmpty, let path = args.text, !path.isEmpty else { return nil }
            return .menu(path: path)
        case "page":
            guard args.head.count >= 2, args.tail.isEmpty else { return nil }
            // on, off and numbers may stand without quotes.
            guard args.head.count == 2 || (args.head.count == 3 && args.text == nil) else { return nil }
            return PageCommand(operation: args.head[0], target: args.head[1], value: args.text ?? (args.head.count == 3 ? args.head[2] : nil)).map { .page($0) }
        case "orchestrate":
            guard let kind = args.head.first, args.head.count == 1, let target = args.text, !target.isEmpty else { return nil }
            return OrchestrateCommand(kind: kind, target: target).map { .orchestrate($0) }
        case "spotlight":
            return spotlightAction(args)
        case "paste":
            return pasteAction(args)
        case "space_left", "spaceleft":
            return command.rest.isEmpty ? .hotkey(keys: ["ctrl", "left"]) : nil
        case "space_right", "spaceright":
            return command.rest.isEmpty ? .hotkey(keys: ["ctrl", "right"]) : nil
        case "screenshot":
            return command.rest.isEmpty ? .inspect(reason: "screenshot") : nil
        case "hangup":
            return command.rest.isEmpty ? .hangup : nil
        case "glide", "glide_scroll":
            let parts = args.head.map { $0.lowercased() }
            guard args.isUnquoted else { return nil }
            if parts == ["stop"] { return .glideScroll(direction: "down", speed: "stop") }
            let dir = parts.first.flatMap { $0 == "up" || $0 == "down" ? $0 : nil } ?? "down"
            let speedCandidate = parts.count >= 2 ? parts[1] : (parts.first == "slow" || parts.first == "medium" || parts.first == "fast" ? parts[0] : "slow")
            guard ["slow", "medium", "fast", "stop"].contains(speedCandidate) else { return nil }
            return .glideScroll(direction: dir, speed: speedCandidate)
        case "notifications", "notification_center", "open_notification_center":
            return command.rest.isEmpty ? .openNotificationCenter : nil
        case "wait", "sleep":
            return waitAction(args)
        case "zoom":
            return zoomAction(args)
        case "circle", "ellipse", "box", "arrow", "line", "step", "label", "text", "card", "answer", "stroke", "pen", "marker":
            return annotationAction(verb: command.verb, rawRest: command.rest, args: args)
        case "erase":
            let cleaned = command.rest.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if cleaned == "all" { return .clearAnnotations }
            let id = command.rest.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "@\"'"))
            return id.isEmpty ? nil : .eraseAnnotation(id: id)
        case "clear":
            return command.rest.isEmpty ? .clearAnnotations : nil
        case "say", "ask", "done":
            return speechAction(verb: command.verb, args: args)
        default:
            return nil
        }
    }

    /// `type #12 "Ana"` is a click on the field and the text; every other line is one action.
    static func parseAll(line: String) -> [DesktopAction] {
        if let action = parse(line: line) { return [action] }
        guard let command = Command(line: line), command.verb == "type",
              let parts = command.rest.wholeMatch(of: #/(#\d+|@"[^"]+")\s+(".*)/#),
              let click = parse(line: "click \(parts.1)"), let text = parse(line: "type \(parts.2)") else { return [] }
        return [click, text]
    }

    /// True when a line names a desktop-input verb but cannot be parsed. Later commands in the
    /// same batch usually depend on it, so the caller must stop executing the batch.
    public static func isMalformedCommand(line: String) -> Bool {
        guard let command = Command(line: line), inputVerbs.contains(command.verb) else { return false }
        return parseAll(line: line).isEmpty
    }

    // MARK: - Line Structure

    private static let inputVerbs: Set<String> = [
        "click", "double", "double-click", "right", "right-click", "move", "drag", "draw_path", "draw_circle", "draw_arc",
        "hold", "release", "scroll", "type", "press", "hotkey", "open", "launch", "menu", "page", "orchestrate", "spotlight",
        "paste", "space_left", "spaceleft", "space_right", "spaceright", "screenshot", "confirm",
        "hangup", "glide", "glide_scroll", "notifications", "notification_center", "open_notification_center", "wait", "sleep", "zoom", "ink", "pen1", "pen2", "pen3", "pen4", "pen5", "pen6",
        "pen7", "eraser", "bg", "selection", "up", "text1",
    ]

    private static func inkAction(verb: String, rest: String) -> InkCommand? {
        switch verb {
        case "ink":
            return InkDSLParser.parse(line: rest)
        case "pen1", "pen2", "pen3", "pen4", "pen5", "pen6", "pen7", "eraser", "bg", "selection", "up", "text1":
            return InkDSLParser.parse(line: rest.isEmpty ? verb : verb + " " + rest)
        default:
            return nil
        }
    }

    private struct Command {
        let verb: String
        let rest: String

        init?(line: String) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            let end = trimmed.firstIndex(where: \.isWhitespace) ?? trimmed.endIndex
            verb = trimmed[..<end].lowercased()
            rest = trimmed[end...].trimmingCharacters(in: .whitespaces)
        }
    }

    /// `head` tokens, an optional quoted string (first quote to last quote), then `tail` tokens.
    private struct Arguments {
        let rawRest: String
        let head: [String]
        let text: String?
        let tail: [String]

        var isUnquoted: Bool { text == nil }

        init?(_ rest: String) {
            self.rawRest = rest
            guard let open = rest.firstIndex(of: "\"") else {
                head = Self.tokens(rest[...])
                text = nil
                tail = []
                return
            }
            guard let close = rest.lastIndex(of: "\""), close > open else { return nil }
            let inner = rest[rest.index(after: open)..<close]
            let trailingBackslashes = inner.reversed().prefix(while: { $0 == "\\" }).count
            guard trailingBackslashes.isMultiple(of: 2) else { return nil }
            head = Self.tokens(rest[..<open])
            text = Self.unescape(inner)
            tail = Self.tokens(rest[rest.index(after: close)...])
        }

        static func tokens(_ value: Substring) -> [String] {
            value.split(whereSeparator: { $0.isWhitespace || $0 == "," }).map(String.init)
        }

        private static func unescape(_ value: Substring) -> String {
            var output = ""
            var escaping = false
            for character in value {
                if escaping {
                    switch character {
                    case "n": output.append("\n")
                    case "t": output.append("\t")
                    case "\"", "\\": output.append(character)
                    default: output.append("\\"); output.append(character)
                    }
                    escaping = false
                } else if character == "\\" {
                    escaping = true
                } else {
                    output.append(character)
                }
            }
            if escaping { output.append("\\") }
            return output
        }
    }

    // MARK: - Values

    private static func numbers(_ tokens: [String]) -> [Double]? {
        let values = tokens.compactMap(Double.init).filter(\.isFinite)
        return values.count == tokens.count ? values : nil
    }

    private static func coordinates(_ tokens: [String], count: Int) -> [Double]? {
        guard tokens.count == count, let values = numbers(tokens),
              values.allSatisfy({ (0...1000).contains($0) }) else { return nil }
        return values
    }

    private static func point(_ x: Double, _ y: Double) -> ActionTarget {
        .point(PointSpec(x: x, y: y, unit: .grid1000))
    }

    // MARK: - Pointer

    private static func pointerAction(verb: String, args: Arguments) -> DesktopAction? {
        let target: ActionTarget
        let modifiers: [String]

        if let semantic = extractAtQuotedTarget(from: args.rawRest) {
            target = .query(semantic.query)
            modifiers = Arguments.tokens(semantic.remainder[...])
        } else if let label = args.text, !args.head.isEmpty {
            // `click 458 656 "Save"`: a place, and what is there.
            guard let values = coordinates(args.head, count: 2) else { return nil }
            target = point(values[0], values[1]).named(label)
            modifiers = args.tail
        } else if let label = args.text {
            let query = label.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty else { return nil }
            target = .query(query)
            modifiers = args.tail
        } else if let first = args.head.first, first.hasPrefix("#") {
            guard let id = Int(first.dropFirst()), id > 0 else { return nil }
            target = .elementID(id)
            modifiers = Array(args.head.dropFirst())
        } else {
            guard let values = coordinates(Array(args.head.prefix(2)), count: 2) else { return nil }
            target = point(values[0], values[1])
            modifiers = Array(args.head.dropFirst(2))
        }

        var button = MouseButton.left
        var clicks = 1
        for modifier in modifiers.map({ $0.lowercased() }) {
            switch modifier {
            case "left": button = .left
            case "right": button = .right
            case "x2": clicks = 2
            case "x3": clicks = 3
            default: return nil
            }
        }

        switch verb {
        case "double": return modifiers.isEmpty ? .doubleClick(target: target) : nil
        case "right": return modifiers.isEmpty ? .rightClick(target: target) : nil
        default: return .click(target: target, button: button, clicks: clicks)
        }
    }

    private static func mouseButtonAction(verb: String, args: Arguments) -> DesktopAction? {
        if verb == "release", args.isUnquoted, args.head.isEmpty {
            return .releaseAll
        }
        if verb == "release", args.isUnquoted, args.head.map({ $0.lowercased() }) == ["keys"] {
            return .releaseAll
        }
        let words = args.head.map { $0.lowercased() }
        guard args.isUnquoted, words.first == "mouse", words.count <= 2,
              let button = MouseButton(rawValue: words.count == 2 ? words[1] : "left") else { return nil }
        return verb == "hold" ? .holdMouse(button: button) : .releaseMouse(button: button)
    }

    private static func drawPathAction(_ args: Arguments) -> DesktopAction? {
        guard args.isUnquoted,
              args.head.count >= 4,
              args.head.count <= 80,
              args.head.count.isMultiple(of: 2),
              let values = coordinates(args.head, count: args.head.count) else { return nil }
        var pts: [PointSpec] = []
        pts.reserveCapacity(values.count / 2)
        for idx in stride(from: 0, to: values.count, by: 2) {
            pts.append(PointSpec(x: values[idx], y: values[idx + 1], unit: .grid1000))
        }
        return .drawPath(points: pts)
    }

    private static func drawCircleAction(_ args: Arguments) -> DesktopAction? {
        guard args.isUnquoted, args.head.count == 3,
              let center = coordinates(Array(args.head.prefix(2)), count: 2),
              let radius = numbers([args.head[2]])?.first,
              radius >= 1, radius <= 450 else { return nil }
        return .drawArc(
            center: PointSpec(x: center[0], y: center[1], unit: .grid1000),
            radius: radius,
            startDeg: 0,
            endDeg: 360
        )
    }

    private static func drawArcAction(_ args: Arguments) -> DesktopAction? {
        guard args.isUnquoted, args.head.count == 5,
              let center = coordinates(Array(args.head.prefix(2)), count: 2),
              let rest = numbers(Array(args.head.dropFirst(2))),
              rest[0] >= 1, rest[0] <= 450 else { return nil }
        return .drawArc(
            center: PointSpec(x: center[0], y: center[1], unit: .grid1000),
            radius: rest[0],
            startDeg: rest[1],
            endDeg: rest[2]
        )
    }

    private static func scrollAction(_ args: Arguments) -> DesktopAction? {
        // Skydive: `scroll DY` or `scroll DY,DX` with integer pixels.
        if args.isUnquoted, args.rawRest.contains(",") {
            let commaTokens = args.rawRest.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            if commaTokens.count == 2, let values = numbers(commaTokens), values.allSatisfy({ abs($0) <= 5_000 }) {
                return .scroll(target: nil, deltaX: values[1], deltaY: values[0])
            }
        }
        if let semantic = extractAtQuotedTarget(from: args.rawRest) {
            let tailTokens = Arguments.tokens(semantic.remainder[...])
            guard let values = numbers(tailTokens), values.count == 2,
                  values.allSatisfy({ abs($0) <= 5_000 }) else { return nil }
            return .scroll(target: .query(semantic.query), deltaX: values[0], deltaY: values[1])
        }
        guard args.isUnquoted, let values = numbers(args.head),
              values.allSatisfy({ abs($0) <= 5_000 }) else { return nil }
        switch values.count {
        case 1:
            return .scroll(target: nil, deltaX: 0, deltaY: values[0])
        case 2:
            return .scroll(target: nil, deltaX: values[0], deltaY: values[1])
        case 4:
            guard let origin = coordinates(Array(args.head.prefix(2)), count: 2) else { return nil }
            return .scroll(target: point(origin[0], origin[1]), deltaX: values[2], deltaY: values[3])
        default:
            return nil
        }
    }

    // MARK: - Keyboard, Navigation & Timing

    private static func typeAction(_ args: Arguments) -> DesktopAction? {
        guard args.head.isEmpty, let text = args.text, !text.isEmpty else { return nil }
        let flags = args.tail.map { $0.lowercased() }
        guard flags.isEmpty
                || flags == ["+enter"]
                || flags == ["+", "enter"]
                || flags == ["+return"]
                || flags == ["+", "return"] else { return nil }
        return .typeText(text: text, submit: !flags.isEmpty)
    }

    private static let modifierAliases: [String: String] = [
        "cmd": "cmd", "command": "cmd", "meta": "cmd", "super": "cmd", "⌘": "cmd",
        "ctrl": "ctrl", "control": "ctrl", "⌃": "ctrl",
        "opt": "opt", "option": "opt", "alt": "opt", "⌥": "opt",
        "shift": "shift", "⇧": "shift",
        "fn": "fn",
    ]

    /// `SafetyGate` matches destructive chords literally, so modifiers are emitted in this order.
    private static let modifierOrder = ["cmd", "ctrl", "opt", "shift", "fn"]

    private static let keyNames: Set<String> = Set(
        "abcdefghijklmnopqrstuvwxyz0123456789=-[]';\\,/.`".map(String.init) + [
            "enter", "return", "tab", "space", "backspace", "delete", "esc", "escape",
            "left", "right", "up", "down", "home", "end", "pageup", "pagedown",
            "f1", "f2", "f3", "f4", "f5", "f6", "f7", "f8", "f9", "f10", "f11", "f12",
        ]
    )

    private static func hotkeyAction(_ rest: String) -> DesktopAction? {
        let parts = rest.lowercased()
            .split(separator: "+", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard let key = parts.last, keyNames.contains(key) else { return nil }
        let modifiers = parts.dropLast().compactMap { modifierAliases[$0] }
        guard modifiers.count == parts.count - 1 else { return nil }
        return .hotkey(keys: modifierOrder.filter(modifiers.contains) + [key])
    }

    private static func openAction(_ args: Arguments) -> DesktopAction? {
        let head = args.head.map { $0.lowercased() }
        guard head.isEmpty || head == ["app"] || head == ["url"],
              args.tail.isEmpty,
              let value = args.text?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else { return nil }
        let lower = value.lowercased()
        if lower.hasPrefix("https://") || lower.hasPrefix("http://") {
            guard head != ["app"], URL(string: value)?.host != nil else { return nil }
            return .openURL(url: value)
        }
        guard head != ["url"], !value.contains(":"), !value.contains("/"), !value.contains("\\") else { return nil }
        return .openApp(name: value)
    }

    private static func waitAction(_ args: Arguments) -> DesktopAction? {
        guard args.isUnquoted, args.head.count == 1 else { return nil }
        let raw = args.head[0].lowercased()
        let seconds: Double
        if raw.hasSuffix("ms") {
            guard let ms = Double(raw.dropLast(2)), ms.isFinite, ms >= 0 else { return nil }
            seconds = ms / 1000.0
        } else if raw.hasSuffix("s") {
            guard let s = Double(raw.dropLast(1)), s.isFinite, s >= 0 else { return nil }
            seconds = s
        } else {
            guard let milliseconds = numbers(args.head)?.first, milliseconds >= 0 else { return nil }
            seconds = milliseconds / 1000.0
        }
        return .wait(seconds: min(30.0, max(0.1, seconds)))
    }

    private static func confirmAction(_ args: Arguments) -> DesktopAction? {
        guard args.isUnquoted, args.text == nil, args.head.count == 1 || args.head.count == 3,
              let ms = numbers([args.head[0]])?.first, ms >= 100, ms <= 30_000 else { return nil }
        var target: ActionTarget?
        if args.head.count == 3 {
            guard let values = coordinates(Array(args.head.dropFirst()), count: 2) else { return nil }
            target = point(values[0], values[1])
        }
        return .confirmPause(target: target, milliseconds: Int(ms.rounded()))
    }

    private static func spotlightAction(_ args: Arguments) -> DesktopAction? {
        let query: String
        if let text = args.text {
            guard args.head.isEmpty, args.tail.isEmpty else { return nil }
            query = text
        } else {
            query = args.rawRest
        }
        let cleaned = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, cleaned.count <= 400 else { return nil }
        return .spotlight(query: cleaned)
    }

    private static func pasteAction(_ args: Arguments) -> DesktopAction? {
        let text: String
        if let quoted = args.text {
            guard args.head.isEmpty, args.tail.isEmpty else { return nil }
            text = quoted
        } else {
            text = args.rawRest
        }
        guard !text.isEmpty, text.count <= 20_000 else { return nil }
        return .paste(text: text)
    }

    private static func zoomAction(_ args: Arguments) -> DesktopAction? {
        guard args.tail.isEmpty, let values = coordinates(args.head, count: 4),
              values[2] > values[0], values[3] > values[1] else { return nil }
        let box = Box2D(ymin: values[1], xmin: values[0], ymax: values[3], xmax: values[2], unit: .grid1000)
        return .zoomInspect(box: box, reason: args.text ?? "Inspecting zoomed detail")
    }

    // MARK: - Annotations & Speech

    private static func extractAtQuotedTarget(from rawRest: String) -> (query: String, remainder: String)? {
        let trimmed = rawRest.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("@\"") else { return nil }
        let start = trimmed.index(trimmed.startIndex, offsetBy: 2)
        var idx = start
        var escaped = false
        var query = ""
        while idx < trimmed.endIndex {
            let ch = trimmed[idx]
            if escaped {
                query.append(ch)
                escaped = false
            } else if ch == "\\" {
                escaped = true
            } else if ch == "\"" {
                let cleaned = query.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cleaned.isEmpty else { return nil }
                let after = trimmed[trimmed.index(after: idx)...].trimmingCharacters(in: .whitespaces)
                return (cleaned, after)
            } else {
                query.append(ch)
            }
            idx = trimmed.index(after: idx)
        }
        return nil
    }

    private static func parseAnnotationOptions(
        from tokens: [String],
        allowNonOptionRemainder: Bool = true
    ) -> (remainder: [String], colorHex: String?, options: AnnotationOptions)? {
        var remainder: [String] = []
        var colorHex: String?
        var opts = AnnotationOptions()

        for tok in tokens {
            let lower = tok.lowercased()
            if lower == "keep" {
                opts.keep = true
            } else if lower == "straight" {
                opts.straight = true
            } else if lower.hasPrefix("@"), tok.count > 1 {
                opts.annotationID = String(tok.dropFirst())
            } else if lower.hasPrefix("id="), tok.count > 3 {
                opts.annotationID = String(tok.dropFirst(3))
            } else if lower.hasPrefix("color="), let hex = parseColorToken(String(tok.dropFirst(6))) {
                colorHex = hex
            } else if lower.hasPrefix("icon="), tok.count > 5 {
                opts.iconName = String(tok.dropFirst(5))
            } else if lower.hasPrefix("width="), let w = Double(tok.dropFirst(6)), (1...24).contains(w) {
                opts.lineWidth = w
            } else if let bareColor = parseColorToken(tok) {
                colorHex = bareColor
            } else if allowNonOptionRemainder {
                remainder.append(tok)
            } else {
                return nil
            }
        }
        let hasAny = opts.annotationID != nil || opts.keep || opts.iconName != nil || opts.lineWidth != nil || opts.straight
        return (remainder, colorHex, hasAny ? opts : AnnotationOptions())
    }

    private static func parseColorToken(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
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

    private static func annotationAction(verb: String, rawRest: String, args originalArgs: Arguments) -> DesktopAction? {
        var workingRest = rawRest
        var elementOrSemanticTarget: ActionTarget?
        if let semantic = extractAtQuotedTarget(from: rawRest) {
            elementOrSemanticTarget = .query(semantic.query)
            workingRest = semantic.remainder
        }

        guard let args = Arguments(workingRest),
              let tailParsed = parseAnnotationOptions(from: args.tail, allowNonOptionRemainder: false) else {
            return nil
        }
        let colorHex = tailParsed.colorHex
        let options = (tailParsed.options == AnnotationOptions()) ? nil : tailParsed.options

        var headTokens = args.head
        if elementOrSemanticTarget == nil, let first = headTokens.first, first.hasPrefix("#"),
           let elemID = Int(first.dropFirst()), elemID > 0 {
            elementOrSemanticTarget = .elementID(elemID)
            headTokens.removeFirst()
        }

        guard let headParsed = parseAnnotationOptions(from: headTokens, allowNonOptionRemainder: true) else {
            return nil
        }
        let geomTokens = headParsed.remainder
        let mergedColor = colorHex ?? headParsed.colorHex
        let mergedOptions: AnnotationOptions? = {
            var m = options ?? AnnotationOptions()
            if m.annotationID == nil { m.annotationID = headParsed.options.annotationID }
            if !m.keep { m.keep = headParsed.options.keep }
            if m.iconName == nil { m.iconName = headParsed.options.iconName }
            if m.lineWidth == nil { m.lineWidth = headParsed.options.lineWidth }
            if !m.straight { m.straight = headParsed.options.straight }
            return m == AnnotationOptions() ? nil : m
        }()

        let label = args.text ?? ""

        switch verb {
        case "answer":
            guard !label.isEmpty else { return nil }
            if let explicit = elementOrSemanticTarget {
                return annotation(explicit, style: .card, label: label, colorHex: mergedColor, options: mergedOptions)
            }
            if let values = coordinates(geomTokens, count: 2) {
                return annotation(point(values[0], values[1]), style: .card, label: label, colorHex: mergedColor, options: mergedOptions)
            }
            guard geomTokens.isEmpty else { return nil }
            return annotation(.point(answerCardPoint), style: .card, label: label, colorHex: mergedColor, options: mergedOptions)

        case "card", "label", "text":
            guard !label.isEmpty else { return nil }
            let style: AnnotationStyle = verb == "card" ? .card : (verb == "label" ? .label : .text)
            if let explicit = elementOrSemanticTarget, geomTokens.isEmpty {
                return annotation(explicit, style: style, label: label, colorHex: mergedColor, options: mergedOptions)
            }
            guard let values = coordinates(geomTokens, count: 2) else { return nil }
            return annotation(point(values[0], values[1]), style: style, label: label, colorHex: mergedColor, options: mergedOptions)

        case "circle":
            if let explicit = elementOrSemanticTarget {
                if geomTokens.isEmpty {
                    return annotation(explicit, style: .circle, label: label, colorHex: mergedColor, options: mergedOptions)
                }
                if geomTokens.count == 1, let r = numbers(geomTokens)?.first, r > 0 {
                    return annotation(explicit, style: .circle, label: label, colorHex: mergedColor, options: mergedOptions)
                }
                return nil
            }
            if let values = coordinates(geomTokens, count: 3), values[2] > 0 {
                let r = values[2]
                let box = Box2D(
                    ymin: max(0, values[1] - r),
                    xmin: max(0, values[0] - r),
                    ymax: min(1000, values[1] + r),
                    xmax: min(1000, values[0] + r),
                    unit: .grid1000
                )
                return annotation(.box(box), style: .circle, label: label, colorHex: mergedColor, options: mergedOptions)
            }
            guard let values = coordinates(geomTokens, count: 2) else { return nil }
            return annotation(point(values[0], values[1]), style: .circle, label: label, colorHex: mergedColor, options: mergedOptions)

        case "box", "ellipse":
            let style: AnnotationStyle = verb == "ellipse" ? .ellipse : .box
            if let explicit = elementOrSemanticTarget, geomTokens.isEmpty {
                return annotation(explicit, style: style, label: label, colorHex: mergedColor, options: mergedOptions)
            }
            guard let values = coordinates(geomTokens, count: 4) else { return nil }
            let box = Box2D(
                ymin: values[1],
                xmin: values[0],
                ymax: min(1000, values[1] + values[3]),
                xmax: min(1000, values[0] + values[2]),
                unit: .grid1000
            )
            return annotation(.box(box), style: style, label: label, colorHex: mergedColor, options: mergedOptions)

        case "stroke":
            guard geomTokens.count >= 4, geomTokens.count.isMultiple(of: 2), geomTokens.count <= 96,
                  let values = coordinates(geomTokens, count: geomTokens.count) else { return nil }
            var pts: [PointSpec] = []
            for idx in stride(from: 0, to: values.count, by: 2) {
                pts.append(PointSpec(x: values[idx], y: values[idx + 1], unit: .grid1000))
            }
            return annotation(.point(pts[0]), style: .stroke, label: label, colorHex: mergedColor, points: pts, options: mergedOptions)

        case "pen", "marker":
            let style: AnnotationStyle = verb == "marker" ? .marker : .pen
            guard geomTokens.count >= 4, geomTokens.count.isMultiple(of: 2), geomTokens.count <= 130,
                  let origin = coordinates(Array(geomTokens.prefix(2)), count: 2),
                  let deltas = numbers(Array(geomTokens.dropFirst(2))) else { return nil }
            var pts: [PointSpec] = [PointSpec(x: origin[0], y: origin[1], unit: .grid1000)]
            var curX = origin[0]
            var curY = origin[1]
            for idx in stride(from: 0, to: deltas.count, by: 2) {
                curX = min(1000, max(0, curX + deltas[idx]))
                curY = min(1000, max(0, curY + deltas[idx + 1]))
                pts.append(PointSpec(x: curX, y: curY, unit: .grid1000))
            }
            return annotation(.point(pts[0]), style: style, label: label, colorHex: mergedColor, points: pts, options: mergedOptions)

        case "arrow", "line":
            let style: AnnotationStyle = verb == "arrow" ? .arrow : .line
            if let explicit = elementOrSemanticTarget {
                if let values = coordinates(geomTokens, count: 2) {
                    return annotation(point(values[0], values[1]), style: style, label: label, to: explicit, colorHex: mergedColor, options: mergedOptions)
                }
                if geomTokens.isEmpty && verb == "arrow" {
                    return annotation(explicit, style: style, label: label, colorHex: mergedColor, options: mergedOptions)
                }
                return nil
            }
            if verb == "arrow", let values = coordinates(geomTokens, count: 2) {
                return annotation(point(values[0], values[1]), style: style, label: label, colorHex: mergedColor, options: mergedOptions)
            }
            guard let values = coordinates(geomTokens, count: 4) else { return nil }
            return annotation(
                point(values[0], values[1]),
                style: style,
                label: label,
                to: point(values[2], values[3]),
                colorHex: mergedColor,
                options: mergedOptions
            )

        case "step":
            guard let first = geomTokens.first, let number = Int(first), (1...99).contains(number) else { return nil }
            let restCoords = Array(geomTokens.dropFirst())
            if let explicit = elementOrSemanticTarget, restCoords.isEmpty {
                return annotation(explicit, style: .step, label: label, colorHex: mergedColor, stepNumber: number, options: mergedOptions)
            }
            guard let values = coordinates(restCoords, count: 2) else { return nil }
            return annotation(point(values[0], values[1]), style: .step, label: label, colorHex: mergedColor, stepNumber: number, options: mergedOptions)

        default:
            return nil
        }
    }

    private static func annotation(
        _ target: ActionTarget,
        style: AnnotationStyle,
        label: String,
        to end: ActionTarget? = nil,
        colorHex: String? = nil,
        stepNumber: Int? = nil,
        points: [PointSpec]? = nil,
        options: AnnotationOptions? = nil
    ) -> DesktopAction {
        .annotate(
            target: target,
            style: style,
            label: label,
            durationSeconds: nil,
            toTarget: end,
            colorHex: colorHex,
            stepNumber: stepNumber,
            points: points,
            options: options
        )
    }

    private static func speechAction(verb: String, args: Arguments) -> DesktopAction? {
        if verb == "done", args.isUnquoted, args.head.isEmpty {
            return .done(summary: "Task completed.")
        }
        guard args.head.isEmpty, args.tail.isEmpty,
              let text = args.text?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else { return nil }
        switch verb {
        case "say": return .say(text: text)
        case "ask": return .askUser(question: text)
        default: return .done(summary: text)
        }
    }
}

/// Stateful splitter for raw model text deltas. Returns each complete line as soon as its newline
/// arrives, trimmed, with code fences and `<think>` reasoning removed.
public struct LineStreamAccumulator: Sendable {
    private var buffer = ""
    private var isInsideReasoning = false

    public init() {}

    public mutating func ingest(_ delta: String) -> [String] {
        buffer += delta
        // Split on the unicode scalar because "\r\n" is a single Swift `Character`.
        var pieces = buffer.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false)
        let remainder = pieces.popLast().map { String(String.UnicodeScalarView($0)) } ?? ""
        buffer = remainder
        return pieces.compactMap { clean(String(String.UnicodeScalarView($0))) }
    }

    /// Releases the unterminated last line. Call only after the model finished normally:
    /// a truncated `click 500 30` would otherwise look like a valid command.
    public mutating func finish() -> [String] {
        let tail = buffer
        buffer = ""
        return clean(tail).map { [$0] } ?? []
    }

    private mutating func clean(_ raw: String) -> String? {
        var line = raw.trimmingCharacters(in: .whitespacesAndNewlines)

        if isInsideReasoning {
            guard let end = line.range(of: "</think>") else { return nil }
            isInsideReasoning = false
            line = String(line[end.upperBound...]).trimmingCharacters(in: .whitespaces)
        }
        if line.hasPrefix("<think>") {
            guard let end = line.range(of: "</think>") else {
                isInsideReasoning = true
                return nil
            }
            line = String(line[end.upperBound...]).trimmingCharacters(in: .whitespaces)
        }

        guard !line.hasPrefix("```") else { return nil }
        if line.count > 2, line.hasPrefix("`"), line.hasSuffix("`") {
            line = String(line.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
        }
        return line.isEmpty ? nil : line
    }
}

/// Turns text deltas into executable actions, halting at the first terminal or malformed command.
public struct StreamCommandDecoder: Sendable {
    private var lines = LineStreamAccumulator()
    public private(set) var isHalted = false

    public init() {}

    public mutating func ingest(_ delta: String) -> [DesktopAction] {
        guard !isHalted else { return [] }
        return decode(lines.ingest(delta))
    }

    public mutating func finish() -> [DesktopAction] {
        guard !isHalted else { return [] }
        return decode(lines.finish())
    }

    private mutating func decode(_ completeLines: [String]) -> [DesktopAction] {
        var actions: [DesktopAction] = []
        for line in completeLines where !isHalted {
            let parsed = StreamCommandParser.parseAll(line: line)
            guard !parsed.isEmpty else {
                isHalted = StreamCommandParser.isMalformedCommand(line: line)
                continue
            }
            actions += parsed
            switch parsed.last {
            case .done, .askUser: isHalted = true
            default: break
            }
        }
        return actions
    }
}
