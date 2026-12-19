import Foundation

public enum InkTool: Codable, Equatable, Sendable {
    case none
    case pen(index: Int)
    case eraser
}

public enum InkContent: Codable, Equatable, Sendable {
    case circle(cx: Double, cy: Double, radius: Double, strokeHex: String, fillHex: String?, width: Double)
    case line(x1: Double, y1: Double, x2: Double, y2: Double, strokeHex: String, width: Double)
    case box(minX: Double, minY: Double, maxX: Double, maxY: Double, strokeHex: String, fillHex: String?, width: Double)
    case polyline(points: [InkPoint], strokeHex: String, width: Double)
    case arc(cx: Double, cy: Double, radius: Double, startDegrees: Double, endDegrees: Double, strokeHex: String, width: Double)
    case platter(minX: Double, minY: Double, maxX: Double, maxY: Double, tintHex: String, cornerRadius: Double)
    case stroke(points: [InkPoint], colorHex: String, width: Double, isEraser: Bool, penIndex: Int?)
    case label(x: Double, y: Double, text: String, colorHex: String, fontSize: Double, style: String?, fontName: String?, emphasized: Bool)
    case text(x: Double, y: Double, text: String, colorHex: String, fontSize: Double)
    case background(x: Double, y: Double, colorHex: String)
}

public struct InkItem: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public var annotationID: String
    public var content: InkContent

    public init(id: UUID = UUID(), annotationID: String, content: InkContent) {
        self.id = id
        self.annotationID = annotationID
        self.content = content
    }
}

public struct InkApplyResult: Equatable, Sendable {
    public var changed: Bool
    public var createdAnnotationIDs: [String]
    public var removedAnnotationIDs: [String]
    public var sleepMilliseconds: Int?
    public var message: String?

    public init(
        changed: Bool,
        createdAnnotationIDs: [String] = [],
        removedAnnotationIDs: [String] = [],
        sleepMilliseconds: Int? = nil,
        message: String? = nil
    ) {
        self.changed = changed
        self.createdAnnotationIDs = createdAnnotationIDs
        self.removedAnnotationIDs = removedAnnotationIDs
        self.sleepMilliseconds = sleepMilliseconds
        self.message = message
    }
}

/// Stateful Skydive Ink canvas: ordered vector items (background, shapes, pen strokes, labels)
/// addressed by `@1`…`@10000` (or named) IDs, with a tool cursor, selection clipboard, and
/// a single movable background panel. Pure value type so it is deterministic and testable.
public struct InkCanvasState: Codable, Equatable, Sendable {
    public private(set) var items: [InkItem]
    public private(set) var tool: InkTool
    public private(set) var toolPosition: InkPoint?
    public private(set) var penColorHex: String
    public private(set) var backgroundSpeed: String?
    public private(set) var selectedAnnotationID: String?
    public private(set) var clipboard: [InkItem]
    public private(set) var nextNumericID: Int

    public init() {
        self.items = []
        self.tool = .none
        self.toolPosition = nil
        self.penColorHex = InkPalette.penColor(index: 1)
        self.backgroundSpeed = nil
        self.selectedAnnotationID = nil
        self.clipboard = []
        self.nextNumericID = 1
    }

    public var backgroundItem: InkItem? {
        items.first { item in
            if case .background = item.content { return true }
            return false
        }
    }

    public var backgroundVisible: Bool { backgroundItem != nil }

    public var backgroundPosition: InkPoint? {
        guard let content = backgroundItem?.content,
              case let .background(x, y, _) = content else { return nil }
        return InkPoint(x: x, y: y)
    }

    public func item(annotationID raw: String) -> InkItem? {
        guard let id = InkDSLParser.normalizeID(raw) else { return nil }
        return items.first { $0.annotationID == id }
    }

    public static func displayID(_ annotationID: String) -> String {
        "@\(annotationID)"
    }

    /// Applies a parsed Ink DSL command, returning what changed without throwing.
    public mutating func apply(_ command: InkCommand) -> InkApplyResult {
        switch command {
        case let .circle(cx, cy, radius, options):
            let content = InkContent.circle(
                cx: clampCoord(cx),
                cy: clampCoord(cy),
                radius: radius,
                strokeHex: options.strokeHex ?? options.colorHex ?? InkPalette.defaultColorHex,
                fillHex: options.fillHex,
                width: options.width ?? InkPalette.defaultShapeWidth
            )
            let result = insertItem(content, preferredID: options.id)
            return InkApplyResult(
                changed: true,
                createdAnnotationIDs: [result.id],
                removedAnnotationIDs: result.replaced.map { [$0] } ?? []
            )

        case let .line(x1, y1, x2, y2, options):
            let content = InkContent.line(
                x1: clampCoord(x1),
                y1: clampCoord(y1),
                x2: clampCoord(x2),
                y2: clampCoord(y2),
                strokeHex: options.strokeHex ?? options.colorHex ?? InkPalette.defaultColorHex,
                width: options.width ?? InkPalette.defaultShapeWidth
            )
            let result = insertItem(content, preferredID: options.id)
            return InkApplyResult(
                changed: true,
                createdAnnotationIDs: [result.id],
                removedAnnotationIDs: result.replaced.map { [$0] } ?? []
            )

        case let .box(x1, y1, x2, y2, options):
            let content = InkContent.box(
                minX: clampCoord(min(x1, x2)),
                minY: clampCoord(min(y1, y2)),
                maxX: clampCoord(max(x1, x2)),
                maxY: clampCoord(max(y1, y2)),
                strokeHex: options.strokeHex ?? options.colorHex ?? InkPalette.defaultColorHex,
                fillHex: options.fillHex,
                width: options.width ?? InkPalette.defaultShapeWidth
            )
            let result = insertItem(content, preferredID: options.id)
            return InkApplyResult(
                changed: true,
                createdAnnotationIDs: [result.id],
                removedAnnotationIDs: result.replaced.map { [$0] } ?? []
            )

        case let .polyline(points, options):
            let clamped = points.map(clampPoint)
            guard clamped.count >= 2 else {
                return InkApplyResult(changed: false, message: "A polyline needs at least two points.")
            }
            let content = InkContent.polyline(
                points: clamped,
                strokeHex: options.strokeHex ?? options.colorHex ?? InkPalette.defaultColorHex,
                width: options.width ?? InkPalette.defaultShapeWidth
            )
            let result = insertItem(content, preferredID: options.id)
            return InkApplyResult(
                changed: true,
                createdAnnotationIDs: [result.id],
                removedAnnotationIDs: result.replaced.map { [$0] } ?? []
            )

        case let .arc(cx, cy, radius, startDegrees, endDegrees, options):
            let content = InkContent.arc(
                cx: clampCoord(cx),
                cy: clampCoord(cy),
                radius: radius,
                startDegrees: startDegrees,
                endDegrees: endDegrees,
                strokeHex: options.strokeHex ?? options.colorHex ?? InkPalette.defaultColorHex,
                width: options.width ?? InkPalette.defaultShapeWidth
            )
            let result = insertItem(content, preferredID: options.id)
            return InkApplyResult(
                changed: true,
                createdAnnotationIDs: [result.id],
                removedAnnotationIDs: result.replaced.map { [$0] } ?? []
            )

        case let .platter(x1, y1, x2, y2, tintHex, radius, options):
            let content = InkContent.platter(
                minX: clampCoord(min(x1, x2)),
                minY: clampCoord(min(y1, y2)),
                maxX: clampCoord(max(x1, x2)),
                maxY: clampCoord(max(y1, y2)),
                tintHex: tintHex ?? InkPalette.defaultPlatterTintHex,
                cornerRadius: radius ?? InkPalette.defaultPlatterRadius
            )
            let result = insertItem(content, preferredID: options.id)
            return InkApplyResult(
                changed: true,
                createdAnnotationIDs: [result.id],
                removedAnnotationIDs: result.replaced.map { [$0] } ?? []
            )

        case let .label(x, y, text, options):
            let resolvedSize = options.fontSize
                ?? options.style.flatMap { InkPalette.labelFontSize(forStyle: $0) }
                ?? InkPalette.defaultLabelSize
            let content = InkContent.label(
                x: clampCoord(x),
                y: clampCoord(y),
                text: text,
                colorHex: options.colorHex ?? InkPalette.defaultColorHex,
                fontSize: resolvedSize,
                style: options.style,
                fontName: options.fontName,
                emphasized: options.emphasized
            )
            let result = insertItem(content, preferredID: options.id)
            return InkApplyResult(
                changed: true,
                createdAnnotationIDs: [result.id],
                removedAnnotationIDs: result.replaced.map { [$0] } ?? []
            )

        case let .text1(x, y, text, colorHex, size):
            let content = InkContent.text(
                x: clampCoord(x),
                y: clampCoord(y),
                text: text,
                colorHex: colorHex ?? InkPalette.defaultColorHex,
                fontSize: size ?? InkPalette.defaultLabelSize
            )
            let result = insertItem(content, preferredID: nil)
            return InkApplyResult(changed: true, createdAnnotationIDs: [result.id])

        case let .pen(index, points, id):
            guard (1...7).contains(index) else {
                return InkApplyResult(changed: false, message: "Invalid pen index \(index).")
            }
            var changed = false
            let targetTool = InkTool.pen(index: index)
            if tool != targetTool {
                tool = targetTool
                changed = true
            }
            penColorHex = InkPalette.penColor(index: index)
            if let points, !points.isEmpty {
                let clamped = points.map(clampPoint)
                let content = InkContent.stroke(
                    points: clamped,
                    colorHex: penColorHex,
                    width: InkPalette.defaultPenWidth,
                    isEraser: false,
                    penIndex: index
                )
                let result = insertItem(content, preferredID: id)
                toolPosition = clamped.last
                return InkApplyResult(
                    changed: true,
                    createdAnnotationIDs: [result.id],
                    removedAnnotationIDs: result.replaced.map { [$0] } ?? []
                )
            }
            if let id, let normalized = InkDSLParser.normalizeID(id) {
                selectedAnnotationID = normalized
            }
            return InkApplyResult(changed: changed)

        case let .eraser(points, id):
            if let rawID = id, let target = InkDSLParser.normalizeID(rawID) {
                let removed = items.filter { $0.annotationID == target }.map(\.annotationID)
                items.removeAll { $0.annotationID == target }
                if selectedAnnotationID == target {
                    selectedAnnotationID = items.last?.annotationID
                }
                return InkApplyResult(
                    changed: !removed.isEmpty,
                    removedAnnotationIDs: removed,
                    message: removed.isEmpty ? "No ink found for @\(target)." : nil
                )
            }
            if let points, !points.isEmpty {
                let clamped = points.map(clampPoint)
                tool = .eraser
                let content = InkContent.stroke(
                    points: clamped,
                    colorHex: "#000000",
                    width: InkPalette.defaultEraserWidth,
                    isEraser: true,
                    penIndex: nil
                )
                let result = insertItem(content, preferredID: nil)
                toolPosition = clamped.last
                return InkApplyResult(changed: true, createdAnnotationIDs: [result.id])
            }
            let changed = tool != .eraser
            tool = .eraser
            return InkApplyResult(changed: changed)

        case let .background(command):
            return applyBackground(command)

        case let .selection(command):
            return applySelection(command)

        case let .up(x, y):
            var changed = tool != .none
            tool = .none
            if let x, let y {
                let point = clampPoint(InkPoint(x: x, y: y))
                if toolPosition != point {
                    toolPosition = point
                    changed = true
                }
            }
            return InkApplyResult(changed: changed)

        case .clear:
            let hadItems = !items.isEmpty
            items.removeAll()
            selectedAnnotationID = nil
            tool = .none
            toolPosition = nil
            return InkApplyResult(changed: hadItems)

        case let .sleep(milliseconds):
            return InkApplyResult(
                changed: false,
                sleepMilliseconds: min(max(milliseconds, 0), 60_000)
            )
        }
    }

    // MARK: - Background

    private mutating func applyBackground(_ command: InkBackgroundCommand) -> InkApplyResult {
        switch command {
        case let .on(colorHex, id):
            let color = colorHex ?? InkPalette.defaultBackgroundHex
            if let index = backgroundIndex {
                let existing = items[index]
                let position: InkPoint
                if case let .background(x, y, _) = existing.content {
                    position = InkPoint(x: x, y: y)
                } else {
                    position = InkPoint(x: 500, y: 500)
                }
                let newID = id ?? existing.annotationID
                if newID != existing.annotationID {
                    items.removeAll { $0.annotationID == newID && $0.id != existing.id }
                }
                let updated = InkItem(
                    id: existing.id,
                    annotationID: newID,
                    content: .background(x: position.x, y: position.y, colorHex: color)
                )
                if let currentIndex = items.firstIndex(where: { $0.id == existing.id }) {
                    items[currentIndex] = updated
                } else {
                    items.insert(updated, at: 0)
                }
                selectedAnnotationID = newID
                return InkApplyResult(changed: true, createdAnnotationIDs: [newID])
            }
            let result = insertBackground(.background(x: 500, y: 500, colorHex: color), preferredID: id)
            return InkApplyResult(
                changed: true,
                createdAnnotationIDs: [result.id],
                removedAnnotationIDs: result.replaced.map { [$0] } ?? []
            )

        case .off:
            let removed = items.compactMap { item -> String? in
                if case .background = item.content { return item.annotationID }
                return nil
            }
            items.removeAll { item in
                if case .background = item.content { return true }
                return false
            }
            if let selected = selectedAnnotationID, removed.contains(selected) {
                selectedAnnotationID = items.last?.annotationID
            }
            return InkApplyResult(changed: !removed.isEmpty, removedAnnotationIDs: removed)

        case .down:
            guard let index = backgroundIndex else { return InkApplyResult(changed: false) }
            guard index != 0 else { return InkApplyResult(changed: false) }
            let item = items.remove(at: index)
            items.insert(item, at: 0)
            return InkApplyResult(changed: true)

        case .up:
            guard let index = backgroundIndex else { return InkApplyResult(changed: false) }
            guard index != items.count - 1 else { return InkApplyResult(changed: false) }
            let item = items.remove(at: index)
            items.append(item)
            return InkApplyResult(changed: true)

        case let .move(x, y, speed, id):
            if let speed { backgroundSpeed = speed }
            let point = clampPoint(InkPoint(x: x, y: y))
            if let index = backgroundIndex {
                var item = items[index]
                let currentColor: String
                if case let .background(_, _, color) = item.content {
                    currentColor = color
                } else {
                    currentColor = InkPalette.defaultBackgroundHex
                }
                if let rawID = id, let normalized = InkDSLParser.normalizeID(rawID), normalized != item.annotationID {
                    items.removeAll { $0.annotationID == normalized && $0.id != item.id }
                    item.annotationID = normalized
                }
                item.content = .background(x: point.x, y: point.y, colorHex: currentColor)
                if let currentIndex = items.firstIndex(where: { $0.id == item.id }) {
                    items[currentIndex] = item
                } else {
                    items.insert(item, at: 0)
                }
                selectedAnnotationID = item.annotationID
                return InkApplyResult(changed: true, createdAnnotationIDs: [item.annotationID])
            }
            let result = insertBackground(
                .background(x: point.x, y: point.y, colorHex: InkPalette.defaultBackgroundHex),
                preferredID: id
            )
            return InkApplyResult(
                changed: true,
                createdAnnotationIDs: [result.id],
                removedAnnotationIDs: result.replaced.map { [$0] } ?? []
            )
        }
    }

    // MARK: - Selection

    private mutating func applySelection(_ command: InkSelectionCommand) -> InkApplyResult {
        switch command {
        case .copy:
            let targets = selectionTargets
            guard !targets.isEmpty else {
                return InkApplyResult(changed: false, message: "No ink to copy.")
            }
            clipboard = targets
            return InkApplyResult(changed: true, message: "Copied \(targets.count) ink item(s).")

        case .cut:
            let targets = selectionTargets
            guard !targets.isEmpty else {
                return InkApplyResult(changed: false, message: "No ink to cut.")
            }
            clipboard = targets
            let ids = Set(targets.map(\.annotationID))
            items.removeAll { ids.contains($0.annotationID) }
            if let selected = selectedAnnotationID, ids.contains(selected) {
                selectedAnnotationID = items.last?.annotationID
            }
            return InkApplyResult(
                changed: true,
                removedAnnotationIDs: targets.map(\.annotationID),
                message: "Cut \(targets.count) ink item(s)."
            )

        case let .paste(x, y):
            guard !clipboard.isEmpty else {
                return InkApplyResult(changed: false, message: "Clipboard is empty.")
            }
            let bounds = boundingBox(of: clipboard)
            var dx = x.map { $0 - bounds.minX } ?? 20
            var dy = y.map { $0 - bounds.minY } ?? 20
            let minDX = -bounds.minX
            let maxDX = max(minDX, 1_000 - bounds.maxX)
            let minDY = -bounds.minY
            let maxDY = max(minDY, 1_000 - bounds.maxY)
            dx = min(max(dx, minDX), maxDX)
            dy = min(max(dy, minDY), maxDY)

            var created: [String] = []
            for source in clipboard {
                let translated = translate(source.content, dx: dx, dy: dy)
                if case .background = translated {
                    created.append(insertBackground(translated, preferredID: nil).id)
                } else {
                    created.append(insertItem(translated, preferredID: nil).id)
                }
            }
            if let last = created.last { selectedAnnotationID = last }
            return InkApplyResult(changed: true, createdAnnotationIDs: created)
        }
    }

    private var selectionTargets: [InkItem] {
        if let selected = selectedAnnotationID,
           let match = items.first(where: { $0.annotationID == selected }) {
            return [match]
        }
        if let last = items.last { return [last] }
        return []
    }

    // MARK: - Item Storage

    private var backgroundIndex: Int? {
        items.firstIndex { item in
            if case .background = item.content { return true }
            return false
        }
    }

    private mutating func insertItem(_ content: InkContent, preferredID: String?) -> (id: String, replaced: String?) {
        let id = allocateID(preferred: preferredID)
        var replaced: String?
        if let existingIndex = items.firstIndex(where: { $0.annotationID == id }) {
            replaced = id
            items.remove(at: existingIndex)
        }
        items.append(InkItem(annotationID: id, content: content))
        selectedAnnotationID = id
        return (id, replaced)
    }

    private mutating func insertBackground(_ content: InkContent, preferredID: String?) -> (id: String, replaced: String?) {
        let id = allocateID(preferred: preferredID)
        var replaced: String?
        if let existingIndex = items.firstIndex(where: { $0.annotationID == id }) {
            replaced = id
            items.remove(at: existingIndex)
        }
        items.insert(InkItem(annotationID: id, content: content), at: 0)
        selectedAnnotationID = id
        return (id, replaced)
    }

    private mutating func allocateID(preferred: String?) -> String {
        if let preferred, let normalized = InkDSLParser.normalizeID(preferred) {
            return normalized
        }
        let used = Set(items.map(\.annotationID))
        let start = (1...10_000).contains(nextNumericID) ? nextNumericID : 1
        for offset in 0..<10_000 {
            let candidate = ((start - 1 + offset) % 10_000) + 1
            let id = String(candidate)
            if !used.contains(id) {
                nextNumericID = (candidate % 10_000) + 1
                return id
            }
        }
        return UUID().uuidString
    }

    // MARK: - Geometry

    private func clampCoord(_ value: Double) -> Double {
        min(max(value, 0), 1_000)
    }

    private func clampPoint(_ point: InkPoint) -> InkPoint {
        InkPoint(x: clampCoord(point.x), y: clampCoord(point.y))
    }

    private func boundingBox(of items: [InkItem]) -> (minX: Double, minY: Double, maxX: Double, maxY: Double) {
        var minX = Double.infinity
        var minY = Double.infinity
        var maxX = -Double.infinity
        var maxY = -Double.infinity

        func add(_ x: Double, _ y: Double) {
            minX = min(minX, x)
            minY = min(minY, y)
            maxX = max(maxX, x)
            maxY = max(maxY, y)
        }

        for item in items {
            switch item.content {
            case let .circle(cx, cy, radius, _, _, _):
                add(cx - radius, cy - radius)
                add(cx + radius, cy + radius)
            case let .line(x1, y1, x2, y2, _, _):
                add(x1, y1)
                add(x2, y2)
            case let .box(x1, y1, x2, y2, _, _, _):
                add(x1, y1)
                add(x2, y2)
            case let .polyline(points, _, _):
                for point in points {
                    add(point.x, point.y)
                }
            case let .arc(cx, cy, radius, _, _, _, _):
                add(cx - radius, cy - radius)
                add(cx + radius, cy + radius)
            case let .platter(x1, y1, x2, y2, _, _):
                add(x1, y1)
                add(x2, y2)
            case let .stroke(points, _, _, _, _):
                for point in points {
                    add(point.x, point.y)
                }
            case let .label(x, y, _, _, _, _, _, _):
                add(x, y)
            case let .text(x, y, _, _, _):
                add(x, y)
            case let .background(x, y, _):
                add(x, y)
            }
        }

        if !minX.isFinite { return (0, 0, 0, 0) }
        return (minX, minY, maxX, maxY)
    }

    private func translate(_ content: InkContent, dx: Double, dy: Double) -> InkContent {
        switch content {
        case let .circle(cx, cy, radius, strokeHex, fillHex, width):
            return .circle(
                cx: clampCoord(cx + dx),
                cy: clampCoord(cy + dy),
                radius: radius,
                strokeHex: strokeHex,
                fillHex: fillHex,
                width: width
            )
        case let .line(x1, y1, x2, y2, strokeHex, width):
            return .line(
                x1: clampCoord(x1 + dx),
                y1: clampCoord(y1 + dy),
                x2: clampCoord(x2 + dx),
                y2: clampCoord(y2 + dy),
                strokeHex: strokeHex,
                width: width
            )
        case let .box(x1, y1, x2, y2, strokeHex, fillHex, width):
            return .box(
                minX: clampCoord(x1 + dx),
                minY: clampCoord(y1 + dy),
                maxX: clampCoord(x2 + dx),
                maxY: clampCoord(y2 + dy),
                strokeHex: strokeHex,
                fillHex: fillHex,
                width: width
            )
        case let .polyline(points, strokeHex, width):
            let moved = points.map { InkPoint(x: clampCoord($0.x + dx), y: clampCoord($0.y + dy)) }
            return .polyline(points: moved, strokeHex: strokeHex, width: width)
        case let .arc(cx, cy, radius, startDegrees, endDegrees, strokeHex, width):
            return .arc(
                cx: clampCoord(cx + dx),
                cy: clampCoord(cy + dy),
                radius: radius,
                startDegrees: startDegrees,
                endDegrees: endDegrees,
                strokeHex: strokeHex,
                width: width
            )
        case let .platter(x1, y1, x2, y2, tintHex, cornerRadius):
            return .platter(
                minX: clampCoord(x1 + dx),
                minY: clampCoord(y1 + dy),
                maxX: clampCoord(x2 + dx),
                maxY: clampCoord(y2 + dy),
                tintHex: tintHex,
                cornerRadius: cornerRadius
            )
        case let .stroke(points, colorHex, width, isEraser, penIndex):
            let moved = points.map { InkPoint(x: clampCoord($0.x + dx), y: clampCoord($0.y + dy)) }
            return .stroke(points: moved, colorHex: colorHex, width: width, isEraser: isEraser, penIndex: penIndex)
        case let .label(x, y, text, colorHex, fontSize, style, fontName, emphasized):
            return .label(
                x: clampCoord(x + dx),
                y: clampCoord(y + dy),
                text: text,
                colorHex: colorHex,
                fontSize: fontSize,
                style: style,
                fontName: fontName,
                emphasized: emphasized
            )
        case let .text(x, y, text, colorHex, fontSize):
            return .text(
                x: clampCoord(x + dx),
                y: clampCoord(y + dy),
                text: text,
                colorHex: colorHex,
                fontSize: fontSize
            )
        case let .background(x, y, colorHex):
            return .background(
                x: clampCoord(x + dx),
                y: clampCoord(y + dy),
                colorHex: colorHex
            )
        }
    }
}
