import CoreGraphics
import Foundation
import ZeusCore
import ZeusDesktop

/// Logical screen geometry resolved for one action before safety evaluation and dispatch.
struct ResolvedTargets: Sendable {
    let primaryPoint: CGPoint?
    let secondaryPoint: CGPoint?
    let boxRect: ResolvedRect?
    let resolvedLabel: String?
    var points: [[Double]]? = nil
}

/// Maps model-proposed targets (points, boxes, element IDs, text queries) to logical screen
/// coordinates. Queries try accessibility, then OCR, then the optional local grounder.
struct ActionTargetResolver: Sendable {
    let localGrounderProvider: (@Sendable (String, CGImage, DisplayGeometry) async -> CGPoint?)?
    let ocrProvider: @Sendable (CGImage, DisplayGeometry) async throws -> [OCRTextItem]
    /// Permits the built-in local grounder when no `localGrounderProvider` is injected.
    let enableLocalROIGrounder: Bool
    let localGrounderModel: String
    /// Address of the Dexter server, or nil while the person has not turned it on.
    var dexterURL: String?

    func resolveActionTargets(
        action: DesktopAction,
        frame: CapturedFrame,
        axElements: [UIElementSummary]
    ) async throws -> ResolvedTargets {
        switch action {
        case let .click(target, _, _),
             let .doubleClick(target),
             let .tripleClick(target),
             let .rightClick(target),
             let .move(target):
            let res = try await resolveSingleTarget(target, frame: frame, axElements: axElements)
            return ResolvedTargets(primaryPoint: res.point, secondaryPoint: nil, boxRect: res.rect, resolvedLabel: res.label)

        case let .annotate(target, _, _, _, toTarget, _, _, points, _):
            let res = try await resolveSingleTarget(target, frame: frame, axElements: axElements)
            var end: CGPoint?
            if let toTarget {
                end = try await resolveSingleTarget(toTarget, frame: frame, axElements: axElements).point
            }
            let path = try points?.map { spec in
                let point = try CoordinateNormalizer.resolve(point: spec, geometry: frame.geometry)
                return [point.logicalX, point.logicalY]
            }
            return ResolvedTargets(primaryPoint: res.point, secondaryPoint: end, boxRect: res.rect,
                                   resolvedLabel: res.label, points: path)

        case let .drag(from, to):
            let resFrom = try await resolveSingleTarget(from, frame: frame, axElements: axElements)
            let resTo = try await resolveSingleTarget(to, frame: frame, axElements: axElements)
            return ResolvedTargets(primaryPoint: resFrom.point, secondaryPoint: resTo.point, boxRect: nil, resolvedLabel: resFrom.label)

        case let .drawPath(points):
            let resolved = try points.map { spec in
                let pt = try CoordinateNormalizer.resolve(point: spec, geometry: frame.geometry)
                return [pt.logicalX, pt.logicalY]
            }
            let firstPt = resolved.first.map { CGPoint(x: $0[0], y: $0[1]) }
            return ResolvedTargets(primaryPoint: firstPt, secondaryPoint: nil, boxRect: nil, resolvedLabel: nil, points: resolved)

        case let .drawArc(center, radius, startDeg, endDeg):
            let cPt = try CoordinateNormalizer.resolve(point: center, geometry: frame.geometry)
            let minDim = min(frame.geometry.logicalWidth, frame.geometry.logicalHeight)
            let rPt = max(2.0, (radius / 1000.0) * minDim)
            let rawSpan = endDeg - startDeg
            let isFullCircle = abs(rawSpan) >= 359.5
            let effectiveSpan = isFullCircle ? (rawSpan >= 0 ? 364.0 : -364.0) : rawSpan
            let steps = isFullCircle
                ? max(20, min(36, Int((rPt * 0.45).rounded())))
                : max(12, min(32, Int((abs(effectiveSpan) / 8.0).rounded())))
            let minX = frame.geometry.logicalOriginX + 1.0
            let maxX = frame.geometry.logicalOriginX + max(2.0, frame.geometry.logicalWidth - 1.0)
            let minY = frame.geometry.logicalOriginY + 1.0
            let maxY = frame.geometry.logicalOriginY + max(2.0, frame.geometry.logicalHeight - 1.0)
            var sampled: [[Double]] = []
            sampled.reserveCapacity(steps + 1)
            for i in 0...steps {
                let t = Double(i) / Double(steps)
                let deg = startDeg + effectiveSpan * t
                let rad = deg * .pi / 180.0
                let x = min(maxX, max(minX, cPt.logicalX + rPt * cos(rad)))
                let y = min(maxY, max(minY, cPt.logicalY + rPt * sin(rad)))
                sampled.append([x, y])
            }
            let firstPt = sampled.first.map { CGPoint(x: $0[0], y: $0[1]) }
            return ResolvedTargets(primaryPoint: firstPt, secondaryPoint: nil, boxRect: nil, resolvedLabel: nil, points: sampled)

        case let .confirmPause(target, _):
            if let target {
                let res = try await resolveSingleTarget(target, frame: frame, axElements: axElements)
                return ResolvedTargets(primaryPoint: res.point, secondaryPoint: nil, boxRect: res.rect, resolvedLabel: res.label)
            }
            return ResolvedTargets(primaryPoint: nil, secondaryPoint: nil, boxRect: nil, resolvedLabel: nil)

        case let .scroll(target, _, _):
            if let target {
                let res = try await resolveSingleTarget(target, frame: frame, axElements: axElements)
                return ResolvedTargets(primaryPoint: res.point, secondaryPoint: nil, boxRect: res.rect, resolvedLabel: res.label)
            }
            return ResolvedTargets(primaryPoint: nil, secondaryPoint: nil, boxRect: nil, resolvedLabel: nil)

        default:
            return ResolvedTargets(primaryPoint: nil, secondaryPoint: nil, boxRect: nil, resolvedLabel: nil)
        }
    }

    func resolveSingleTarget(
        _ target: ActionTarget,
        frame: CapturedFrame,
        axElements: [UIElementSummary]
    ) async throws -> (point: CGPoint, rect: ResolvedRect?, label: String?) {
        switch target {
        case let .point(spec):
            let resolved = try CoordinateNormalizer.resolve(point: spec, geometry: frame.geometry)
            let nearestLabel = nearestElementLabel(x: resolved.logicalX, y: resolved.logicalY, in: axElements)
            return (CGPoint(x: resolved.logicalX, y: resolved.logicalY), nil, nearestLabel)

        case let .box(box):
            let rect = try CoordinateNormalizer.resolveBoxRect(box, geometry: frame.geometry)
            let nearestLabel = nearestElementLabel(x: rect.centerLogicalX, y: rect.centerLogicalY, in: axElements)
            return (CGPoint(x: rect.centerLogicalX, y: rect.centerLogicalY), rect, nearestLabel)

        case let .elementID(id):
            guard let el = AccessibilityInspector.resolveElementID(id, in: axElements) else {
                throw AgentSessionError.targetNotFound("Accessibility element #\(id) not found on screen.")
            }
            return (CGPoint(x: el.logicalCenterX, y: el.logicalCenterY), nil, el.bestLabel)

        case let .query(query):
            if let semanticAX = SemanticTargetResolver.resolveAX(query: query, in: axElements) {
                return (semanticAX.logicalPoint, nil, semanticAX.label)
            }
            if let el = AccessibilityInspector.resolveSemanticQuery(query, in: axElements) {
                return (CGPoint(x: el.logicalCenterX, y: el.logicalCenterY), nil, el.bestLabel)
            }
            if let cgImage = frame.cgImage {
                let ocrItems = try await ocrProvider(cgImage, frame.geometry)
                if let semanticOCR = SemanticTargetResolver.resolveOCR(query: query, in: ocrItems) {
                    return (semanticOCR.logicalPoint, nil, semanticOCR.label)
                }
                if let hit = VisionOCREngine.findBestMatch(query: query, in: ocrItems) {
                    return (CGPoint(x: hit.logicalCenterX, y: hit.logicalCenterY), nil, hit.text)
                }
                if let injected = localGrounderProvider,
                   let groundedPoint = await injected(query, cgImage, frame.geometry) {
                    return (groundedPoint, nil, query)
                }
                if localGrounderProvider == nil && enableLocalROIGrounder,
                   let grounded = await LocalROIGrounder.ground(
                       query: query,
                       in: cgImage,
                       geometry: frame.geometry,
                       model: localGrounderModel,
                       skipIfCold: true
                   ) {
                    return (grounded.logicalPoint, nil, query)
                }
                if let dexterURL {
                    do {
                        if let place = try await DexterMotorClient.locate(query, in: frame, rawURL: dexterURL) { return (place, nil, query) }
                    } catch let error as DexterClientError {
                        try Task.checkCancellation()
                        throw AgentSessionError.targetNotFound("Could not find \"\(query)\", and the Dexter server did not help: \(error.localizedDescription)")
                    }
                }
            }
            throw AgentSessionError.targetNotFound("Could not find UI element or visible text matching \"\(query)\".")
        }
    }

    func nearestElementLabel(x: Double, y: Double, in elements: [UIElementSummary]) -> String? {
        elements.bestLabel(at: CGPoint(x: x, y: y))
    }
}
