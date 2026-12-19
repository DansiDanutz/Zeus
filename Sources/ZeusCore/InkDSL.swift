import Foundation

public struct InkPoint: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

public enum InkPalette {
    /// Skydive's `pen1`…`pen7` presets, mapped to ZEUS's gold/cyan-accented palette.
    public static let penColors: [String] = [
        "#F5B82E", // pen1 gold
        "#FF453A", // pen2 red
        "#0A84FF", // pen3 blue
        "#30D158", // pen4 green
        "#BF5AF2", // pen5 purple
        "#FF9F0A", // pen6 orange
        "#FFFFFF", // pen7 white
    ]

    public static let defaultColorHex = "#F5B82E"
    public static let defaultBackgroundHex = "#00000099"
    public static let defaultPlatterTintHex = "#0B0F1ACC"
    public static let defaultLabelSize: Double = 18
    public static let defaultPlatterRadius: Double = 18
    public static let defaultShapeWidth: Double = 4
    public static let defaultPenWidth: Double = 4.5
    public static let defaultEraserWidth: Double = 18

    /// Skydive label styles mapped to default picture-pixel font sizes.
    public static let labelStyleSizes: [String: Double] = [
        "largetitle": 32,
        "title1": 28,
        "title2": 24,
        "title3": 20,
        "headline": 18,
        "body": 16,
        "callout": 15,
        "subheadline": 14,
        "footnote": 12,
        "caption1": 11,
        "caption2": 10,
    ]

    public static let labelStyles: [String] = [
        "largetitle", "title1", "title2", "title3", "headline", "body",
        "callout", "subheadline", "footnote", "caption1", "caption2",
    ]

    public static func labelFontSize(forStyle style: String) -> Double? {
        labelStyleSizes[style.lowercased()]
    }

    public static func penColor(index: Int) -> String {
        let clamped = min(max(index, 1), penColors.count)
        return penColors[clamped - 1]
    }

    private static let namedColors: [String: String] = [
        "black": "#000000",
        "white": "#FFFFFF",
        "gray": "#8E8E93",
        "grey": "#8E8E93",
        "gold": "#F5B82E",
        "yellow": "#FFD60A",
        "orange": "#FF9F0A",
        "red": "#FF453A",
        "pink": "#FF375F",
        "magenta": "#FF2D92",
        "purple": "#BF5AF2",
        "violet": "#BF5AF2",
        "indigo": "#5E5CE6",
        "blue": "#0A84FF",
        "cyan": "#64D2FF",
        "teal": "#40C8E0",
        "green": "#30D158",
        "mint": "#63E6BE",
        "brown": "#A2845E",
    ]

    /// Resolves a named color, `#RRGGBB`, or `#RRGGBBAA` into an uppercase hex string.
    public static func resolve(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let named = namedColors[trimmed.lowercased()] {
            return named
        }
        guard trimmed.hasPrefix("#") else { return nil }
        let digits = String(trimmed.dropFirst())
        guard digits.count == 6 || digits.count == 8,
              digits.allSatisfy({ $0.isHexDigit }) else {
            return nil
        }
        return "#" + digits.uppercased()
    }
}

public struct InkShapeOptions: Codable, Equatable, Sendable {
    public var colorHex: String?
    public var fillHex: String?
    public var strokeHex: String?
    public var width: Double?
    public var id: String?

    public init(
        colorHex: String? = nil,
        fillHex: String? = nil,
        strokeHex: String? = nil,
        width: Double? = nil,
        id: String? = nil
    ) {
        self.colorHex = colorHex
        self.fillHex = fillHex
        self.strokeHex = strokeHex
        self.width = width
        self.id = id
    }
}

public struct InkLabelOptions: Codable, Equatable, Sendable {
    public var colorHex: String?
    public var style: String?
    public var fontSize: Double?
    public var fontName: String?
    public var emphasized: Bool
    public var id: String?

    public init(
        colorHex: String? = nil,
        style: String? = nil,
        fontSize: Double? = nil,
        fontName: String? = nil,
        emphasized: Bool = false,
        id: String? = nil
    ) {
        self.colorHex = colorHex
        self.style = style
        self.fontSize = fontSize
        self.fontName = fontName
        self.emphasized = emphasized
        self.id = id
    }
}

public enum InkBackgroundCommand: Codable, Equatable, Sendable {
    case on(colorHex: String?, id: String?)
    case off
    case down
    case up
    case move(x: Double, y: Double, speed: String?, id: String?)
}

public enum InkSelectionCommand: Codable, Equatable, Sendable {
    case copy
    case cut
    case paste(x: Double?, y: Double?)
}

public enum InkCommand: Codable, Equatable, Sendable {
    case circle(cx: Double, cy: Double, radius: Double, options: InkShapeOptions)
    case line(x1: Double, y1: Double, x2: Double, y2: Double, options: InkShapeOptions)
    case box(x1: Double, y1: Double, x2: Double, y2: Double, options: InkShapeOptions)
    case polyline(points: [InkPoint], options: InkShapeOptions)
    case arc(cx: Double, cy: Double, radius: Double, startDegrees: Double, endDegrees: Double, options: InkShapeOptions)
    case platter(x1: Double, y1: Double, x2: Double, y2: Double, tintHex: String?, radius: Double?, options: InkShapeOptions)
    case label(x: Double, y: Double, text: String, options: InkLabelOptions)
    case text1(x: Double, y: Double, text: String, colorHex: String?, size: Double?)
    case pen(index: Int, points: [InkPoint]?, id: String?)
    case eraser(points: [InkPoint]?, id: String?)
    case background(InkBackgroundCommand)
    case selection(InkSelectionCommand)
    case up(x: Double?, y: Double?)
    case clear
    case sleep(milliseconds: Int)

    public var summary: String {
        switch self {
        case let .circle(cx, cy, radius, options):
            let id = options.id.map { " @\($0)" } ?? ""
            return String(format: "ink circle (%.0f,%.0f) r%.0f%@", cx, cy, radius, id)
        case let .line(x1, y1, x2, y2, options):
            let id = options.id.map { " @\($0)" } ?? ""
            return String(format: "ink line (%.0f,%.0f)->(%.0f,%.0f)%@", x1, y1, x2, y2, id)
        case let .box(x1, y1, x2, y2, options):
            let id = options.id.map { " @\($0)" } ?? ""
            return String(format: "ink box (%.0f,%.0f)->(%.0f,%.0f)%@", x1, y1, x2, y2, id)
        case let .polyline(points, options):
            let id = options.id.map { " @\($0)" } ?? ""
            return "ink polyline \(points.count) pts\(id)"
        case let .arc(cx, cy, radius, startDegrees, endDegrees, options):
            let id = options.id.map { " @\($0)" } ?? ""
            return String(format: "ink arc (%.0f,%.0f) r%.0f %.0f..%.0f%@", cx, cy, radius, startDegrees, endDegrees, id)
        case let .platter(x1, y1, x2, y2, _, _, options):
            let id = options.id.map { " @\($0)" } ?? ""
            return String(format: "ink platter (%.0f,%.0f)->(%.0f,%.0f)%@", x1, y1, x2, y2, id)
        case let .label(_, _, text, options):
            let clipped = text.count > 60 ? String(text.prefix(60)) + "…" : text
            let id = options.id.map { " @\($0)" } ?? ""
            return "ink label \"\(clipped)\"\(id)"
        case let .text1(_, _, text, _, _):
            let clipped = text.count > 60 ? String(text.prefix(60)) + "…" : text
            return "ink text1 \"\(clipped)\""
        case let .pen(index, points, id):
            var parts = ["ink pen\(index)"]
            if let points, !points.isEmpty { parts.append("\(points.count) pts") }
            if let id { parts.append("@\(id)") }
            return parts.joined(separator: " ")
        case let .eraser(points, id):
            if let id { return "ink eraser @\(id)" }
            if let points, !points.isEmpty { return "ink eraser \(points.count) pts" }
            return "ink eraser"
        case let .background(command):
            switch command {
            case let .on(color, id):
                return "ink bg on" + (color.map { " \($0)" } ?? "") + (id.map { " @\($0)" } ?? "")
            case .off:
                return "ink bg off"
            case .down:
                return "ink bg down"
            case .up:
                return "ink bg up"
            case let .move(x, y, speed, _):
                let sp = speed.map { " @\($0)" } ?? ""
                return String(format: "ink bg move%@ (%.0f,%.0f)", sp, x, y)
            }
        case let .selection(command):
            switch command {
            case .copy: return "ink selection copy"
            case .cut: return "ink selection cut"
            case let .paste(x, y):
                if let x, let y { return String(format: "ink selection paste (%.0f,%.0f)", x, y) }
                return "ink selection paste"
            }
        case .up:
            return "ink up"
        case .clear:
            return "ink clear"
        case let .sleep(milliseconds):
            return "ink sleep \(milliseconds)ms"
        }
    }
}

/// Parser for Skydive's drawing/ink command language.
///
/// Grammar (0..1000 grid coordinates, matching ZEUS click coordinates):
/// - `circle CX,CY,R [COLOR] [fill COLOR] [stroke COLOR] [width N] [id NAME]`
/// - `line X1,Y1,X2,Y2 [COLOR] [stroke COLOR] [width N] [id NAME]`
/// - `box|rect X1,Y1,X2,Y2 [COLOR] [fill COLOR] [stroke COLOR] [width N] [id NAME]`
/// - `label X,Y [COLOR] [style STYLE | size N] [font "NAME"] [emphasized] [id NAME] : TEXT`
/// - `text1 [COLOR] [SIZE] X,Y:TEXT`
/// - `pen`/`pen1`…`pen7` `[id NAME|@ID] [X1 Y1 …]`, `eraser [id NAME|@ID] [X1 Y1 …]`
/// - `bg on [COLOR] [id NAME]`, `bg off|down|up`, `bg move [@SPEED] X,Y [id NAME]`
/// - `selection copy|cut|paste [X,Y]`, `up [X,Y]`, `clear`, `sleep MILLISECONDS`
public enum InkDSLParser {
    public static let maxPointsPerStroke = 512

    public static func parse(line: String) -> InkCommand? {
        let trimmed = stripInkPrefix(line)
        guard !trimmed.isEmpty else { return nil }

        let lower = trimmed.lowercased()
        if lower == "clear" {
            return .clear
        }

        if let firstWord = trimmed.split(whereSeparator: \.isWhitespace).first.map(String.init) {
            let verb = firstWord.lowercased()
            if verb == "label" || verb == "text1" {
                return parseTextVerb(trimmed, verb: verb)
            }
        }

        guard let tokens = tokenize(trimmed), !tokens.isEmpty else { return nil }
        let verb = tokens[0].lowercased()
        let rest = Array(tokens.dropFirst())

        switch verb {
        case "circle":
            return parseCircle(rest)
        case "line":
            return parseLine(rest)
        case "box", "rect":
            return parseBox(rest)
        case "polyline":
            return parsePolyline(rest)
        case "arc":
            return parseArc(rest)
        case "platter":
            return parsePlatter(rest)
        case "bg":
            return parseBackground(rest)
        case "selection":
            return parseSelection(rest)
        case "up":
            return parseUp(rest)
        case "clear":
            return rest.isEmpty ? .clear : nil
        case "sleep":
            guard rest.count == 1, let raw = rest.first, let ms = Int(raw), ms >= 0, ms <= 60_000 else { return nil }
            return .sleep(milliseconds: ms)
        case "eraser":
            guard let parsed = parseStrokeArgs(rest) else { return nil }
            return .eraser(points: parsed.points, id: parsed.id)
        case "pen", "pen1", "pen2", "pen3", "pen4", "pen5", "pen6", "pen7":
            guard let index = penIndex(verb), let parsed = parseStrokeArgs(rest) else { return nil }
            return .pen(index: index, points: parsed.points, id: parsed.id)
        default:
            return nil
        }
    }

    /// Parses a multi-line batch, returning each successfully parsed command paired with its line number.
    public static func parseBatch(_ text: String) -> [(lineNumber: Int, command: InkCommand)] {
        var results: [(Int, InkCommand)] = []
        for (offset, rawLine) in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
            let line = String(rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, !line.hasPrefix("//") else { continue }
            if let command = parse(line: line) {
                results.append((offset + 1, command))
            }
        }
        return results
    }

    public static func normalizeID(_ raw: String) -> String? {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("@") {
            trimmed.removeFirst()
            trimmed = trimmed.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !trimmed.isEmpty, trimmed.count <= 64 else { return nil }
        if trimmed.allSatisfy(\.isNumber) {
            guard let value = Int(trimmed), (1...10_000).contains(value) else { return nil }
            return String(value)
        }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_-."))
        guard trimmed.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
        return trimmed
    }

    // MARK: - Tokenization

    private static func stripInkPrefix(_ line: String) -> String {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > 3 else { return trimmed }
        let prefix = trimmed.prefix(4).lowercased()
        if prefix == "ink " || prefix == "ink\t" {
            return String(trimmed.dropFirst(4)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return trimmed
    }

    /// Splits on whitespace and commas, preserving double-quoted strings as single tokens.
    private static func tokenize(_ text: String) -> [String]? {
        var tokens: [String] = []
        var current = ""
        var inQuote = false
        var escaping = false
        var tokenStarted = false

        func flush() {
            if tokenStarted {
                tokens.append(current)
                current = ""
                tokenStarted = false
            }
        }

        for character in text {
            if inQuote {
                if escaping {
                    switch character {
                    case "n": current.append("\n")
                    case "t": current.append("\t")
                    default: current.append(character)
                    }
                    escaping = false
                } else if character == "\\" {
                    escaping = true
                } else if character == "\"" {
                    inQuote = false
                } else {
                    current.append(character)
                }
                continue
            }
            if character == "\"" {
                inQuote = true
                tokenStarted = true
                continue
            }
            if character == "," || character.isWhitespace {
                flush()
                continue
            }
            current.append(character)
            tokenStarted = true
        }
        if inQuote { return nil }
        flush()
        return tokens
    }

    /// Returns the prefix before the first unquoted colon and the trimmed text after it.
    private static func splitUnquotedColon(_ text: String) -> (prefix: String, text: String)? {
        var inQuote = false
        var escaping = false
        var index = text.startIndex
        while index < text.endIndex {
            let ch = text[index]
            if inQuote {
                if escaping {
                    escaping = false
                } else if ch == "\\" {
                    escaping = true
                } else if ch == "\"" {
                    inQuote = false
                }
            } else if ch == "\"" {
                inQuote = true
            } else if ch == ":" {
                let prefix = String(text[..<index]).trimmingCharacters(in: .whitespacesAndNewlines)
                let suffix = String(text[text.index(after: index)...]).trimmingCharacters(in: .whitespacesAndNewlines)
                return (prefix, suffix)
            }
            index = text.index(after: index)
        }
        return nil
    }

    // MARK: - Shapes

    private static func parseCircle(_ tokens: [String]) -> InkCommand? {
        guard tokens.count >= 3,
              let cx = coordinate(tokens[0]),
              let cy = coordinate(tokens[1]),
              let radius = Double(tokens[2]), radius.isFinite, radius >= 1, radius <= 1_000 else {
            return nil
        }
        let remainder = Array(tokens.dropFirst(3))
        guard let options = parseShapeOptions(remainder, allowBareColor: true, allowWidth: true, allowFillStroke: true) else {
            return nil
        }
        return .circle(cx: cx, cy: cy, radius: radius, options: options)
    }

    private static func parseLine(_ tokens: [String]) -> InkCommand? {
        guard tokens.count >= 4,
              let x1 = coordinate(tokens[0]),
              let y1 = coordinate(tokens[1]),
              let x2 = coordinate(tokens[2]),
              let y2 = coordinate(tokens[3]),
              x1 != x2 || y1 != y2 else { return nil }
        guard let options = parseShapeOptions(Array(tokens.dropFirst(4)), allowBareColor: true, allowWidth: true, allowFillStroke: true) else {
            return nil
        }
        return .line(x1: x1, y1: y1, x2: x2, y2: y2, options: options)
    }

    private static func parseBox(_ tokens: [String]) -> InkCommand? {
        guard tokens.count >= 4,
              let x1 = coordinate(tokens[0]),
              let y1 = coordinate(tokens[1]),
              let x2 = coordinate(tokens[2]),
              let y2 = coordinate(tokens[3]),
              x1 != x2, y1 != y2 else { return nil }
        guard let options = parseShapeOptions(Array(tokens.dropFirst(4)), allowBareColor: true, allowWidth: true, allowFillStroke: true) else {
            return nil
        }
        return .box(x1: x1, y1: y1, x2: x2, y2: y2, options: options)
    }

    private static func parsePolyline(_ tokens: [String]) -> InkCommand? {
        var points: [InkPoint] = []
        var idx = 0
        while idx + 1 < tokens.count,
              let x = coordinate(tokens[idx]),
              let y = coordinate(tokens[idx + 1]) {
            points.append(InkPoint(x: x, y: y))
            idx += 2
        }
        guard points.count >= 2, points.count <= maxPointsPerStroke else { return nil }
        let distinct = points.contains { $0 != points[0] }
        guard distinct else { return nil }
        guard let options = parseShapeOptions(Array(tokens.dropFirst(idx)), allowBareColor: true, allowWidth: true, allowFillStroke: true) else {
            return nil
        }
        return .polyline(points: points, options: options)
    }

    private static func parseArc(_ tokens: [String]) -> InkCommand? {
        guard tokens.count >= 5,
              let cx = coordinate(tokens[0]),
              let cy = coordinate(tokens[1]),
              let radius = Double(tokens[2]), radius.isFinite, radius >= 1, radius <= 1_000,
              let start = Double(tokens[3]), start.isFinite, start >= -360, start <= 360,
              let end = Double(tokens[4]), end.isFinite, end >= -360, end <= 360 else { return nil }
        guard let options = parseShapeOptions(Array(tokens.dropFirst(5)), allowBareColor: true, allowWidth: true, allowFillStroke: true) else {
            return nil
        }
        return .arc(cx: cx, cy: cy, radius: radius, startDegrees: start, endDegrees: end, options: options)
    }

    private static func parsePlatter(_ tokens: [String]) -> InkCommand? {
        guard tokens.count >= 4,
              let x1 = coordinate(tokens[0]),
              let y1 = coordinate(tokens[1]),
              let x2 = coordinate(tokens[2]),
              let y2 = coordinate(tokens[3]),
              x1 != x2, y1 != y2 else { return nil }
        var tintHex: String?
        var radius: Double?
        var id: String?
        var idx = 4
        while idx < tokens.count {
            let token = tokens[idx]
            let lower = token.lowercased()
            switch lower {
            case "tint":
                guard idx + 1 < tokens.count, let color = InkPalette.resolve(tokens[idx + 1]) else { return nil }
                tintHex = color
                idx += 2
            case "radius":
                guard idx + 1 < tokens.count,
                      let value = Double(tokens[idx + 1]), value.isFinite, value >= 0, value <= 1_000 else { return nil }
                radius = value
                idx += 2
            case "id":
                guard idx + 1 < tokens.count, let parsed = normalizeID(tokens[idx + 1]) else { return nil }
                id = parsed
                idx += 2
            default:
                if token.hasPrefix("@") {
                    guard let parsed = normalizeID(token) else { return nil }
                    id = parsed
                    idx += 1
                } else {
                    return nil
                }
            }
        }
        return .platter(x1: x1, y1: y1, x2: x2, y2: y2, tintHex: tintHex, radius: radius, options: InkShapeOptions(id: id))
    }

    private static func parseTextVerb(_ line: String, verb: String) -> InkCommand? {
        guard let split = splitUnquotedColon(line), !split.text.isEmpty,
              let tokens = tokenize(split.prefix), tokens.count >= 3 else { return nil }
        let rest = Array(tokens.dropFirst())
        if verb == "label" {
            guard rest.count >= 2, let x = coordinate(rest[0]), let y = coordinate(rest[1]) else { return nil }
            guard let options = parseLabelOptions(Array(rest.dropFirst(2))) else { return nil }
            return .label(x: x, y: y, text: split.text, options: options)
        }
        // text1 [COLOR] [SIZE] X,Y:TEXT — parse coordinates from the end so `text1 18 300:hi` works.
        guard rest.count >= 2,
              let y = coordinate(rest[rest.count - 1]),
              let x = coordinate(rest[rest.count - 2]) else { return nil }
        let leading = Array(rest.dropLast(2))
        var colorHex: String?
        var fontSize: Double?
        var idx = 0
        if idx < leading.count, let color = InkPalette.resolve(leading[idx]) {
            colorHex = color
            idx += 1
        }
        if idx < leading.count {
            guard let size = Double(leading[idx]), size.isFinite, size >= 6, size <= 200 else { return nil }
            fontSize = size
            idx += 1
        }
        guard idx == leading.count else { return nil }
        return .text1(x: x, y: y, text: split.text, colorHex: colorHex, size: fontSize)
    }

    private static func parseShapeOptions(
        _ tokens: [String],
        allowBareColor: Bool,
        allowWidth: Bool,
        allowFillStroke: Bool
    ) -> InkShapeOptions? {
        var options = InkShapeOptions()
        var idx = 0
        while idx < tokens.count {
            let token = tokens[idx]
            let lower = token.lowercased()
            switch lower {
            case "color":
                guard idx + 1 < tokens.count, let color = InkPalette.resolve(tokens[idx + 1]) else { return nil }
                options.colorHex = color
                idx += 2
            case "fill":
                guard allowFillStroke, idx + 1 < tokens.count,
                      let color = InkPalette.resolve(tokens[idx + 1]) else { return nil }
                options.fillHex = color
                idx += 2
            case "stroke":
                guard allowFillStroke, idx + 1 < tokens.count,
                      let color = InkPalette.resolve(tokens[idx + 1]) else { return nil }
                options.strokeHex = color
                idx += 2
            case "width":
                guard allowWidth, idx + 1 < tokens.count,
                      let width = Double(tokens[idx + 1]), width.isFinite, width >= 1, width <= 64 else { return nil }
                options.width = width
                idx += 2
            case "id":
                guard idx + 1 < tokens.count, let id = normalizeID(tokens[idx + 1]) else { return nil }
                options.id = id
                idx += 2
            default:
                if token.hasPrefix("@") {
                    guard let id = normalizeID(token) else { return nil }
                    options.id = id
                    idx += 1
                } else if let color = InkPalette.resolve(token), allowBareColor, options.colorHex == nil, options.fillHex == nil, options.strokeHex == nil {
                    options.colorHex = color
                    idx += 1
                } else {
                    return nil
                }
            }
        }
        return options
    }

    private static func parseLabelOptions(_ tokens: [String]) -> InkLabelOptions? {
        var options = InkLabelOptions()
        var hasStyle = false
        var hasSize = false
        var idx = 0
        while idx < tokens.count {
            let token = tokens[idx]
            let lower = token.lowercased()
            switch lower {
            case "color":
                guard idx + 1 < tokens.count, let color = InkPalette.resolve(tokens[idx + 1]) else { return nil }
                options.colorHex = color
                idx += 2
            case "style":
                guard idx + 1 < tokens.count, !hasSize else { return nil }
                let style = tokens[idx + 1].lowercased()
                guard InkPalette.labelStyleSizes[style] != nil else { return nil }
                options.style = style
                hasStyle = true
                idx += 2
            case "size":
                guard idx + 1 < tokens.count, !hasStyle,
                      let size = Double(tokens[idx + 1]), size.isFinite, size >= 6, size <= 200 else { return nil }
                options.fontSize = size
                hasSize = true
                idx += 2
            case "font":
                guard idx + 1 < tokens.count, isValidFontName(tokens[idx + 1]) else { return nil }
                options.fontName = tokens[idx + 1]
                idx += 2
            case "emphasized":
                options.emphasized = true
                idx += 1
            case "id":
                guard idx + 1 < tokens.count, let id = normalizeID(tokens[idx + 1]) else { return nil }
                options.id = id
                idx += 2
            default:
                if token.hasPrefix("@") {
                    guard let id = normalizeID(token) else { return nil }
                    options.id = id
                    idx += 1
                } else if let color = InkPalette.resolve(token), options.colorHex == nil {
                    options.colorHex = color
                    idx += 1
                } else {
                    return nil
                }
            }
        }
        return options
    }

    private static func isValidFontName(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 64 else { return false }
        let forbidden = CharacterSet(charactersIn: "\":")
        return trimmed.unicodeScalars.allSatisfy { scalar in
            !forbidden.contains(scalar)
                && !CharacterSet.controlCharacters.contains(scalar)
                && (scalar == " " || !scalar.properties.isWhitespace)
        }
    }

    // MARK: - Pens / Eraser

    private static func penIndex(_ verb: String) -> Int? {
        if verb == "pen" { return 1 }
        guard verb.hasPrefix("pen"), let value = Int(verb.dropFirst(3)), (1...7).contains(value) else { return nil }
        return value
    }

    private static func parseStrokeArgs(_ tokens: [String]) -> (points: [InkPoint]?, id: String?)? {
        var id: String?
        var numbers: [Double] = []
        var idx = 0
        while idx < tokens.count {
            let token = tokens[idx]
            let lower = token.lowercased()
            if lower == "id" {
                guard idx + 1 < tokens.count, let parsed = normalizeID(tokens[idx + 1]) else { return nil }
                id = parsed
                idx += 2
            } else if token.hasPrefix("@") {
                guard let parsed = normalizeID(token) else { return nil }
                id = parsed
                idx += 1
            } else if let value = coordinate(token) {
                numbers.append(value)
                idx += 1
            } else {
                return nil
            }
        }
        guard numbers.count.isMultiple(of: 2), numbers.count / 2 <= maxPointsPerStroke else { return nil }
        var points: [InkPoint] = []
        for pair in stride(from: 0, to: numbers.count, by: 2) {
            points.append(InkPoint(x: numbers[pair], y: numbers[pair + 1]))
        }
        return (points.isEmpty ? nil : points, id)
    }

    // MARK: - Background / Selection / Up

    private static let backgroundSpeeds: Set<String> = ["deliberate", "balanced", "fast", "slow", "normal", "instant"]

    private static func parseBackground(_ tokens: [String]) -> InkCommand? {
        guard let sub = tokens.first?.lowercased() else { return nil }
        let rest = Array(tokens.dropFirst())
        switch sub {
        case "on":
            var colorHex: String?
            var id: String?
            var idx = 0
            while idx < rest.count {
                let token = rest[idx]
                if token.lowercased() == "id" {
                    guard idx + 1 < rest.count, let parsed = normalizeID(rest[idx + 1]) else { return nil }
                    id = parsed
                    idx += 2
                } else if token.hasPrefix("@") {
                    guard let parsed = normalizeID(token) else { return nil }
                    id = parsed
                    idx += 1
                } else if colorHex == nil, let color = InkPalette.resolve(token) {
                    colorHex = color
                    idx += 1
                } else {
                    return nil
                }
            }
            return .background(.on(colorHex: colorHex, id: id))
        case "off":
            return rest.isEmpty ? .background(.off) : nil
        case "down":
            return rest.isEmpty ? .background(.down) : nil
        case "up":
            return rest.isEmpty ? .background(.up) : nil
        case "move":
            var speed: String?
            var idx = 0
            if idx < rest.count, rest[idx].hasPrefix("@") {
                let raw = String(rest[idx].dropFirst()).lowercased()
                if backgroundSpeeds.contains(raw) {
                    speed = raw
                } else if let value = Double(raw), value.isFinite, value > 0 {
                    speed = raw
                } else {
                    return nil
                }
                idx += 1
            }
            guard rest.count - idx >= 2,
                  let x = coordinate(rest[idx]),
                  let y = coordinate(rest[idx + 1]) else { return nil }
            idx += 2
            var id: String?
            if idx < rest.count {
                guard rest.count - idx == 2, rest[idx].lowercased() == "id",
                      let parsed = normalizeID(rest[idx + 1]) else { return nil }
                id = parsed
            }
            return .background(.move(x: x, y: y, speed: speed, id: id))
        default:
            return nil
        }
    }

    private static func parseSelection(_ tokens: [String]) -> InkCommand? {
        guard let sub = tokens.first?.lowercased() else { return nil }
        let rest = Array(tokens.dropFirst())
        switch sub {
        case "copy":
            return rest.isEmpty ? .selection(.copy) : nil
        case "cut":
            return rest.isEmpty ? .selection(.cut) : nil
        case "paste":
            if rest.isEmpty { return .selection(.paste(x: nil, y: nil)) }
            guard rest.count == 2, let x = coordinate(rest[0]), let y = coordinate(rest[1]) else { return nil }
            return .selection(.paste(x: x, y: y))
        default:
            return nil
        }
    }

    private static func parseUp(_ tokens: [String]) -> InkCommand? {
        if tokens.isEmpty { return .up(x: nil, y: nil) }
        guard tokens.count == 2, let x = coordinate(tokens[0]), let y = coordinate(tokens[1]) else { return nil }
        return .up(x: x, y: y)
    }

    private static func coordinate(_ raw: String) -> Double? {
        guard let value = Double(raw), value.isFinite, value >= 0, value <= 1_000 else { return nil }
        return value
    }
}
