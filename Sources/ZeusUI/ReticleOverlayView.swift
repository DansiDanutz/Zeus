import AppKit
import SwiftUI
import ZeusBrain
import ZeusCore

public struct ReticleOverlayView: View {
    @ObservedObject var controller: AppController

    public init(controller: AppController) {
        self.controller = controller
    }

    public var body: some View {
        let reduceMotion = ZeusTheme.shouldReduceMotion

        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                if controller.config.showScreenEdgeGlow
                    && (controller.isListeningVoice || controller.isLiveVoiceMode || controller.isSpeakingVoice || controller.isRunning) {
                    livingScreenEdgeAura(
                        size: geo.size,
                        micLevel: CGFloat(controller.micLevel),
                        isListening: controller.isListeningVoice || controller.isLiveVoiceMode,
                        isActing: controller.isRunning,
                        isSpeaking: controller.isSpeakingVoice,
                        isPaused: controller.isPaused,
                        reduceMotion: reduceMotion
                    )
                }

                if controller.config.showSetOfMarksOverlay {
                    ForEach(controller.setOfMarksElements.prefix(40)) { element in
                        let pt = toViewPoint(
                            logicalX: element.logicalCenterX,
                            logicalY: element.logicalCenterY,
                            in: geo.size
                        )
                        Text("#\(element.elementID)")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(ZeusTheme.obsidianNight.opacity(0.88)))
                            .overlay(Capsule().stroke(ZeusTheme.electricGold, lineWidth: 1))
                            .foregroundStyle(ZeusTheme.electricGold)
                            .position(pt)
                    }
                }

                if !controller.annotations.isEmpty {
                    TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion)) { context in
                        let pulse = reduceMotion ? 0.5 : pulsePhase(date: context.date, speed: 2.2)
                        ZStack(alignment: .topLeading) {
                            ForEach(Array(controller.annotations.enumerated()), id: \.element.id) { index, annotation in
                                annotationLayer(
                                    annotation,
                                    index: index,
                                    pulse: pulse,
                                    in: geo.size
                                )
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    }
                }

                if !controller.inkCanvas.items.isEmpty {
                    inkCanvasLayer(size: geo.size)
                }

                if let reticle = controller.reticleHighlight,
                   (!controller.config.showCompanionPointer || reticle.mode == .guide) {
                    let pt = toViewPoint(
                        logicalX: reticle.logicalX,
                        logicalY: reticle.logicalY,
                        in: geo.size
                    )
                    TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion)) { context in
                        reticleView(reticle, date: context.date, reduceMotion: reduceMotion)
                            .position(pt)
                    }
                }

                if controller.config.showCompanionPointer {
                    ZeusBuddyCompanionOverlayView(
                        buddy: controller.buddy,
                        screenSize: geo.size,
                        reduceMotion: reduceMotion,
                        cursorStyle: controller.config.cursorStyle
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }

    // MARK: - Skydive Living Screen-Edge Aura Glow

    @ViewBuilder
    private func livingScreenEdgeAura(
        size: CGSize,
        micLevel: CGFloat,
        isListening: Bool,
        isActing: Bool,
        isSpeaking: Bool,
        isPaused: Bool,
        reduceMotion: Bool
    ) -> some View {
        let levelBoost = isListening ? ConicBorderGlowPolicy.quantizedMicLevel(Float(micLevel)) : 0.0
        let isActivelyPaused = isActing && isPaused && !isListening && !isSpeaking
        let opacity: Double = {
            if isActivelyPaused { return 0.28 }
            let base: Double = isActing ? 0.34 : (isSpeaking ? 0.28 : 0.30)
            return min(0.95, base + (0.34 * Double(levelBoost)))
        }()
        let outerWidth: CGFloat = isActivelyPaused ? 2.5 : ((isActing ? 4.2 : 3.4) + (4.5 * levelBoost))
        let colors: [NSColor] = {
            if isActivelyPaused {
                return [
                    NSColor(ZeusTheme.dryRun.opacity(opacity)),
                    NSColor(ZeusTheme.auraGold.opacity(opacity * 0.72)),
                    NSColor(ZeusTheme.dryRun.opacity(opacity)),
                ]
            }
            if isActing {
                return [
                    NSColor(ZeusTheme.electricGold.opacity(opacity)),
                    NSColor(ZeusTheme.auraCyan.opacity(opacity * 0.92)),
                    NSColor(ZeusTheme.auraGold.opacity(opacity * 0.85)),
                    NSColor(ZeusTheme.auraCyan.opacity(opacity * 0.78)),
                    NSColor(ZeusTheme.electricGold.opacity(opacity)),
                ]
            }
            if isSpeaking {
                return [
                    NSColor(ZeusTheme.speakingCyan.opacity(opacity)),
                    NSColor(ZeusTheme.auraEmerald.opacity(opacity * 0.85)),
                    NSColor(ZeusTheme.electricGold.opacity(opacity * 0.70)),
                    NSColor(ZeusTheme.speakingCyan.opacity(opacity)),
                ]
            }
            return [
                NSColor(ZeusTheme.auraEmerald.opacity(opacity)),
                NSColor(ZeusTheme.auraCyan.opacity(opacity * 0.94)),
                NSColor(ZeusTheme.auraTeal.opacity(opacity * 0.85)),
                NSColor(ZeusTheme.auraEmerald.opacity(opacity)),
            ]
        }()

        ConicBorderGlowView(
            colors: colors,
            cornerRadius: 18,
            lineWidth: outerWidth,
            haloWidth: outerWidth * 2.6,
            haloOpacity: 0.30,
            rotationPeriod: isActing ? 4.5 : 5.5,
            animated: !isActivelyPaused && !reduceMotion
        )
        .frame(width: size.width, height: size.height)
    }

    // MARK: - Skydive Ink DSL Canvas (pen1..pen7, eraser, bg, shapes, labels)

    @ViewBuilder
    private func inkCanvasLayer(size: CGSize) -> some View {
        Canvas { context, canvasSize in
            let scaleX = canvasSize.width / 1_000.0
            let scaleY = canvasSize.height / 1_000.0
            let minScale = min(scaleX, scaleY)

            func point(_ x: Double, _ y: Double) -> CGPoint {
                CGPoint(x: CGFloat(x) * scaleX, y: CGFloat(y) * scaleY)
            }

            func width(_ raw: Double) -> CGFloat {
                max(1.0, CGFloat(raw) * minScale)
            }

            context.drawLayer { layer in
                for item in controller.inkCanvas.items {
                    switch item.content {
                    case let .background(x, y, colorHex):
                        let w = canvasSize.width * 0.72
                        let h = canvasSize.height * 0.28
                        let center = point(x, y)
                        let rawRect = CGRect(x: center.x - w / 2, y: center.y - h / 2, width: w, height: h)
                        let rect = rawRect.intersection(CGRect(origin: .zero, size: canvasSize))
                        guard !rect.isNull, rect.width > 1, rect.height > 1 else { continue }
                        let path = Path(roundedRect: rect, cornerRadius: 18, style: .continuous)
                        layer.fill(path, with: .color(ZeusTheme.color(fromHex: colorHex, fallback: Color.black.opacity(0.6))))

                    case let .circle(cx, cy, radius, strokeHex, fillHex, lineWidth):
                        let r = CGFloat(radius) * minScale
                        let center = point(cx, cy)
                        let path = Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
                        if let fillHex {
                            layer.fill(path, with: .color(ZeusTheme.color(fromHex: fillHex, fallback: .clear)))
                        }
                        layer.stroke(
                            path,
                            with: .color(ZeusTheme.color(fromHex: strokeHex)),
                            style: StrokeStyle(lineWidth: width(lineWidth), lineCap: .round, lineJoin: .round)
                        )

                    case let .line(x1, y1, x2, y2, strokeHex, lineWidth):
                        var path = Path()
                        path.move(to: point(x1, y1))
                        path.addLine(to: point(x2, y2))
                        layer.stroke(
                            path,
                            with: .color(ZeusTheme.color(fromHex: strokeHex)),
                            style: StrokeStyle(lineWidth: width(lineWidth), lineCap: .round)
                        )

                    case let .box(minX, minY, maxX, maxY, strokeHex, fillHex, lineWidth):
                        let a = point(minX, minY)
                        let b = point(maxX, maxY)
                        let rect = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
                        let path = Path(roundedRect: rect, cornerRadius: 8, style: .continuous)
                        if let fillHex {
                            layer.fill(path, with: .color(ZeusTheme.color(fromHex: fillHex, fallback: .clear)))
                        }
                        layer.stroke(
                            path,
                            with: .color(ZeusTheme.color(fromHex: strokeHex)),
                            style: StrokeStyle(lineWidth: width(lineWidth), lineCap: .round, lineJoin: .round)
                        )

                    case let .polyline(points, strokeHex, lineWidth):
                        guard points.count >= 2 else { continue }
                        var path = Path()
                        path.move(to: point(points[0].x, points[0].y))
                        for p in points.dropFirst() {
                            path.addLine(to: point(p.x, p.y))
                        }
                        layer.stroke(
                            path,
                            with: .color(ZeusTheme.color(fromHex: strokeHex)),
                            style: StrokeStyle(lineWidth: width(lineWidth), lineCap: .round, lineJoin: .round)
                        )

                    case let .arc(cx, cy, radius, startDegrees, endDegrees, strokeHex, lineWidth):
                        var path = Path()
                        path.addArc(
                            center: point(cx, cy),
                            radius: max(1, CGFloat(radius) * minScale),
                            startAngle: .degrees(startDegrees),
                            endAngle: .degrees(endDegrees),
                            clockwise: endDegrees < startDegrees
                        )
                        layer.stroke(
                            path,
                            with: .color(ZeusTheme.color(fromHex: strokeHex)),
                            style: StrokeStyle(lineWidth: width(lineWidth), lineCap: .round, lineJoin: .round)
                        )

                    case let .platter(minX, minY, maxX, maxY, tintHex, cornerRadius):
                        let a = point(minX, minY)
                        let b = point(maxX, maxY)
                        let rect = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
                        let r = max(0, CGFloat(cornerRadius) * minScale)
                        let path = Path(roundedRect: rect, cornerRadius: r, style: .continuous)
                        layer.fill(path, with: .color(ZeusTheme.color(fromHex: tintHex, fallback: Color.black.opacity(0.55))))
                        layer.stroke(
                            path,
                            with: .color(Color.white.opacity(0.18)),
                            style: StrokeStyle(lineWidth: max(1, minScale))
                        )

                    case let .stroke(points, colorHex, lineWidth, isEraser, _):
                        guard !points.isEmpty else { continue }
                        let path = inkStrokePath(points.map { point($0.x, $0.y) })
                        if isEraser {
                            layer.blendMode = .destinationOut
                            layer.stroke(
                                path,
                                with: .color(.black),
                                style: StrokeStyle(lineWidth: width(lineWidth), lineCap: .round, lineJoin: .round)
                            )
                            layer.blendMode = .normal
                        } else {
                            layer.stroke(
                                path,
                                with: .color(ZeusTheme.color(fromHex: colorHex)),
                                style: StrokeStyle(lineWidth: width(lineWidth), lineCap: .round, lineJoin: .round)
                            )
                        }

                    case .label, .text:
                        break
                    }
                }
            }

            for item in controller.inkCanvas.items {
                switch item.content {
                case let .label(x, y, text, colorHex, fontSize, style, fontName, emphasized):
                    let fontPx = max(8, min(96, CGFloat(fontSize) * minScale))
                    let weight: Font.Weight = {
                        if emphasized { return .heavy }
                        switch (style ?? "").lowercased() {
                        case "largetitle", "title1", "title2", "title3", "headline":
                            return .bold
                        case "body", "callout", "subheadline":
                            return .semibold
                        default:
                            return .medium
                        }
                    }()
                    let font: Font = {
                        if let fontName, !fontName.isEmpty, NSFont(name: fontName, size: fontPx) != nil {
                            return .custom(fontName, size: fontPx)
                        }
                        return .system(size: fontPx, weight: weight, design: .rounded)
                    }()
                    let styled = Text(text).font(font)
                    var resolved = context.resolve(styled)
                    resolved.shading = .color(ZeusTheme.color(fromHex: colorHex))
                    context.draw(resolved, at: point(x, y), anchor: .topLeading)

                case let .text(x, y, text, colorHex, fontSize):
                    let fontPx = max(8, min(60, CGFloat(fontSize) * minScale))
                    let styled = Text(text).font(.system(size: fontPx, weight: .bold, design: .rounded))
                    var resolved = context.resolve(styled)
                    resolved.shading = .color(ZeusTheme.color(fromHex: colorHex))
                    context.draw(resolved, at: point(x, y), anchor: .topLeading)

                default:
                    break
                }
            }
        }
        .frame(width: size.width, height: size.height)
        .allowsHitTesting(false)
    }

    private func inkStrokePath(_ points: [CGPoint]) -> Path {
        if points.count == 1 {
            let p = points[0]
            return Path(ellipseIn: CGRect(x: p.x - 2.5, y: p.y - 2.5, width: 5, height: 5))
        }
        var path = Path()
        path.move(to: points[0])
        if points.count == 2 {
            path.addLine(to: points[1])
            return path
        }
        for index in 1..<(points.count - 1) {
            let mid = CGPoint(
                x: (points[index].x + points[index + 1].x) / 2.0,
                y: (points[index].y + points[index + 1].y) / 2.0
            )
            path.addQuadCurve(to: mid, control: points[index])
        }
        if let last = points.last {
            path.addLine(to: last)
        }
        return path
    }

    // MARK: - Rich Skydive 9-Shape Annotation Dispatcher

    @ViewBuilder
    private func annotationLayer(
        _ annotation: ScreenAnnotation,
        index: Int,
        pulse: Double,
        in screenSize: CGSize
    ) -> some View {
        let accent = ZeusTheme.color(fromHex: annotation.colorHex, fallback: ZeusTheme.electricGold)

        switch annotation.style {
        case .arrow where annotation.endLogicalX != nil && annotation.endLogicalY != nil:
            vectorArrowAnnotation(annotation, accent: accent, pulse: pulse, in: screenSize)

        case .line:
            vectorLineAnnotation(annotation, accent: accent, pulse: pulse, in: screenSize)

        case .stroke:
            freehandStrokeAnnotation(annotation, accent: accent, pulse: pulse, in: screenSize)

        case .card:
            floatingAnswerCardAnnotation(annotation, accent: accent, in: screenSize)

        case .callout:
            let pt = toViewPoint(logicalX: annotation.logicalX, logicalY: annotation.logicalY, in: screenSize)
            calloutAnnotation(annotation, accent: accent, pulse: pulse, at: pt, in: screenSize)

        case .step:
            let pt = toViewPoint(logicalX: annotation.logicalX, logicalY: annotation.logicalY, in: screenSize)
            stepBadgeAnnotation(annotation, fallbackStep: index + 1, accent: accent, pulse: pulse, at: pt, in: screenSize)
                .scaleEffect(NumberedControls.isBadge(annotation) ? NumberedControls.badgeSize / Self.stepBadgeSize : 1)
                .position(pt)

        case .circle, .ellipse, .box, .highlight, .arrow, .label, .text:
            let pt = toViewPoint(logicalX: annotation.logicalX, logicalY: annotation.logicalY, in: screenSize)
            if annotation.style == .label || annotation.style == .text {
                textOrLabelAnnotation(annotation, accent: accent, pulse: pulse, at: pt, in: screenSize)
            } else {
                pointAnchoredAnnotation(annotation, accent: accent, pulse: pulse, at: pt, in: screenSize)
                    .position(pt)
            }
        case .pen, .marker:
            freehandStrokeAnnotation(annotation, accent: accent, pulse: pulse, in: screenSize)
        }
    }

    // MARK: - 1, 2, 3, 4a: Point-Anchored Shapes (circle, box, highlight, point-arrow)

    private func pointAnchoredAnnotation(
        _ annotation: ScreenAnnotation,
        accent: Color,
        pulse: Double,
        at pt: CGPoint,
        in screenSize: CGSize
    ) -> some View {
        let gradient = LinearGradient(
            colors: [accent, ZeusTheme.goldBright],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        let haloScale = 1.0 + (0.08 * pulse)
        let haloOpacity = 0.30 + (0.35 * (1.0 - pulse))

        let anchorWidth: CGFloat
        let anchorHeight: CGFloat
        switch annotation.style {
        case .circle, .ellipse:
            let d = max(48, min(annotation.width, 240))
            anchorWidth = d
            anchorHeight = annotation.style == .ellipse ? max(36, min(annotation.height, 240)) : d
        case .box, .highlight:
            anchorWidth = max(64, min(annotation.width, 520))
            anchorHeight = max(32, min(annotation.height, 340))
        default:
            anchorWidth = 44
            anchorHeight = 44
        }

        let showAbove = pt.y > (anchorHeight / 2.0 + 72.0)
        let labelOffsetY: CGFloat = showAbove ? -(anchorHeight / 2.0 + 28.0) : (anchorHeight / 2.0 + 28.0)
        let horizontalMargin: CGFloat = 155.0
        let rawLabelOffsetX = clampedHorizontalOffset(forX: pt.x, margin: horizontalMargin, screenWidth: screenSize.width)
        let strokeW = CGFloat(min(12.0, max(1.5, annotation.lineWidth ?? 3.0)))

        return ZStack {
            switch annotation.style {
            case .circle:
                Circle()
                    .stroke(accent.opacity(haloOpacity), lineWidth: strokeW + 2.0)
                    .frame(width: anchorWidth * haloScale, height: anchorHeight * haloScale)
                Circle()
                    .stroke(gradient, lineWidth: strokeW)
                    .background(Circle().fill(accent.opacity(0.08)))
                    .frame(width: anchorWidth, height: anchorHeight)
                    .shadow(color: accent.opacity(0.55), radius: 10)
                Circle()
                    .fill(accent)
                    .frame(width: 7, height: 7)
                    .shadow(color: ZeusTheme.obsidianNight, radius: 2)

            case .ellipse:
                Ellipse()
                    .stroke(accent.opacity(haloOpacity), lineWidth: strokeW + 2.0)
                    .frame(width: anchorWidth * haloScale, height: anchorHeight * haloScale)
                Ellipse()
                    .stroke(gradient, lineWidth: strokeW)
                    .background(Ellipse().fill(accent.opacity(0.08)))
                    .frame(width: anchorWidth, height: anchorHeight)
                    .shadow(color: accent.opacity(0.55), radius: 10)

            case .box:
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(accent.opacity(haloOpacity), lineWidth: 4.5)
                    .frame(width: anchorWidth + 6, height: anchorHeight + 6)
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(gradient, lineWidth: 2.5)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(accent.opacity(0.10))
                    )
                    .frame(width: anchorWidth, height: anchorHeight)
                    .shadow(color: accent.opacity(0.45), radius: 10)

            case .highlight:
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(accent.opacity(0.24 + 0.06 * pulse))
                    .frame(width: anchorWidth, height: anchorHeight)
                    .shadow(color: accent.opacity(0.45), radius: 12)
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .stroke(gradient, lineWidth: 2.2)
                    .frame(width: anchorWidth, height: anchorHeight)

            default: // Point-only arrow
                Circle()
                    .stroke(accent.opacity(haloOpacity), lineWidth: 3.5)
                    .frame(width: 34 * haloScale, height: 34 * haloScale)
                Circle()
                    .stroke(gradient, lineWidth: 2.2)
                    .frame(width: 24, height: 24)
                Rectangle()
                    .fill(accent.opacity(0.90))
                    .frame(width: 14, height: 1.5)
                Rectangle()
                    .fill(accent.opacity(0.90))
                    .frame(width: 1.5, height: 14)
                Circle()
                    .fill(ZeusTheme.goldBright)
                    .frame(width: 7, height: 7)
                    .shadow(color: ZeusTheme.obsidianNight, radius: 2)
                Image(systemName: showAbove ? "arrow.down.circle.fill" : "arrow.up.circle.fill")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(gradient)
                    .shadow(color: ZeusTheme.obsidianNight.opacity(0.9), radius: 5)
                    .offset(y: showAbove ? -26 : 26)
            }
        }
        .frame(width: anchorWidth, height: anchorHeight)
        .overlay(alignment: .center) {
            if !annotation.label.isEmpty {
                annotationPill(
                    badge: annotation.stepNumber.map { "#\($0)" } ?? "GUIDE",
                    text: annotation.label,
                    accent: accent,
                    iconName: annotation.iconName
                )
                .offset(x: rawLabelOffsetX, y: labelOffsetY)
            }
        }
    }

    // MARK: - 4b: Vector A -> B Arrow Annotation

    private func vectorArrowAnnotation(
        _ annotation: ScreenAnnotation,
        accent: Color,
        pulse: Double,
        in screenSize: CGSize
    ) -> some View {
        let start = toViewPoint(logicalX: annotation.logicalX, logicalY: annotation.logicalY, in: screenSize)
        let end = toViewPoint(
            logicalX: annotation.endLogicalX ?? annotation.logicalX,
            logicalY: annotation.endLogicalY ?? annotation.logicalY,
            in: screenSize
        )

        let dx = end.x - start.x
        let dy = end.y - start.y
        let distance = hypot(dx, dy)
        let normalX = distance > 1 ? -dy / distance : 0
        let normalY = distance > 1 ? dx / distance : 0
        let curveLift = annotation.straight ? 0.0 : min(56.0, distance * 0.16)
        let control = CGPoint(
            x: (start.x + end.x) / 2.0 + normalX * curveLift,
            y: (start.y + end.y) / 2.0 + normalY * curveLift
        )

        // Midpoint on quadratic Bezier at t = 0.5
        let midPoint = CGPoint(
            x: 0.25 * start.x + 0.5 * control.x + 0.25 * end.x,
            y: 0.25 * start.y + 0.5 * control.y + 0.25 * end.y
        )
        let clampedLabelPt = clampedPoint(midPoint, marginX: 155, marginY: 44, in: screenSize)
        let shaftWidth = CGFloat(min(14.0, max(2.0, annotation.lineWidth ?? 3.0)))

        return ZStack(alignment: .topLeading) {
            Canvas { ctx, _ in
                var shaft = Path()
                shaft.move(to: start)
                if annotation.straight {
                    shaft.addLine(to: end)
                } else {
                    shaft.addQuadCurve(to: end, control: control)
                }

                // Soft outer glow
                ctx.stroke(
                    shaft,
                    with: .color(accent.opacity(0.32 + 0.16 * pulse)),
                    style: StrokeStyle(lineWidth: shaftWidth + 5.0, lineCap: .round, lineJoin: .round)
                )
                // Crisp vector shaft
                ctx.stroke(
                    shaft,
                    with: .color(accent),
                    style: StrokeStyle(lineWidth: shaftWidth, lineCap: .round, lineJoin: .round)
                )

                // Origin dot
                let originRect = CGRect(x: start.x - 4.5, y: start.y - 4.5, width: 9, height: 9)
                ctx.fill(Path(ellipseIn: originRect), with: .color(ZeusTheme.obsidianNight))
                ctx.stroke(Path(ellipseIn: originRect), with: .color(accent), lineWidth: 2.2)

                // Arrowhead aligned with curve tangent at t = 1.0 (end - control)
                let tangentX = end.x - control.x
                let tangentY = end.y - control.y
                let angle = atan2(tangentY, tangentX)
                let headLength: CGFloat = 15
                let spread: CGFloat = .pi / 6.5

                let leftWing = CGPoint(
                    x: end.x - headLength * cos(angle - spread),
                    y: end.y - headLength * sin(angle - spread)
                )
                let rightWing = CGPoint(
                    x: end.x - headLength * cos(angle + spread),
                    y: end.y - headLength * sin(angle + spread)
                )
                var head = Path()
                head.move(to: end)
                head.addLine(to: leftWing)
                head.addLine(to: rightWing)
                head.closeSubpath()

                ctx.fill(head, with: .color(accent))
                ctx.stroke(head, with: .color(ZeusTheme.obsidianNight.opacity(0.8)), lineWidth: 1)
            }
            .frame(width: screenSize.width, height: screenSize.height)

            if !annotation.label.isEmpty {
                annotationPill(badge: "ARROW", text: annotation.label, accent: accent)
                    .position(clampedLabelPt)
            }
        }
        .frame(width: screenSize.width, height: screenSize.height, alignment: .topLeading)
    }

    // MARK: - 5: Trendline / Support / Resistance Line Annotation

    private func vectorLineAnnotation(
        _ annotation: ScreenAnnotation,
        accent: Color,
        pulse: Double,
        in screenSize: CGSize
    ) -> some View {
        let start = toViewPoint(logicalX: annotation.logicalX, logicalY: annotation.logicalY, in: screenSize)
        let fallbackEndX = annotation.logicalX + max(120, annotation.width)
        let end = toViewPoint(
            logicalX: annotation.endLogicalX ?? fallbackEndX,
            logicalY: annotation.endLogicalY ?? annotation.logicalY,
            in: screenSize
        )
        let midPoint = CGPoint(x: (start.x + end.x) / 2.0, y: (start.y + end.y) / 2.0)
        let labelY = midPoint.y > 60 ? midPoint.y - 24 : midPoint.y + 24
        let clampedLabelPt = clampedPoint(CGPoint(x: midPoint.x, y: labelY), marginX: 155, marginY: 36, in: screenSize)

        return ZStack(alignment: .topLeading) {
            Canvas { ctx, _ in
                var linePath = Path()
                linePath.move(to: start)
                linePath.addLine(to: end)

                ctx.stroke(
                    linePath,
                    with: .color(accent.opacity(0.30 + 0.14 * pulse)),
                    style: StrokeStyle(lineWidth: 7.5, lineCap: .round)
                )
                ctx.stroke(
                    linePath,
                    with: .color(accent),
                    style: StrokeStyle(lineWidth: 2.6, lineCap: .round)
                )

                for pt in [start, end] {
                    let ring = CGRect(x: pt.x - 5.5, y: pt.y - 5.5, width: 11, height: 11)
                    ctx.fill(Path(ellipseIn: ring), with: .color(ZeusTheme.obsidianNight))
                    ctx.stroke(Path(ellipseIn: ring), with: .color(accent), lineWidth: 2.2)
                    let core = CGRect(x: pt.x - 2, y: pt.y - 2, width: 4, height: 4)
                    ctx.fill(Path(ellipseIn: core), with: .color(ZeusTheme.goldBright))
                }
            }
            .frame(width: screenSize.width, height: screenSize.height)

            if !annotation.label.isEmpty {
                annotationPill(badge: "LINE", text: annotation.label, accent: accent)
                    .position(clampedLabelPt)
            }
        }
        .frame(width: screenSize.width, height: screenSize.height, alignment: .topLeading)
    }

    // MARK: - 6: Callout Annotation (Anchor Pin + Leader Line + Glass Bubble)

    private func calloutAnnotation(
        _ annotation: ScreenAnnotation,
        accent: Color,
        pulse: Double,
        at pt: CGPoint,
        in screenSize: CGSize
    ) -> some View {
        let placeRight = pt.x < screenSize.width * 0.62
        let placeAbove = pt.y > 120
        let bubbleCenter = clampedPoint(
            CGPoint(
                x: pt.x + (placeRight ? 128 : -128),
                y: pt.y + (placeAbove ? -58 : 58)
            ),
            marginX: 165,
            marginY: 54,
            in: screenSize
        )
        let haloScale = 1.0 + (0.12 * pulse)

        return ZStack(alignment: .topLeading) {
            Canvas { ctx, _ in
                var leader = Path()
                leader.move(to: pt)
                let elbow = CGPoint(x: bubbleCenter.x, y: pt.y + (placeAbove ? -26 : 26))
                leader.addQuadCurve(to: bubbleCenter, control: elbow)
                ctx.stroke(
                    leader,
                    with: .color(accent.opacity(0.32)),
                    style: StrokeStyle(lineWidth: 5, lineCap: .round)
                )
                ctx.stroke(
                    leader,
                    with: .color(accent),
                    style: StrokeStyle(lineWidth: 1.8, lineCap: .round, dash: [5, 3])
                )
            }
            .frame(width: screenSize.width, height: screenSize.height)

            // Dead-locked anchor pin at exact (logicalX, logicalY)
            ZStack {
                Circle()
                    .stroke(accent.opacity(0.45), lineWidth: 3)
                    .frame(width: 24 * haloScale, height: 24 * haloScale)
                Circle()
                    .fill(ZeusTheme.obsidianNight)
                    .frame(width: 14, height: 14)
                Circle()
                    .stroke(accent, lineWidth: 2.2)
                    .frame(width: 14, height: 14)
                Circle()
                    .fill(accent)
                    .frame(width: 6, height: 6)
            }
            .position(pt)

            if !annotation.label.isEmpty {
                HStack(spacing: 8) {
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(accent)
                        .frame(width: 3)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(annotation.stepNumber.map { "STEP \($0)" } ?? "CALLOUT")
                            .font(.system(size: 9, weight: .heavy, design: .rounded))
                            .foregroundStyle(accent)
                        Text(cleanMarkdownText(annotation.label))
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(ZeusTheme.textPrimary)
                            .lineLimit(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 8)
                .frame(maxWidth: 290, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(ZeusTheme.obsidianGlass)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(accent.opacity(0.75), lineWidth: 1.3)
                )
                .shadow(color: .black.opacity(0.55), radius: 12, y: 5)
                .position(bubbleCenter)
            }
        }
        .frame(width: screenSize.width, height: screenSize.height, alignment: .topLeading)
    }

    // MARK: - 7: Numbered Step Badge Annotation (① ② ③)

    private static let stepBadgeSize: CGFloat = 30

    private func stepBadgeAnnotation(
        _ annotation: ScreenAnnotation,
        fallbackStep: Int,
        accent: Color,
        pulse: Double,
        at pt: CGPoint,
        in screenSize: CGSize
    ) -> some View {
        let num = max(1, annotation.stepNumber ?? fallbackStep)
        let haloScale = 1.0 + (0.10 * pulse)
        let showAbove = pt.y > 76
        let labelOffsetY: CGFloat = showAbove ? -38 : 38
        let rawLabelOffsetX = clampedHorizontalOffset(forX: pt.x, margin: 155, screenWidth: screenSize.width)

        return ZStack {
            Circle()
                .stroke(accent.opacity(0.38 + 0.25 * (1.0 - pulse)), lineWidth: 4.5)
                .frame(width: 36 * haloScale, height: 36 * haloScale)
            Circle()
                .fill(ZeusTheme.obsidianNight.opacity(0.95))
                .frame(width: 30, height: 30)
            Circle()
                .stroke(
                    LinearGradient(
                        colors: [accent, ZeusTheme.goldBright],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 2.5
                )
                .frame(width: 30, height: 30)
                .shadow(color: accent.opacity(0.65), radius: 8)
            Text("\(num)")
                .font(.system(size: 14, weight: .black, design: .rounded))
                .foregroundStyle(accent)
        }
        .frame(width: 36, height: 36)
        .overlay(alignment: .center) {
            if !annotation.label.isEmpty {
                annotationPill(badge: "STEP \(num)", text: annotation.label, accent: accent)
                    .offset(x: rawLabelOffsetX, y: labelOffsetY)
            }
        }
    }

    // MARK: - 8: Floating Markdown-Clean Answer Card

    public static let normalAnswerFontSize: CGFloat = 12.5
    public static let questionAnswerFontSize = CommandBarView.questionAnswerFontSize
    public static let questionAnswerHeaderFontSize = CommandBarView.questionAnswerHeaderFontSize
    public static let questionAnswerCardMaxWidth: CGFloat = 780

    /// The reticle panel floats above the HUD, so a duplicate card would cover its scroll and buttons.
    func isMirroredInHUD(_ annotation: ScreenAnnotation) -> Bool {
        let answer = String(annotation.label.trimmingCharacters(in: .whitespacesAndNewlines).prefix(1_200))
        return controller.isHUDVisible
            && controller.isShowingQuestionAnswerCard
            && controller.liveReplyText == answer
    }

    @ViewBuilder
    private func floatingAnswerCardAnnotation(
        _ annotation: ScreenAnnotation, accent: Color, in screenSize: CGSize
    ) -> some View {
        let isQA = controller.questionAnnotationIDs.contains(annotation.id)
        if isQA && isMirroredInHUD(annotation) {
            EmptyView()
        } else if isQA {
            let maxCardWidth = min(Self.questionAnswerCardMaxWidth, max(320, screenSize.width - 64))
            let width = min(max(720, annotation.width), maxCardWidth)
            let height = min(560, max(240, screenSize.height - 160))
            let answer = (try? AttributedString(
                markdown: annotation.label, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
            )) ?? AttributedString(cleanMarkdownText(annotation.label))
            let card = QuestionAnswerCard(
                answer: answer, accent: accent, width: width, bodyLimit: max(120, height - 108),
                icon: annotation.iconName ?? "bolt.fill", step: annotation.stepNumber
            )
            let point = toViewPoint(logicalX: annotation.logicalX, logicalY: annotation.logicalY, in: screenSize)
            card.position(clampedPoint(point, marginX: width / 2 + 16,
                                       marginY: card.estimatedHeight / 2 + 16, in: screenSize))
        } else {
            normalAnswerCardAnnotation(annotation, accent: accent, in: screenSize)
        }
    }

    private func normalAnswerCardAnnotation(
        _ annotation: ScreenAnnotation,
        accent: Color,
        in screenSize: CGSize
    ) -> some View {
        let cardWidth = min(max(260, annotation.width), min(460, screenSize.width - 48))
        let rawPt = toViewPoint(logicalX: annotation.logicalX, logicalY: annotation.logicalY, in: screenSize)
        let safePt = clampedPoint(rawPt, marginX: cardWidth / 2.0 + 20, marginY: 110, in: screenSize)
        let markdownAttr: AttributedString? = try? AttributedString(
            markdown: annotation.label,
            options: AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        )

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: annotation.iconName ?? "bolt.fill")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(ZeusTheme.obsidianNight)
                    .padding(4)
                    .background(Circle().fill(accent))

                Text("ZEUS ANSWER")
                    .font(.system(size: 10, weight: .heavy, design: .rounded))
                    .tracking(0.6)
                    .foregroundStyle(accent)

                Spacer()

                if let stepNum = annotation.stepNumber {
                    Text("#\(stepNum)")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(accent.opacity(0.18)))
                        .foregroundStyle(accent)
                }
            }

            Divider()
                .overlay(accent.opacity(0.25))

            if let markdownAttr {
                Text(markdownAttr)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(ZeusTheme.textPrimary)
                    .lineSpacing(3)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(cleanMarkdownText(annotation.label))
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(ZeusTheme.textPrimary)
                    .lineSpacing(3)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(width: cardWidth, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(ZeusTheme.obsidianGlass)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(
                    LinearGradient(
                        colors: [accent.opacity(0.85), ZeusTheme.cardGlassBorder],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1.4
                )
        )
        .shadow(color: .black.opacity(0.60), radius: 18, y: 8)
        .position(safePt)
    }

    // MARK: - 9: Freehand Polyline Stroke Annotation

    private func freehandStrokeAnnotation(
        _ annotation: ScreenAnnotation,
        accent: Color,
        pulse: Double,
        in screenSize: CGSize
    ) -> some View {
        let parsedPoints: [CGPoint] = (annotation.points ?? []).compactMap { pair in
            guard pair.count >= 2 else { return nil }
            return toViewPoint(logicalX: pair[0], logicalY: pair[1], in: screenSize)
        }
        let fallbackPt = toViewPoint(logicalX: annotation.logicalX, logicalY: annotation.logicalY, in: screenSize)
        let strokePoints = parsedPoints.count >= 2 ? parsedPoints : [fallbackPt]

        let anchorPt: CGPoint = {
            if strokePoints.isEmpty { return fallbackPt }
            return strokePoints[strokePoints.count / 2]
        }()
        let clampedLabelPt = clampedPoint(
            CGPoint(x: anchorPt.x, y: anchorPt.y > 60 ? anchorPt.y - 26 : anchorPt.y + 26),
            marginX: 155,
            marginY: 36,
            in: screenSize
        )

        return ZStack(alignment: .topLeading) {
            Canvas { ctx, _ in
                if strokePoints.count >= 2 {
                    var path = Path()
                    path.move(to: strokePoints[0])
                    if strokePoints.count == 2 {
                        path.addLine(to: strokePoints[1])
                    } else {
                        for i in 1..<(strokePoints.count - 1) {
                            let mid = CGPoint(
                                x: (strokePoints[i].x + strokePoints[i + 1].x) / 2.0,
                                y: (strokePoints[i].y + strokePoints[i + 1].y) / 2.0
                            )
                            path.addQuadCurve(to: mid, control: strokePoints[i])
                        }
                        if let last = strokePoints.last {
                            path.addLine(to: last)
                        }
                    }

                    let isMarker = annotation.style == .marker
                    let defaultWidth = isMarker ? 14.0 : 3.2
                    let lineW = CGFloat(min(24.0, max(1.5, annotation.lineWidth ?? defaultWidth)))
                    ctx.stroke(
                        path,
                        with: .color(accent.opacity(isMarker ? 0.22 : (0.32 + 0.16 * pulse))),
                        style: StrokeStyle(lineWidth: lineW + (isMarker ? 6.0 : 5.5), lineCap: .round, lineJoin: .round)
                    )
                    ctx.stroke(
                        path,
                        with: .color(accent.opacity(isMarker ? 0.50 : 1.0)),
                        style: StrokeStyle(lineWidth: lineW, lineCap: .round, lineJoin: .round)
                    )
                } else {
                    let dot = CGRect(x: fallbackPt.x - 10, y: fallbackPt.y - 10, width: 20, height: 20)
                    ctx.stroke(Path(ellipseIn: dot), with: .color(accent), lineWidth: 2.5)
                }
            }
            .frame(width: screenSize.width, height: screenSize.height)

            if !annotation.label.isEmpty {
                annotationPill(badge: "SKETCH", text: annotation.label, accent: accent)
                    .position(clampedLabelPt)
            }
        }
        .frame(width: screenSize.width, height: screenSize.height, alignment: .topLeading)
    }

    // MARK: - 9b: Label / Halo Plain Text Annotations

    @ViewBuilder
    private func textOrLabelAnnotation(
        _ annotation: ScreenAnnotation,
        accent: Color,
        pulse: Double,
        at pt: CGPoint,
        in screenSize: CGSize
    ) -> some View {
        let clampedPt = clampedPoint(pt, marginX: 140, marginY: 44, in: screenSize)
        if annotation.style == .text {
            Text(cleanMarkdownText(annotation.label))
                .font(.system(size: 15, weight: .bold, design: .rounded))
                .foregroundStyle(accent)
                .shadow(color: ZeusTheme.obsidianNight, radius: 3)
                .shadow(color: ZeusTheme.obsidianNight, radius: 6)
                .opacity(0.92 + 0.08 * pulse)
                .position(clampedPt)
        } else {
            annotationPill(
                badge: annotation.stepNumber.map { "#\($0)" } ?? "TAG",
                text: annotation.label,
                accent: accent,
                iconName: annotation.iconName
            )
            .position(clampedPt)
        }
    }

    // MARK: - Shared Annotation Label Pill

    private func annotationPill(
        badge: String,
        text: String,
        accent: Color,
        iconName: String? = nil
    ) -> some View {
        HStack(spacing: 6) {
            if let iconName, !iconName.isEmpty {
                Image(systemName: iconName)
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(accent)
            }
            Text(badge)
                .font(.system(size: 9, weight: .heavy, design: .rounded))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Capsule().fill(accent))
                .foregroundStyle(ZeusTheme.obsidianNight)

            Text(cleanMarkdownText(text))
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(ZeusTheme.textPrimary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(maxWidth: 290)
        .fixedSize()
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(ZeusTheme.obsidianGlass)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(accent.opacity(0.80), lineWidth: 1.25)
        )
        .shadow(color: .black.opacity(0.55), radius: 10, y: 4)
    }

    // MARK: - Reticle (Dry Run vs Act Pulse)

    @ViewBuilder
    private func reticleView(_ reticle: ReticleHighlight, date: Date, reduceMotion: Bool) -> some View {
        if reticle.isDryRun {
            dryRunReticle(reticle, date: date, reduceMotion: reduceMotion)
        } else {
            actPulseReticle(reticle, date: date, reduceMotion: reduceMotion)
        }
    }

    @ViewBuilder
    private func dryRunReticle(_ reticle: ReticleHighlight, date: Date, reduceMotion: Bool) -> some View {
        let rotation = reduceMotion ? 0.0 : date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 8.0) * 45.0
        let cleanLabel = reticle.label.replacingOccurrences(of: "DRY RUN · ", with: "")

        ZStack {
            Circle()
                .stroke(
                    ZeusTheme.dryRun,
                    style: StrokeStyle(lineWidth: 2.5, lineCap: .round, dash: [7, 5])
                )
                .frame(width: 52, height: 52)
                .rotationEffect(.degrees(rotation))
                .shadow(color: ZeusTheme.dryRun.opacity(0.5), radius: 8)

            Circle()
                .stroke(ZeusTheme.dryRun.opacity(0.55), lineWidth: 1.2)
                .frame(width: 28, height: 28)

            Circle()
                .fill(ZeusTheme.dryRun)
                .frame(width: 7, height: 7)

            HStack(spacing: 6) {
                Text("DRY RUN")
                    .font(.system(size: 9, weight: .heavy, design: .rounded))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(ZeusTheme.dryRun))
                    .foregroundStyle(ZeusTheme.obsidianNight)

                Text(cleanLabel)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(ZeusTheme.textPrimary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(Capsule().fill(ZeusTheme.obsidianGlass))
            .overlay(Capsule().stroke(ZeusTheme.dryRun.opacity(0.85), lineWidth: 1.2))
            .shadow(color: .black.opacity(0.45), radius: 8, y: 3)
            .offset(y: -42)
        }
    }

    @ViewBuilder
    private func actPulseReticle(_ reticle: ReticleHighlight, date: Date, reduceMotion: Bool) -> some View {
        let pulse = reduceMotion ? 0.35 : pulsePhase(date: date, speed: 2.8)
        let ringScale = 0.85 + (0.65 * pulse)
        let ringOpacity = reduceMotion ? 0.75 : max(0.12, 1.0 - pulse)
        let actGradient = LinearGradient(
            colors: [ZeusTheme.electricGold, ZeusTheme.actCyan],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )

        ZStack {
            Circle()
                .stroke(ZeusTheme.actCyan.opacity(ringOpacity), lineWidth: 2.5)
                .frame(width: 48, height: 48)
                .scaleEffect(ringScale)

            Circle()
                .stroke(actGradient, lineWidth: 2.5)
                .frame(width: 40, height: 40)
                .shadow(color: ZeusTheme.actCyan.opacity(0.55), radius: 8)

            Circle()
                .fill(ZeusTheme.electricGold)
                .frame(width: 8, height: 8)
                .shadow(color: ZeusTheme.electricGold.opacity(0.9), radius: 4)

            Image(systemName: "cursorarrow.fill")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(ZeusTheme.electricGold)
                .shadow(color: ZeusTheme.obsidianNight, radius: 2, x: 1, y: 1)
                .shadow(color: ZeusTheme.actCyan.opacity(0.75), radius: 6)
                .offset(x: 9, y: 10)

            HStack(spacing: 5) {
                Circle()
                    .fill(ZeusTheme.actCyan)
                    .frame(width: 6, height: 6)
                Text(reticle.label)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(ZeusTheme.textPrimary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Capsule().fill(ZeusTheme.obsidianGlass))
            .overlay(Capsule().stroke(actGradient, lineWidth: 1.2))
            .shadow(color: .black.opacity(0.45), radius: 8, y: 3)
            .offset(y: -38)
        }
    }

    // MARK: - Helpers

    private func pulsePhase(date: Date, speed: Double) -> Double {
        let t = date.timeIntervalSinceReferenceDate * speed
        return 0.5 - 0.5 * cos(t * .pi)
    }

    private func toViewPoint(logicalX: Double, logicalY: Double, in size: CGSize) -> CGPoint {
        let clampedX = min(max(logicalX, 4), max(4, Double(size.width) - 4))
        let clampedY = min(max(logicalY, 4), max(4, Double(size.height) - 4))
        return CGPoint(x: clampedX, y: clampedY)
    }

    private func clampedHorizontalOffset(forX x: CGFloat, margin: CGFloat, screenWidth: CGFloat) -> CGFloat {
        if x < margin {
            return margin - x
        }
        let maxX = max(margin, screenWidth - margin)
        if x > maxX {
            return maxX - x
        }
        return 0
    }

    private func clampedPoint(_ pt: CGPoint, marginX: CGFloat, marginY: CGFloat, in size: CGSize) -> CGPoint {
        let safeX = min(max(pt.x, marginX), max(marginX, size.width - marginX))
        let safeY = min(max(pt.y, marginY), max(marginY, size.height - marginY))
        return CGPoint(x: safeX, y: safeY)
    }

    private func cleanMarkdownText(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for token in ["```", "**", "__", "~~", "`"] {
            text = text.replacingOccurrences(of: token, with: "")
        }
        let lines = text.components(separatedBy: .newlines).map { line -> String in
            var l = line.trimmingCharacters(in: .whitespaces)
            while l.hasPrefix("#") {
                l.removeFirst()
            }
            if l.hasPrefix("- ") || l.hasPrefix("* ") {
                l = "• " + l.dropFirst(2)
            }
            return l.trimmingCharacters(in: .whitespaces)
        }
        return lines.filter { !$0.isEmpty }.joined(separator: "\n")
    }
}

// MARK: - 60fps Flying Lightning-Drop Zeus Companion Overlay

/// Dedicated `@ObservedObject` overlay driven solely by `ZeusBuddyModel`.
/// Keeps 60fps flight, banking tilt, 6-dot trail, click ripples, concentric mic rings,
/// shimmer sweep, and compact verb bubble isolated from static annotations (0% idle CPU).
private struct ZeusBuddyCompanionOverlayView: View {
    @ObservedObject var buddy: ZeusBuddyModel
    let screenSize: CGSize
    let reduceMotion: Bool
    var cursorStyle: ZeusCursorStyle = .blossom

    var body: some View {
        ZStack(alignment: .topLeading) {
            // 1. Click ripple effect
            if let ripplePt = buddy.rippleCenter {
                let pt = clamped(ripplePt)
                let p = min(1.0, max(0.0, buddy.rippleProgress))
                let easeOut = 1.0 - pow(1.0 - p, 3.0)
                let outerSize = 18.0 + 58.0 * easeOut
                let innerSize = 10.0 + 34.0 * easeOut
                let alpha = max(0.0, 1.0 - p)

                ZStack {
                    Circle()
                        .stroke(
                            LinearGradient(
                                colors: [ZeusTheme.electricGold, ZeusTheme.auraCyan],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 2.6 * (1.0 - 0.5 * p)
                        )
                        .frame(width: outerSize, height: outerSize)
                        .opacity(alpha * 0.90)

                    Circle()
                        .stroke(ZeusTheme.auraCyan.opacity(alpha * 0.65), lineWidth: 1.4)
                        .frame(width: innerSize, height: innerSize)

                    Circle()
                        .fill(ZeusTheme.goldBright.opacity(alpha * 0.55))
                        .frame(width: max(4.0, 12.0 * (1.0 - p)), height: max(4.0, 12.0 * (1.0 - p)))
                }
                .position(pt)
            }

            if buddy.isVisible {
                // 2. 6-dot glowing Bezier flight trail
                ForEach(buddy.trail) { dot in
                    let dotPt = clamped(dot.point)
                    let diameter = 9.0 * dot.scale
                    Circle()
                        .fill(
                            RadialGradient(
                                colors: [
                                    ZeusTheme.goldBright.opacity(dot.opacity),
                                    ZeusTheme.auraCyan.opacity(dot.opacity * 0.65),
                                    Color.clear,
                                ],
                                center: .center,
                                startRadius: 0.5,
                                endRadius: diameter
                            )
                        )
                        .frame(width: diameter * 2.0, height: diameter * 2.0)
                        .position(dotPt)
                }

                // 3. Flying Lightning-Drop Companion + Concentric Mic Rings + Verb Bubble
                let headPt = clamped(buddy.position)
                let bobOffset: CGFloat = (reduceMotion || buddy.isFlying || buddy.state == .waiting || buddy.state == .done || buddy.state == .error)
                    ? 0.0
                    : CGFloat(sin(buddy.phase * 1.4) * 2.2)

                ZStack {
                    if buddy.state == .listening {
                        concentricMicRings
                    }

                    cursorBadge
                        .rotationEffect(.degrees(buddy.tiltDegrees))
                }
                .position(x: headPt.x, y: headPt.y + bobOffset)

                if !buddy.activeVerb.isEmpty {
                    let bubblePt = verbBubblePosition(near: headPt)
                    verbBubble(text: buddy.activeVerb)
                        .position(bubblePt)
                }
            }
        }
        .frame(width: screenSize.width, height: screenSize.height, alignment: .topLeading)
        .allowsHitTesting(false)
    }

    private var accentColor: Color {
        switch buddy.state {
        case .listening: return ZeusTheme.auraEmerald
        case .thinking: return ZeusTheme.auraCyan
        case .acting: return ZeusTheme.electricGold
        case .waiting: return ZeusTheme.dryRun
        case .done: return ZeusTheme.doneEmerald
        case .error: return ZeusTheme.warning
        case .hidden: return ZeusTheme.electricGold
        }
    }

    private var secondaryAccentColor: Color {
        switch buddy.state {
        case .listening: return ZeusTheme.auraCyan
        case .thinking: return ZeusTheme.electricGold
        case .acting: return ZeusTheme.auraCyan
        case .waiting: return ZeusTheme.electricGold
        case .done: return ZeusTheme.auraEmerald
        case .error: return ZeusTheme.dryRun
        case .hidden: return ZeusTheme.auraCyan
        }
    }

    private var blossomState: BlossomVisualState {
        switch buddy.state {
        case .listening: return .listening
        case .thinking, .acting, .waiting: return .acting
        case .done: return .done
        case .error, .hidden: return .idle
        }
    }

    private var concentricMicRings: some View {
        let energy = CGFloat(min(1.0, max(0.0, buddy.micLevel)))
        return ZStack {
            ForEach(0..<3, id: \.self) { idx in
                let cycle = reduceMotion
                    ? (Double(idx) / 3.0)
                    : (buddy.phase * 0.45 + Double(idx) / 3.0).truncatingRemainder(dividingBy: 1.0)
                let size = 28.0 + CGFloat(cycle) * (24.0 + 30.0 * energy)
                let opacity = max(0.0, (1.0 - cycle) * (0.28 + 0.52 * Double(energy)))
                Circle()
                    .stroke(
                        idx == 0 ? ZeusTheme.auraEmerald : ZeusTheme.auraCyan,
                        lineWidth: 1.6 - CGFloat(cycle) * 0.7
                    )
                    .frame(width: size, height: size)
                    .opacity(opacity)
            }
        }
    }

    private var lightningDropBadge: some View {
        let showShimmer = !reduceMotion && (buddy.state == .thinking || buddy.state == .acting)
        let shimmerPos = CGFloat((buddy.phase * 0.85).truncatingRemainder(dividingBy: 2.0) - 1.0) * 28.0

        return ZStack {
            // Soft outer aura halo
            Circle()
                .fill(
                    RadialGradient(
                        colors: [
                            accentColor.opacity(0.42),
                            secondaryAccentColor.opacity(0.16),
                            Color.clear,
                        ],
                        center: .center,
                        startRadius: 2,
                        endRadius: 24
                    )
                )
                .frame(width: 48, height: 48)

            // Skydive Blossom liquid-glass orb framing the cursor, driven by live mic level.
            BlossomMetalSurface(
                state: blossomState,
                micLevel: buddy.micLevel,
                reduceMotion: reduceMotion
            )
            .frame(width: 40, height: 40)
            .allowsHitTesting(false)

            // Aerodynamic Lightning-Drop silhouette (pointed tip at top-left, rounded core)
            LightningDropShape()
                .fill(
                    LinearGradient(
                        colors: [
                            ZeusTheme.obsidianElevated.opacity(0.96),
                            ZeusTheme.obsidianNight.opacity(0.98),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .frame(width: 28, height: 32)
                .overlay {
                    if showShimmer {
                        LinearGradient(
                            colors: [
                                Color.clear,
                                Color.white.opacity(0.45),
                                accentColor.opacity(0.40),
                                Color.clear,
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                        .frame(width: 16, height: 44)
                        .rotationEffect(.degrees(26))
                        .offset(x: shimmerPos, y: 0)
                        .mask(LightningDropShape().frame(width: 28, height: 32))
                    }
                }
                .overlay(
                    LightningDropShape()
                        .stroke(
                            LinearGradient(
                                colors: [accentColor, secondaryAccentColor],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 1.8
                        )
                )
                .shadow(color: .black.opacity(0.65), radius: 5, y: 2)
                .shadow(color: accentColor.opacity(0.55), radius: 9)

            // Crisp state emblem inside drop
            Group {
                switch buddy.state {
                case .done:
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .black))
                        .foregroundStyle(ZeusTheme.doneEmerald)
                case .error:
                    Image(systemName: "exclamationmark")
                        .font(.system(size: 11, weight: .black))
                        .foregroundStyle(ZeusTheme.warning)
                case .listening:
                    Image(systemName: "waveform")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(ZeusTheme.auraEmerald)
                default:
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 11.5, weight: .black))
                        .foregroundStyle(
                            LinearGradient(
                                colors: [ZeusTheme.goldBright, accentColor],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                }
            }
            .offset(y: 2.5)
        }
    }

    @ViewBuilder
    private var cursorBadge: some View {
        switch cursorStyle {
        case .blossom:
            lightningDropBadge
        case .agent:
            agentCursorBadge
        case .angled:
            angledCursorBadge
        }
    }

    private var agentCursorBadge: some View {
        ZStack {
            Circle()
                .fill(
                    RadialGradient(
                        colors: [accentColor.opacity(0.42), secondaryAccentColor.opacity(0.16), Color.clear],
                        center: .center,
                        startRadius: 2,
                        endRadius: 24
                    )
                )
                .frame(width: 48, height: 48)
            BlossomMetalSurface(state: blossomState, micLevel: buddy.micLevel, reduceMotion: reduceMotion)
                .frame(width: 40, height: 40)
                .allowsHitTesting(false)
            Circle()
                .fill(ZeusTheme.obsidianElevated.opacity(0.96))
                .frame(width: 28, height: 28)
                .overlay(
                    Circle().stroke(
                        LinearGradient(colors: [accentColor, secondaryAccentColor], startPoint: .topLeading, endPoint: .bottomTrailing),
                        lineWidth: 1.9
                    )
                )
            Image(systemName: agentEmblem)
                .font(.system(size: 11.5, weight: .black))
                .foregroundStyle(accentColor)
        }
        .shadow(color: accentColor.opacity(0.55), radius: 9)
        .shadow(color: .black.opacity(0.6), radius: 4, y: 2)
    }

    private var agentEmblem: String {
        switch buddy.state {
        case .done: "checkmark"
        case .error: "exclamationmark"
        case .listening: "waveform"
        case .thinking: "ellipsis"
        default: "chevron.right"
        }
    }

    private var angledCursorBadge: some View {
        ZStack {
            Circle()
                .fill(
                    RadialGradient(
                        colors: [accentColor.opacity(0.42), secondaryAccentColor.opacity(0.16), Color.clear],
                        center: .center,
                        startRadius: 2,
                        endRadius: 24
                    )
                )
                .frame(width: 48, height: 48)
            BlossomMetalSurface(state: blossomState, micLevel: buddy.micLevel, reduceMotion: reduceMotion)
                .frame(width: 40, height: 40)
                .allowsHitTesting(false)
            Image(systemName: "cursorarrow.fill")
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(
                    LinearGradient(colors: [ZeusTheme.goldBright, accentColor], startPoint: .top, endPoint: .bottom)
                )
                .rotationEffect(.degrees(-18))
                .offset(x: 4, y: 4)
                .shadow(color: .black.opacity(0.65), radius: 3, y: 1)
        }
        .shadow(color: accentColor.opacity(0.55), radius: 9)
        .shadow(color: .black.opacity(0.6), radius: 4, y: 2)
    }

    private func verbBubble(text: String) -> some View {
        HStack(spacing: 5) {
            Circle()
                .fill(accentColor)
                .frame(width: 5.5, height: 5.5)
                .shadow(color: accentColor.opacity(0.9), radius: 3)
            Text(text)
                .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                .foregroundStyle(ZeusTheme.textPrimary)
                .lineLimit(1)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(
            Capsule()
                .fill(ZeusTheme.obsidianGlass)
        )
        .overlay(
            Capsule()
                .stroke(
                    LinearGradient(
                        colors: [accentColor.opacity(0.82), secondaryAccentColor.opacity(0.55)],
                        startPoint: .leading,
                        endPoint: .trailing
                    ),
                    lineWidth: 1.0
                )
        )
        .shadow(color: .black.opacity(0.52), radius: 8, y: 3)
    }

    private func verbBubblePosition(near head: CGPoint) -> CGPoint {
        let showRight = head.x < screenSize.width - 140
        let showBelow = head.y < 92
        let rawX = head.x + (showRight ? 68 : -68)
        let rawY = head.y + (showBelow ? 28 : -26)
        return CGPoint(
            x: min(max(rawX, 82), max(82, screenSize.width - 82)),
            y: min(max(rawY, 24), max(24, screenSize.height - 24))
        )
    }

    private func clamped(_ pt: CGPoint) -> CGPoint {
        CGPoint(
            x: min(max(pt.x, 12), max(12, screenSize.width - 12)),
            y: min(max(pt.y, 12), max(12, screenSize.height - 12))
        )
    }
}

/// Custom aerodynamic lightning-drop shape with a sharp pointer crest and liquid circular belly.
private struct LightningDropShape: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        let tip = CGPoint(x: rect.midX, y: rect.minY)
        let bottomCenter = CGPoint(x: rect.midX, y: rect.maxY - w * 0.48)
        let radius = w * 0.46

        var p = Path()
        p.move(to: tip)
        p.addCurve(
            to: CGPoint(x: bottomCenter.x + radius, y: bottomCenter.y),
            control1: CGPoint(x: rect.midX + w * 0.16, y: rect.minY + h * 0.24),
            control2: CGPoint(x: bottomCenter.x + radius, y: bottomCenter.y - radius * 0.65)
        )
        p.addArc(
            center: bottomCenter,
            radius: radius,
            startAngle: .degrees(0),
            endAngle: .degrees(180),
            clockwise: false
        )
        p.addCurve(
            to: tip,
            control1: CGPoint(x: bottomCenter.x - radius, y: bottomCenter.y - radius * 0.65),
            control2: CGPoint(x: rect.midX - w * 0.16, y: rect.minY + h * 0.24)
        )
        p.closeSubpath()
        return p
    }
}
