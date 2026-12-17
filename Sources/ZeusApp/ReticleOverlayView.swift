import AppKit
import SwiftUI
import ZeusCore

public struct ReticleOverlayView: View {
    @ObservedObject var controller: AppController
    private let gold = Color(red: 0.96, green: 0.72, blue: 0.18)

    public init(controller: AppController) {
        self.controller = controller
    }

    public var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                if controller.config.showSetOfMarksOverlay {
                    ForEach(controller.setOfMarksElements.prefix(40)) { element in
                        let pt = toViewPoint(logicalX: element.logicalCenterX, logicalY: element.logicalCenterY, in: geo.size)
                        Text("#\(element.elementID)")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.black.opacity(0.84)))
                            .overlay(Capsule().stroke(gold, lineWidth: 1))
                            .foregroundStyle(gold)
                            .position(pt)
                    }
                }

                ForEach(controller.annotations) { annotation in
                    let pt = toViewPoint(logicalX: annotation.logicalX, logicalY: annotation.logicalY, in: geo.size)
                    annotationShape(annotation)
                        .position(pt)
                }

                if let reticle = controller.reticleHighlight {
                    let pt = toViewPoint(logicalX: reticle.logicalX, logicalY: reticle.logicalY, in: geo.size)
                    ZStack {
                        Circle()
                            .stroke(gold, lineWidth: 2.5)
                            .frame(width: 44, height: 44)
                            .shadow(color: gold.opacity(0.6), radius: 8)
                        Circle()
                            .fill(gold)
                            .frame(width: 8, height: 8)
                        Text(reticle.label)
                            .font(.system(size: 12, weight: .semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Capsule().fill(Color.black.opacity(0.88)))
                            .overlay(Capsule().stroke(gold, lineWidth: 1))
                            .foregroundStyle(.white)
                            .offset(y: -36)
                    }
                    .position(pt)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private func annotationShape(_ annotation: ScreenAnnotation) -> some View {
        VStack(spacing: 6) {
            switch annotation.style {
            case .circle:
                Circle()
                    .stroke(gold, lineWidth: 3)
                    .frame(width: max(48, min(annotation.width, 220)), height: max(48, min(annotation.width, 220)))
                    .shadow(color: gold.opacity(0.55), radius: 10)
            case .box:
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(gold, lineWidth: 2.5)
                    .background(RoundedRectangle(cornerRadius: 10).fill(gold.opacity(0.10)))
                    .frame(width: max(60, min(annotation.width, 400)), height: max(32, min(annotation.height, 260)))
            case .arrow:
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 28, weight: .bold))
                    .foregroundStyle(gold)
                    .shadow(color: .black.opacity(0.5), radius: 6)
            case .callout:
                Circle()
                    .stroke(gold, lineWidth: 2.5)
                    .frame(width: 34, height: 34)
            }

            if !annotation.label.isEmpty {
                Text(annotation.label)
                    .font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color(red: 0.08, green: 0.10, blue: 0.15).opacity(0.92)))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(gold.opacity(0.8), lineWidth: 1))
                    .foregroundStyle(.white)
            }
        }
    }

    private func toViewPoint(logicalX: Double, logicalY: Double, in size: CGSize) -> CGPoint {
        let clampedX = min(max(logicalX, 12), max(12, Double(size.width) - 12))
        let clampedY = min(max(logicalY, 12), max(12, Double(size.height) - 12))
        return CGPoint(x: clampedX, y: clampedY)
    }
}
