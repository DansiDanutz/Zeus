import Foundation
import ZeusCore

/// Pure parser for Freefall-style single-line desktop commands streamed by a model.
///
/// The grammar is deliberately strict: a line either matches a command exactly or yields `nil`,
/// so conversational prose and half-received lines never turn into desktop input.
public enum StreamCommandParser {
    public static let answerCardPoint = PointSpec(x: 500, y: 260, unit: .grid1000)

    public static func parse(line: String) -> DesktopAction? {
        guard let command = Command(line: line), let args = Arguments(command.rest) else { return nil }

        switch command.verb {
        case "click", "double", "right":
            return pointerAction(verb: command.verb, args: args)
        case "move":
            guard args.isUnquoted, let values = coordinates(args.head, count: 2) else { return nil }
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
        case "type":
            return typeAction(args)
        case "press":
            return args.isUnquoted ? hotkeyAction(command.rest) : nil
        case "open":
            return openAction(args)
        case "wait":
            return waitAction(args)
        case "zoom":
            return zoomAction(args)
        case "circle", "box", "arrow", "line", "step", "card", "answer", "stroke":
            return annotationAction(verb: command.verb, args: args)
        case "clear":
            return command.rest.isEmpty ? .clearAnnotations : nil
        case "say", "ask", "done":
            return speechAction(verb: command.verb, args: args)
        default:
            return nil
        }
    }

    /// True when a line names a desktop-input verb but cannot be parsed. Later commands in the
    /// same batch usually depend on it, so the caller must stop executing the batch.
    public static func isMalformedCommand(line: String) -> Bool {
        guard let command = Command(line: line), inputVerbs.contains(command.verb) else { return false }
        return parse(line: line) == nil
    }

    // MARK: - Line Structure

    private static let inputVerbs: Set<String> = [
        "click", "double", "right", "move", "drag", "draw_path", "draw_circle", "draw_arc",
        "hold", "release", "scroll", "type", "press", "open", "wait", "zoom",
    ]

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
        let head: [String]
        let text: String?
        let tail: [String]

        var isUnquoted: Bool { text == nil }

        init?(_ rest: String) {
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

        private static func tokens(_ value: Substring) -> [String] {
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

        if let label = args.text {
            let query = label.trimmingCharacters(in: .whitespacesAndNewlines)
            guard args.head.isEmpty, !query.isEmpty else { return nil }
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
        guard args.isUnquoted, let values = numbers(args.head),
              values.allSatisfy({ abs($0) <= 5_000 }) else { return nil }
        switch values.count {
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
        guard flags.isEmpty || flags == ["+enter"] else { return nil }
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
        guard args.head.isEmpty, args.tail.isEmpty,
              let value = args.text?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else { return nil }
        let lower = value.lowercased()
        if lower.hasPrefix("https://") || lower.hasPrefix("http://") {
            guard URL(string: value)?.host != nil else { return nil }
            return .openURL(url: value)
        }
        guard !value.contains(":"), !value.contains("/"), !value.contains("\\") else { return nil }
        return .openApp(name: value)
    }

    private static func waitAction(_ args: Arguments) -> DesktopAction? {
        guard args.isUnquoted, args.head.count == 1,
              let milliseconds = numbers(args.head)?.first, milliseconds >= 0 else { return nil }
        return .wait(seconds: min(30.0, max(0.1, milliseconds / 1000.0)))
    }

    private static func zoomAction(_ args: Arguments) -> DesktopAction? {
        guard args.tail.isEmpty, let values = coordinates(args.head, count: 4),
              values[2] > values[0], values[3] > values[1] else { return nil }
        let box = Box2D(ymin: values[1], xmin: values[0], ymax: values[3], xmax: values[2], unit: .grid1000)
        return .zoomInspect(box: box, reason: args.text ?? "Inspecting zoomed detail")
    }

    // MARK: - Annotations & Speech

    private static func annotationAction(verb: String, args: Arguments) -> DesktopAction? {
        guard args.tail.isEmpty else { return nil }
        let label = args.text ?? ""

        switch verb {
        case "answer":
            guard args.head.isEmpty, !label.isEmpty else { return nil }
            return annotation(.point(answerCardPoint), style: .card, label: label)
        case "card":
            guard !label.isEmpty, let values = coordinates(args.head, count: 2) else { return nil }
            return annotation(point(values[0], values[1]), style: .card, label: label)
        case "circle":
            if let values = coordinates(args.head, count: 3), values[2] > 0 {
                let r = values[2]
                let box = Box2D(
                    ymin: max(0, values[1] - r),
                    xmin: max(0, values[0] - r),
                    ymax: min(1000, values[1] + r),
                    xmax: min(1000, values[0] + r),
                    unit: .grid1000
                )
                return annotation(.box(box), style: .circle, label: label)
            }
            guard let values = coordinates(args.head, count: 2) else { return nil }
            return annotation(point(values[0], values[1]), style: .circle, label: label)
        case "stroke":
            guard args.head.count >= 4, args.head.count.isMultiple(of: 2), args.head.count <= 80,
                  let values = coordinates(args.head, count: args.head.count) else { return nil }
            var pts: [PointSpec] = []
            for idx in stride(from: 0, to: values.count, by: 2) {
                pts.append(PointSpec(x: values[idx], y: values[idx + 1], unit: .grid1000))
            }
            return annotation(.point(pts[0]), style: .stroke, label: label, points: pts)
        case "box":
            guard let values = coordinates(args.head, count: 4) else { return nil }
            let box = Box2D(
                ymin: values[1],
                xmin: values[0],
                ymax: min(1000, values[1] + values[3]),
                xmax: min(1000, values[0] + values[2]),
                unit: .grid1000
            )
            return annotation(.box(box), style: .box, label: label)
        case "arrow", "line":
            let style: AnnotationStyle = verb == "arrow" ? .arrow : .line
            if verb == "arrow", let values = coordinates(args.head, count: 2) {
                return annotation(point(values[0], values[1]), style: style, label: label)
            }
            guard let values = coordinates(args.head, count: 4) else { return nil }
            return annotation(
                point(values[0], values[1]),
                style: style,
                label: label,
                to: point(values[2], values[3])
            )
        case "step":
            guard let first = args.head.first, let number = Int(first), number > 0,
                  let values = coordinates(Array(args.head.dropFirst()), count: 2) else { return nil }
            return annotation(point(values[0], values[1]), style: .step, label: label, stepNumber: number)
        default:
            return nil
        }
    }

    private static func annotation(
        _ target: ActionTarget,
        style: AnnotationStyle,
        label: String,
        to end: ActionTarget? = nil,
        stepNumber: Int? = nil,
        points: [PointSpec]? = nil
    ) -> DesktopAction {
        .annotate(
            target: target,
            style: style,
            label: label,
            durationSeconds: nil,
            toTarget: end,
            colorHex: nil,
            stepNumber: stepNumber,
            points: points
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
            guard let action = StreamCommandParser.parse(line: line) else {
                isHalted = StreamCommandParser.isMalformedCommand(line: line)
                continue
            }
            actions.append(action)
            switch action {
            case .done, .askUser: isHalted = true
            default: break
            }
        }
        return actions
    }
}
