import AppKit
import QuartzCore
import SwiftUI

/// Pure policy helpers for GPU-composited conic border glow animations.
public enum ConicBorderGlowPolicy {
    public static func shouldAnimate(
        isPaused: Bool,
        reduceMotion: Bool,
        windowVisible: Bool
    ) -> Bool {
        !isPaused && !reduceMotion && windowVisible
    }

    /// Clamps mic level to `[0, 1]` and quantizes to `0.05` steps so quiet room
    /// jitter does not force continuous `CAShapeLayer` mask geometry commits.
    public static func quantizedMicLevel(_ level: Float) -> CGFloat {
        let clamped = min(1.0, max(0.0, Double(level)))
        return CGFloat((clamped * 20.0).rounded() / 20.0)
    }
}

/// AppKit view hosting GPU-composited `CAGradientLayer(type: .conic)` borders masked
/// by `CAShapeLayer` rounded-rect strokes. Replaces CPU-rasterized SwiftUI conic gradients
/// + `TimelineView` + `.blur(...)` passes so steady-state rotation runs on CoreAnimation / GPU.
public final class ConicBorderGlowNSView: NSView {
    private static let sweepAnimationKey = "zeus.conic.sweep"

    private let haloContainer = CALayer()
    private let haloMask = CAShapeLayer()
    public let haloGradientLayer = CAGradientLayer()

    private let borderContainer = CALayer()
    private let borderMask = CAShapeLayer()
    public let primaryGradientLayer = CAGradientLayer()

    private nonisolated(unsafe) var occlusionObserver: NSObjectProtocol?

    private var currentColors: [CGColor] = []
    private var currentCornerRadius: CGFloat = 18.0
    private var currentLineWidth: CGFloat = 2.0
    private var currentHaloWidth: CGFloat = 0.0
    private var currentHaloOpacity: Float = 0.30
    private var currentRotationPeriod: Double = 5.5
    private var currentAnimated: Bool = false
    private var appliedRotationPeriod: Double?
    private var lastBoundsSize: CGSize = .zero

    public override var isOpaque: Bool { false }

    public var hasActiveRotationAnimation: Bool {
        primaryGradientLayer.animation(forKey: Self.sweepAnimationKey) != nil
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configureLayers()
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureLayers()
    }

    deinit {
        if let occlusionObserver {
            NotificationCenter.default.removeObserver(occlusionObserver)
        }
    }

    private func configureLayers() {
        wantsLayer = true
        layerContentsRedrawPolicy = .never

        guard let root = layer else { return }
        root.isOpaque = false
        root.backgroundColor = NSColor.clear.cgColor

        haloMask.fillColor = nil
        haloMask.strokeColor = NSColor.black.cgColor
        haloMask.lineJoin = .round
        haloGradientLayer.type = .conic
        haloGradientLayer.startPoint = CGPoint(x: 0.5, y: 0.5)
        haloGradientLayer.endPoint = CGPoint(x: 1.0, y: 0.5)
        haloContainer.mask = haloMask
        haloContainer.addSublayer(haloGradientLayer)
        haloContainer.isHidden = true
        root.addSublayer(haloContainer)

        borderMask.fillColor = nil
        borderMask.strokeColor = NSColor.black.cgColor
        borderMask.lineJoin = .round
        primaryGradientLayer.type = .conic
        primaryGradientLayer.startPoint = CGPoint(x: 0.5, y: 0.5)
        primaryGradientLayer.endPoint = CGPoint(x: 1.0, y: 0.5)
        borderContainer.mask = borderMask
        borderContainer.addSublayer(primaryGradientLayer)
        root.addSublayer(borderContainer)
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let occlusionObserver {
            NotificationCenter.default.removeObserver(occlusionObserver)
            self.occlusionObserver = nil
        }
        if let window {
            occlusionObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didChangeOcclusionStateNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.syncAnimationState()
                }
            }
        }
        syncAnimationState()
    }

    public override func layout() {
        super.layout()
        guard bounds.size != lastBoundsSize else { return }
        lastBoundsSize = bounds.size
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        updateGeometry()
        CATransaction.commit()
    }

    public func apply(
        colors: [NSColor],
        cornerRadius: CGFloat,
        lineWidth: CGFloat,
        haloWidth: CGFloat = 0,
        haloOpacity: Double = 0.30,
        rotationPeriod: Double = 5.5,
        animated: Bool
    ) {
        let resolvedColors = colors.map(\.cgColor)
        let clampedCorner = max(0.0, cornerRadius)
        let clampedLine = max(0.5, lineWidth)
        let clampedHalo = max(0.0, haloWidth)
        let clampedOpacity = Float(min(1.0, max(0.0, haloOpacity)))
        let clampedPeriod = max(0.25, rotationPeriod)

        let colorsChanged = !colorsEqual(currentColors, resolvedColors)
        let geometryChanged =
            abs(currentCornerRadius - clampedCorner) > 0.01
            || abs(currentLineWidth - clampedLine) > 0.01
            || abs(currentHaloWidth - clampedHalo) > 0.01
            || bounds.size != lastBoundsSize
        let opacityChanged = abs(currentHaloOpacity - clampedOpacity) > 0.005
        let animationChanged =
            currentAnimated != animated
            || abs(currentRotationPeriod - clampedPeriod) > 0.01

        guard colorsChanged || geometryChanged || opacityChanged || animationChanged else {
            return
        }

        currentColors = resolvedColors
        currentCornerRadius = clampedCorner
        currentLineWidth = clampedLine
        currentHaloWidth = clampedHalo
        currentHaloOpacity = clampedOpacity
        currentRotationPeriod = clampedPeriod
        currentAnimated = animated

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        if colorsChanged {
            primaryGradientLayer.colors = resolvedColors
            haloGradientLayer.colors = resolvedColors
        }
        if opacityChanged || geometryChanged {
            haloContainer.opacity = clampedOpacity
            haloContainer.isHidden = clampedHalo <= 0.01
        }
        if geometryChanged {
            lastBoundsSize = bounds.size
            updateGeometry()
        }

        CATransaction.commit()

        if animationChanged {
            syncAnimationState()
        }
    }

    private func updateGeometry() {
        let rect = bounds
        guard rect.width > 0, rect.height > 0 else { return }

        let diag = ceil(hypot(rect.width, rect.height)) + 4.0
        let gradBounds = CGRect(x: 0, y: 0, width: diag, height: diag)
        let center = CGPoint(x: rect.midX, y: rect.midY)

        borderContainer.frame = rect
        borderMask.frame = rect
        borderMask.lineWidth = currentLineWidth
        borderMask.path = strokePath(in: rect, lineWidth: currentLineWidth, cornerRadius: currentCornerRadius)
        primaryGradientLayer.bounds = gradBounds
        primaryGradientLayer.position = center

        haloContainer.frame = rect
        haloMask.frame = rect
        haloContainer.isHidden = currentHaloWidth <= 0.01
        if currentHaloWidth > 0.01 {
            haloMask.lineWidth = currentHaloWidth
            haloMask.path = strokePath(in: rect, lineWidth: currentHaloWidth, cornerRadius: currentCornerRadius)
            haloGradientLayer.bounds = gradBounds
            haloGradientLayer.position = center
        }
    }

    private func strokePath(in rect: CGRect, lineWidth: CGFloat, cornerRadius: CGFloat) -> CGPath {
        let insetRect = rect.insetBy(dx: lineWidth * 0.5, dy: lineWidth * 0.5)
        let clampedR = min(cornerRadius, min(insetRect.width, insetRect.height) * 0.5)
        if clampedR <= 0.0 {
            return CGPath(rect: insetRect, transform: nil)
        }
        return CGPath(
            roundedRect: insetRect,
            cornerWidth: clampedR,
            cornerHeight: clampedR,
            transform: nil
        )
    }

    private func syncAnimationState() {
        let windowVisible = window?.occlusionState.contains(.visible) ?? true
        let shouldRun = ConicBorderGlowPolicy.shouldAnimate(
            isPaused: !currentAnimated,
            reduceMotion: false,
            windowVisible: windowVisible
        )

        if shouldRun {
            let needsReplace =
                primaryGradientLayer.animation(forKey: Self.sweepAnimationKey) == nil
                || appliedRotationPeriod != currentRotationPeriod
            if needsReplace {
                let sweep = makeSweepAnimation(duration: currentRotationPeriod)
                primaryGradientLayer.add(sweep, forKey: Self.sweepAnimationKey)
                if !haloContainer.isHidden {
                    haloGradientLayer.add(makeSweepAnimation(duration: currentRotationPeriod), forKey: Self.sweepAnimationKey)
                } else {
                    haloGradientLayer.removeAnimation(forKey: Self.sweepAnimationKey)
                }
                appliedRotationPeriod = currentRotationPeriod
            } else if !haloContainer.isHidden, haloGradientLayer.animation(forKey: Self.sweepAnimationKey) == nil {
                haloGradientLayer.add(makeSweepAnimation(duration: currentRotationPeriod), forKey: Self.sweepAnimationKey)
            } else if haloContainer.isHidden {
                haloGradientLayer.removeAnimation(forKey: Self.sweepAnimationKey)
            }
        } else {
            primaryGradientLayer.removeAnimation(forKey: Self.sweepAnimationKey)
            haloGradientLayer.removeAnimation(forKey: Self.sweepAnimationKey)
            appliedRotationPeriod = nil
        }
    }

    private func makeSweepAnimation(duration: Double) -> CABasicAnimation {
        let anim = CABasicAnimation(keyPath: "transform.rotation.z")
        anim.fromValue = 0.0
        anim.toValue = Double.pi * 2.0
        anim.duration = duration
        anim.repeatCount = .infinity
        anim.isRemovedOnCompletion = false
        return anim
    }

    private func colorsEqual(_ lhs: [CGColor], _ rhs: [CGColor]) -> Bool {
        guard lhs.count == rhs.count else { return false }
        for (a, b) in zip(lhs, rhs) where a != b {
            return false
        }
        return true
    }
}

/// SwiftUI wrapper around `ConicBorderGlowNSView`.
public struct ConicBorderGlowView: NSViewRepresentable {
    public let colors: [NSColor]
    public let cornerRadius: CGFloat
    public let lineWidth: CGFloat
    public let haloWidth: CGFloat
    public let haloOpacity: Double
    public let rotationPeriod: Double
    public let animated: Bool

    public init(
        colors: [NSColor],
        cornerRadius: CGFloat,
        lineWidth: CGFloat,
        haloWidth: CGFloat = 0,
        haloOpacity: Double = 0.30,
        rotationPeriod: Double = 5.5,
        animated: Bool
    ) {
        self.colors = colors
        self.cornerRadius = cornerRadius
        self.lineWidth = lineWidth
        self.haloWidth = haloWidth
        self.haloOpacity = haloOpacity
        self.rotationPeriod = rotationPeriod
        self.animated = animated
    }

    public func makeNSView(context: Context) -> ConicBorderGlowNSView {
        let view = ConicBorderGlowNSView(frame: .zero)
        view.apply(
            colors: colors,
            cornerRadius: cornerRadius,
            lineWidth: lineWidth,
            haloWidth: haloWidth,
            haloOpacity: haloOpacity,
            rotationPeriod: rotationPeriod,
            animated: animated
        )
        return view
    }

    public func updateNSView(_ nsView: ConicBorderGlowNSView, context: Context) {
        nsView.apply(
            colors: colors,
            cornerRadius: cornerRadius,
            lineWidth: lineWidth,
            haloWidth: haloWidth,
            haloOpacity: haloOpacity,
            rotationPeriod: rotationPeriod,
            animated: animated
        )
    }
}
