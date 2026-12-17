import AppKit
import SwiftUI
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
                if controller.isListeningVoice {
                    edgeListeningGlow(
                        size: geo.size,
                        micLevel: CGFloat(controller.micLevel),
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
                            ForEach(controller.annotations) { annotation in
                                let pt = toViewPoint(
                                    logicalX: annotation.logicalX,
                                    logicalY: annotation.logicalY,
                                    in: geo.size
                                )
                                guideAnnotationShape(annotation, pulse: pulse)
                                    .position(pt)
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    }
                }

                if let reticle = controller.reticleHighlight {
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
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }

    // MARK: - Voice Listening Edge Glow

    @ViewBuilder
    private func edgeListeningGlow(size: CGSize, micLevel: CGFloat, reduceMotion: Bool) -> some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion)) { context in
            let wave = reduceMotion ? 0.5 : pulsePhase(date: context.date, speed: 2.6)
            let levelBoost = min(1.0, max(0.0, micLevel))
            let opacity = 0.28 + (0.16 * wave) + (0.34 * levelBoost)
            let lineWidth: CGFloat = 3.0 + (4.0 * levelBoost)

            let edgeGradient = LinearGradient(
                colors: [
                    ZeusTheme.electricGold.opacity(opacity),
                    ZeusTheme.actCyan.opacity(opacity * 0.85),
                    ZeusTheme.warning.opacity(opacity * 0.75),
                    ZeusTheme.electricGold.opacity(opacity),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(edgeGradient, lineWidth: lineWidth)
                    .blur(radius: 5)
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(edgeGradient, lineWidth: 1.5)
            }
            .frame(width: size.width, height: size.height)
        }
    }

    // MARK: - Guide (Emerald-Gold Skydive Highlight & Callout)

    @ViewBuilder
    private func guideAnnotationShape(_ annotation: ScreenAnnotation, pulse: Double) -> some View {
        let skydiveGradient = LinearGradient(
            colors: [ZeusTheme.guide, ZeusTheme.electricGold],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        let haloScale = 1.0 + (0.08 * pulse)
        let haloOpacity = 0.35 + (0.35 * (1.0 - pulse))

        VStack(spacing: 8) {
            ZStack {
                switch annotation.style {
                case .circle:
                    let diameter = max(52, min(annotation.width, 220))
                    Circle()
                        .stroke(ZeusTheme.guide.opacity(haloOpacity), lineWidth: 5)
                        .frame(width: diameter * haloScale, height: diameter * haloScale)
                    Circle()
                        .stroke(skydiveGradient, lineWidth: 3)
                        .background(Circle().fill(ZeusTheme.guide.opacity(0.08)))
                        .frame(width: diameter, height: diameter)
                        .shadow(color: ZeusTheme.guide.opacity(0.55), radius: 10)

                case .box:
                    let boxW = max(68, min(annotation.width, 400))
                    let boxH = max(36, min(annotation.height, 260))
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(ZeusTheme.guide.opacity(haloOpacity), lineWidth: 4)
                        .frame(width: boxW + 6, height: boxH + 6)
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(skydiveGradient, lineWidth: 2.5)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(ZeusTheme.guide.opacity(0.12))
                        )
                        .frame(width: boxW, height: boxH)
                        .shadow(color: ZeusTheme.guide.opacity(0.45), radius: 10)

                case .arrow:
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: 30, weight: .bold))
                        .foregroundStyle(skydiveGradient)
                        .shadow(color: ZeusTheme.obsidianNight.opacity(0.85), radius: 6)
                        .scaleEffect(1.0 + (0.06 * pulse))

                case .callout:
                    Circle()
                        .stroke(ZeusTheme.guide.opacity(haloOpacity), lineWidth: 4)
                        .frame(width: 44 * haloScale, height: 44 * haloScale)
                    Circle()
                        .stroke(skydiveGradient, lineWidth: 2.5)
                        .frame(width: 34, height: 34)
                    Circle()
                        .fill(ZeusTheme.electricGold)
                        .frame(width: 8, height: 8)
                }
            }

            if !annotation.label.isEmpty {
                HStack(spacing: 6) {
                    Text("GUIDE")
                        .font(.system(size: 9, weight: .heavy, design: .rounded))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(ZeusTheme.guide))
                        .foregroundStyle(ZeusTheme.obsidianNight)

                    Text(annotation.label)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(ZeusTheme.textPrimary)
                        .lineLimit(2)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(ZeusTheme.obsidianGlass)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(skydiveGradient, lineWidth: 1.25)
                )
                .shadow(color: .black.opacity(0.45), radius: 10, y: 4)
            }
        }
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
        let clampedX = min(max(logicalX, 12), max(12, Double(size.width) - 12))
        let clampedY = min(max(logicalY, 12), max(12, Double(size.height) - 12))
        return CGPoint(x: clampedX, y: clampedY)
    }
}
