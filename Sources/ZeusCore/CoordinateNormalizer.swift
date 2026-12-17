import Foundation

public enum CoordinateResolutionError: Error, LocalizedError, Sendable, Equatable {
    case nonFiniteCoordinate(String)
    case negativeCoordinate(Double, Double)
    case invalidBox(String)
    case invalidDisplayGeometry

    public var errorDescription: String? {
        switch self {
        case let .nonFiniteCoordinate(msg): "Non-finite coordinate: \(msg)"
        case let .negativeCoordinate(x, y): "Negative coordinate (\(x), \(y)) is invalid."
        case let .invalidBox(msg): "Invalid bounding box: \(msg)"
        case .invalidDisplayGeometry: "Display logical dimensions must be positive."
        }
    }
}

public struct ResolvedPoint: Sendable, Equatable {
    public let logicalX: Double
    public let logicalY: Double
    public let normalizedX: Double
    public let normalizedY: Double
    public let inferredUnit: CoordinateUnit
    public let wasClamped: Bool

    public init(
        logicalX: Double,
        logicalY: Double,
        normalizedX: Double,
        normalizedY: Double,
        inferredUnit: CoordinateUnit,
        wasClamped: Bool
    ) {
        self.logicalX = logicalX
        self.logicalY = logicalY
        self.normalizedX = normalizedX
        self.normalizedY = normalizedY
        self.inferredUnit = inferredUnit
        self.wasClamped = wasClamped
    }
}

public struct ResolvedRect: Sendable, Equatable {
    public let logicalX: Double
    public let logicalY: Double
    public let logicalWidth: Double
    public let logicalHeight: Double
    public let inferredUnit: CoordinateUnit
    public let wasClamped: Bool

    public var centerLogicalX: Double { logicalX + logicalWidth / 2.0 }
    public var centerLogicalY: Double { logicalY + logicalHeight / 2.0 }
}

/// Deterministic multi-scale coordinate resolver that handles DeepSeek 0..1000 grids,
/// normalized [0, 1] floats, raw image pixels, native Retina pixels, and bounding boxes.
public enum CoordinateNormalizer {
    public static func resolve(
        point: PointSpec,
        geometry: DisplayGeometry
    ) throws -> ResolvedPoint {
        guard geometry.logicalWidth > 0, geometry.logicalHeight > 0 else {
            throw CoordinateResolutionError.invalidDisplayGeometry
        }
        guard point.x.isFinite, point.y.isFinite else {
            throw CoordinateResolutionError.nonFiniteCoordinate("x=\(point.x), y=\(point.y)")
        }
        guard point.x >= 0, point.y >= 0 else {
            throw CoordinateResolutionError.negativeCoordinate(point.x, point.y)
        }

        let unit = inferUnit(forX: point.x, y: point.y, declared: point.unit, geometry: geometry)
        let rawNormX: Double
        let rawNormY: Double

        switch unit {
        case .unit01:
            rawNormX = point.x
            rawNormY = point.y
        case .grid1000:
            rawNormX = point.x / 1000.0
            rawNormY = point.y / 1000.0
        case .pixels:
            let refW = referencePixelWidth(for: point.x, geometry: geometry)
            let refH = referencePixelHeight(for: point.y, geometry: geometry)
            rawNormX = point.x / refW
            rawNormY = point.y / refH
        case .auto:
            rawNormX = point.x / 1000.0
            rawNormY = point.y / 1000.0
        }

        let clampedNormX = min(max(rawNormX, 0.0), 1.0)
        let clampedNormY = min(max(rawNormY, 0.0), 1.0)
        var wasClamped = (clampedNormX != rawNormX) || (clampedNormY != rawNormY)

        let maxX = geometry.logicalOriginX + max(0.0, geometry.logicalWidth - 1.0)
        let maxY = geometry.logicalOriginY + max(0.0, geometry.logicalHeight - 1.0)

        let unclampedLogicalX = geometry.logicalOriginX + clampedNormX * geometry.logicalWidth
        let unclampedLogicalY = geometry.logicalOriginY + clampedNormY * geometry.logicalHeight

        let logicalX = min(max(unclampedLogicalX, geometry.logicalOriginX), maxX)
        let logicalY = min(max(unclampedLogicalY, geometry.logicalOriginY), maxY)
        if logicalX != unclampedLogicalX || logicalY != unclampedLogicalY {
            // Note: exact 1.0 normalized edge maps cleanly inside [origin, origin + width - 1]
            // without treating normal right-edge targets as an out-of-bounds error unless rawNorm > 1.0.
            if rawNormX > 1.0 || rawNormY > 1.0 {
                wasClamped = true
            }
        }

        return ResolvedPoint(
            logicalX: logicalX,
            logicalY: logicalY,
            normalizedX: clampedNormX,
            normalizedY: clampedNormY,
            inferredUnit: unit,
            wasClamped: wasClamped
        )
    }

    public static func resolveBox(
        _ box: Box2D,
        geometry: DisplayGeometry
    ) throws -> ResolvedPoint {
        guard box.ymin.isFinite, box.xmin.isFinite, box.ymax.isFinite, box.xmax.isFinite else {
            throw CoordinateResolutionError.invalidBox("box contains non-finite coordinates")
        }
        guard box.xmin >= 0, box.ymin >= 0, box.xmax >= box.xmin, box.ymax >= box.ymin else {
            throw CoordinateResolutionError.invalidBox("box bounds are negative or inverted")
        }
        let midX = (box.xmin + box.xmax) / 2.0
        let midY = (box.ymin + box.ymax) / 2.0
        let unit: CoordinateUnit = box.unit == .auto
            ? inferUnit(forX: max(box.xmax, midX), y: max(box.ymax, midY), declared: .auto, geometry: geometry)
            : box.unit
        return try resolve(point: PointSpec(x: midX, y: midY, unit: unit), geometry: geometry)
    }

    public static func resolveBoxRect(
        _ box: Box2D,
        geometry: DisplayGeometry
    ) throws -> ResolvedRect {
        guard box.ymin.isFinite, box.xmin.isFinite, box.ymax.isFinite, box.xmax.isFinite else {
            throw CoordinateResolutionError.invalidBox("box contains non-finite coordinates")
        }
        guard box.xmin >= 0, box.ymin >= 0, box.xmax >= box.xmin, box.ymax >= box.ymin else {
            throw CoordinateResolutionError.invalidBox("box bounds are negative or inverted")
        }
        let unit: CoordinateUnit = box.unit == .auto
            ? inferUnit(forX: box.xmax, y: box.ymax, declared: .auto, geometry: geometry)
            : box.unit
        let topLeft = try resolve(point: PointSpec(x: box.xmin, y: box.ymin, unit: unit), geometry: geometry)
        let bottomRight = try resolve(point: PointSpec(x: box.xmax, y: box.ymax, unit: unit), geometry: geometry)
        return ResolvedRect(
            logicalX: topLeft.logicalX,
            logicalY: topLeft.logicalY,
            logicalWidth: max(8.0, bottomRight.logicalX - topLeft.logicalX),
            logicalHeight: max(8.0, bottomRight.logicalY - topLeft.logicalY),
            inferredUnit: topLeft.inferredUnit,
            wasClamped: topLeft.wasClamped || bottomRight.wasClamped
        )
    }

    private static func inferUnit(
        forX x: Double,
        y: Double,
        declared: CoordinateUnit,
        geometry: DisplayGeometry
    ) -> CoordinateUnit {
        if declared != .auto {
            return declared
        }
        if x <= 1.0 && y <= 1.0 {
            return .unit01
        }
        if x <= 1000.0 && y <= 1000.0 {
            return .grid1000
        }
        return .pixels
    }

    private static func referencePixelWidth(for x: Double, geometry: DisplayGeometry) -> Double {
        if geometry.imageWidth > 0 && x <= Double(geometry.imageWidth) {
            return Double(geometry.imageWidth)
        }
        if geometry.pixelWidth > 0 && x <= Double(geometry.pixelWidth) {
            return Double(geometry.pixelWidth)
        }
        if geometry.imageWidth > 0 {
            return Double(geometry.imageWidth)
        }
        return max(1.0, geometry.logicalWidth)
    }

    private static func referencePixelHeight(for y: Double, geometry: DisplayGeometry) -> Double {
        if geometry.imageHeight > 0 && y <= Double(geometry.imageHeight) {
            return Double(geometry.imageHeight)
        }
        if geometry.pixelHeight > 0 && y <= Double(geometry.pixelHeight) {
            return Double(geometry.pixelHeight)
        }
        if geometry.imageHeight > 0 {
            return Double(geometry.imageHeight)
        }
        return max(1.0, geometry.logicalHeight)
    }
}
