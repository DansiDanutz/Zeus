import AppKit
import CoreGraphics
import Foundation
import QuartzCore

public struct ZeusFlightTrailDot: Identifiable, Sendable, Equatable {
    public let id: Int
    public let point: CGPoint
    public let opacity: Double
    public let scale: CGFloat

    public init(id: Int, point: CGPoint, opacity: Double, scale: CGFloat) {
        self.id = id
        self.point = point
        self.opacity = opacity
        self.scale = scale
    }
}

public struct ZeusFlightSample: Sendable, Equatable {
    public let point: CGPoint
    public let tiltDegrees: Double
    public let trail: [ZeusFlightTrailDot]
    public let progress: Double
    public let isFinished: Bool

    public init(
        point: CGPoint,
        tiltDegrees: Double,
        trail: [ZeusFlightTrailDot],
        progress: Double,
        isFinished: Bool
    ) {
        self.point = point
        self.tiltDegrees = tiltDegrees
        self.trail = trail
        self.progress = progress
        self.isFinished = isFinished
    }
}

/// Freefall-style upward-arc quadratic Bezier flight planner with cubic easing,
/// velocity-driven banking tilt (±24° max), and 6 glowing trail samples.
public struct ZeusFlight: Sendable, Equatable {
    public static let maxBankTiltDegrees: Double = 24.0
    public static let trailDotCount: Int = 6

    public let from: CGPoint
    public let to: CGPoint
    public let control: CGPoint
    public let startTime: CFTimeInterval
    public let duration: CFTimeInterval

    public init(
        from: CGPoint,
        to: CGPoint,
        startTime: CFTimeInterval = CACurrentMediaTime(),
        duration: CFTimeInterval? = nil,
        reduceMotion: Bool = false
    ) {
        self.from = from
        self.to = to
        self.startTime = startTime

        let dx = to.x - from.x
        let dy = to.y - from.y
        let distance = hypot(dx, dy)

        // Upward arc in SwiftUI top-left coordinates lifts control point toward smaller Y.
        let arcLift = reduceMotion ? 0.0 : min(190.0, max(32.0, distance * 0.28))
        let midX = (from.x + to.x) * 0.5
        let liftedY = max(18.0, min(from.y, to.y) - arcLift)
        self.control = CGPoint(x: midX, y: liftedY)

        if let duration {
            self.duration = max(0.01, duration)
        } else if reduceMotion || distance < 4.0 {
            self.duration = 0.01
        } else {
            self.duration = min(0.58, max(0.24, 0.20 + Double(distance) / 2200.0))
        }
    }

    /// Cubic ease-in-out curve in [0, 1].
    public static func easeInOutCubic(_ t: Double) -> Double {
        let clamped = min(1.0, max(0.0, t))
        if clamped < 0.5 {
            return 4.0 * clamped * clamped * clamped
        }
        let inv = -2.0 * clamped + 2.0
        return 1.0 - (inv * inv * inv) / 2.0
    }

    /// Derivative of `easeInOutCubic` with respect to normalized time `t`.
    public static func easeInOutCubicDerivative(_ t: Double) -> Double {
        let clamped = min(1.0, max(0.0, t))
        if clamped < 0.5 {
            return 12.0 * clamped * clamped
        }
        let oneMinusT = 1.0 - clamped
        return 12.0 * oneMinusT * oneMinusT
    }

    /// Evaluates point on quadratic Bezier curve at parameter `u` in [0, 1].
    public func point(at u: Double) -> CGPoint {
        let clamped = CGFloat(min(1.0, max(0.0, u)))
        let oneMinus = 1.0 - clamped
        let a = oneMinus * oneMinus
        let b = 2.0 * oneMinus * clamped
        let c = clamped * clamped
        return CGPoint(
            x: a * from.x + b * control.x + c * to.x,
            y: a * from.y + b * control.y + c * to.y
        )
    }

    /// Evaluates tangent vector dP/du on quadratic Bezier curve at `u`.
    public func tangent(at u: Double) -> CGVector {
        let clamped = CGFloat(min(1.0, max(0.0, u)))
        let oneMinus = 1.0 - clamped
        let dx = 2.0 * oneMinus * (control.x - from.x) + 2.0 * clamped * (to.x - control.x)
        let dy = 2.0 * oneMinus * (control.y - from.y) + 2.0 * clamped * (to.y - control.y)
        return CGVector(dx: dx, dy: dy)
    }

    /// Samples position, banking tilt (±24° max), and 6 glowing trail dots at timestamp `now`.
    public func sample(at now: CFTimeInterval) -> ZeusFlightSample {
        let rawT = duration > 0 ? (now - startTime) / duration : 1.0
        let t = min(1.0, max(0.0, rawT))
        let u = Self.easeInOutCubic(t)
        let currentPoint = point(at: u)

        if t >= 1.0 {
            return ZeusFlightSample(
                point: to,
                tiltDegrees: 0.0,
                trail: [],
                progress: 1.0,
                isFinished: true
            )
        }

        // Velocity banking tilt: lean smoothly into horizontal speed, clamped strictly to ±24 deg.
        let duDt = Self.easeInOutCubicDerivative(t)
        let tang = tangent(at: u)
        let vx = Double(tang.dx) * duDt / max(0.08, duration)
        let rawTilt = Self.maxBankTiltDegrees * tanh(vx / 1100.0)
        let clampedTilt = min(Self.maxBankTiltDegrees, max(-Self.maxBankTiltDegrees, rawTilt))

        // 6 trailing glowing samples slightly behind head along the quadratic arc.
        let tailFade = t < 0.74 ? 1.0 : max(0.0, (1.0 - t) / 0.26)
        let headRamp = min(1.0, t / 0.14)
        let trailGain = tailFade * headRamp

        var trailDots: [ZeusFlightTrailDot] = []
        trailDots.reserveCapacity(Self.trailDotCount)
        if trailGain > 0.02 {
            for idx in 1...Self.trailDotCount {
                let lagT = max(0.0, t - Double(idx) * 0.046)
                let lagU = Self.easeInOutCubic(lagT)
                let dotPoint = point(at: lagU)
                let falloff = pow(0.75, Double(idx - 1))
                let opacity = trailGain * 0.78 * falloff
                let scale = CGFloat(max(0.36, 1.0 - Double(idx - 1) * 0.115))
                trailDots.append(
                    ZeusFlightTrailDot(
                        id: idx,
                        point: dotPoint,
                        opacity: opacity,
                        scale: scale
                    )
                )
            }
        }

        return ZeusFlightSample(
            point: currentPoint,
            tiltDegrees: clampedTilt,
            trail: trailDots,
            progress: t,
            isFinished: false
        )
    }
}

public enum ZeusBuddyState: String, Sendable, Equatable {
    case hidden
    case listening
    case thinking
    case acting
    case waiting
    case done
    case error
}

/// Damped spring used when the companion/artwork lands in the Dock
/// (Skydive dock pull-flight + spring landing parity).
public struct ZeusDockSpring: Sendable, Equatable {
    public let startTime: CFTimeInterval
    public let stiffness: Double
    public let damping: Double

    public init(
        startTime: CFTimeInterval = CACurrentMediaTime(),
        stiffness: Double = 180.0,
        damping: Double = 14.0
    ) {
        self.startTime = startTime
        self.stiffness = max(1.0, stiffness)
        self.damping = max(0.0, damping)
    }

    /// Step response of a damped harmonic oscillator; overshoots > 1.0 on underdamped landings.
    public func value(at now: CFTimeInterval) -> Double {
        let t = max(0.0, now - startTime)
        let omega = sqrt(stiffness)
        let zeta = damping / (2.0 * sqrt(stiffness))
        if zeta >= 1.0 {
            // Critically/over-damped: clean exponential approach, no bounce.
            let decay = exp(-omega * t)
            return 1.0 - decay * (1.0 + omega * t * (zeta - 1.0))
        }
        let omegaD = omega * sqrt(1.0 - zeta * zeta)
        let decay = exp(-zeta * omega * t)
        return 1.0 - decay * (cos(omegaD * t) + (zeta * omega / omegaD) * sin(omegaD * t))
    }

    public func sample(at now: CFTimeInterval) -> (progress: Double, offsetY: CGFloat, scale: CGFloat, isSettled: Bool) {
        let t = max(0.0, now - startTime)
        let progress = value(at: now)
        let offsetY = CGFloat((1.0 - progress) * 26.0)
        let scale = CGFloat(0.72 + 0.28 * progress)
        let velocitySample = abs(value(at: now + 0.01) - progress) / 0.01
        let isSettled = t > 0.45 && abs(1.0 - progress) < 0.01 && velocitySample < 0.05
        return (progress, offsetY, scale, isSettled)
    }
}

/// Animated Dock artwork states layered on top of the spring landing.
public enum DockArtworkState: String, Sendable, Equatable, CaseIterable {
    case idle
    case pulling
    case flying
    case landed
    case bouncing
    case complete

    public var symbolName: String {
        switch self {
        case .idle: "sparkles"
        case .pulling: "hand.draw.fill"
        case .flying: "bolt.fill"
        case .landed: "bolt.circle.fill"
        case .bouncing: "bolt.circle"
        case .complete: "checkmark.circle.fill"
        }
    }

    public var artworkScale: CGFloat {
        switch self {
        case .idle: 1.0
        case .pulling: 1.12
        case .flying: 1.24
        case .landed: 0.94
        case .bouncing: 1.08
        case .complete: 1.0
        }
    }
}

/// 60fps companion flight & aura state model.
/// Runs its `Timer` ONLY while flying, listening, thinking, acting, waiting, or rippling (0% idle CPU).
@MainActor
public final class ZeusBuddyModel: ObservableObject {
    @Published public private(set) var state: ZeusBuddyState = .hidden
    @Published public private(set) var position: CGPoint = CGPoint(x: 720, y: 88)
    @Published public private(set) var tiltDegrees: Double = 0.0
    @Published public private(set) var trail: [ZeusFlightTrailDot] = []
    @Published public var activeVerb: String = ""
    @Published public private(set) var micLevel: Float = 0.0
    @Published public private(set) var phase: Double = 0.0
    @Published public private(set) var rippleCenter: CGPoint? = nil
    @Published public private(set) var rippleProgress: Double = 0.0
    @Published public private(set) var isVisible: Bool = false
    @Published public private(set) var isFlying: Bool = false

    nonisolated(unsafe) private var frameTimer: Timer?
    nonisolated(unsafe) private var accessibilityObserver: NSObjectProtocol?
    private var activeFlight: ZeusFlight?
    private var rippleStartTime: CFTimeInterval?
    private let rippleDuration: CFTimeInterval = 0.44
    private var lastTickTime: CFTimeInterval = CACurrentMediaTime()
    private var autoHideTask: Task<Void, Never>?

    private let reduceMotionProvider: @MainActor () -> Bool

    public init(
        reduceMotionProvider: @escaping @MainActor () -> Bool = { ZeusTheme.shouldReduceMotion }
    ) {
        self.reduceMotionProvider = reduceMotionProvider
        accessibilityObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.syncTimerState()
            }
        }
    }

    deinit {
        frameTimer?.invalidate()
        frameTimer = nil
        if let accessibilityObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(accessibilityObserver)
        }
    }

    public var isTimerRunning: Bool {
        frameTimer != nil
    }

    // MARK: - Public Controls

    public func fly(to target: CGPoint, verb: String = "") {
        autoHideTask?.cancel()
        autoHideTask = nil

        let now = CACurrentMediaTime()
        let startPoint = isVisible ? position : defaultTopCenterAnchor()
        let flight = ZeusFlight(
            from: startPoint,
            to: target,
            startTime: now,
            reduceMotion: reduceMotionProvider()
        )
        activeFlight = flight
        state = .acting
        isVisible = true
        isFlying = !flight.sample(at: now).isFinished
        if !verb.isEmpty {
            activeVerb = verb
        }

        if !isFlying {
            position = target
            tiltDegrees = 0
            trail = []
            activeFlight = nil
        } else {
            position = startPoint
        }
        syncTimerState()
    }

    public func ripple(at point: CGPoint) {
        rippleCenter = point
        rippleProgress = 0.0
        rippleStartTime = CACurrentMediaTime()
        syncTimerState()
    }

    public func setListening(active: Bool, level: Float = 0.0) {
        let clampedLevel = min(1.0, max(0.0, level))
        if active {
            autoHideTask?.cancel()
            autoHideTask = nil
            micLevel = clampedLevel
            if !isVisible {
                position = defaultTopCenterAnchor()
                isVisible = true
            }
            if state == .hidden || state == .done || state == .error || state == .listening {
                state = .listening
                if activeVerb.isEmpty || activeVerb == "Done" || activeVerb == "Error" {
                    activeVerb = "Listening"
                }
            }
            syncTimerState()
        } else {
            micLevel = 0.0
            if state == .listening {
                hide()
            } else {
                syncTimerState()
            }
        }
    }

    public func setThinking(verb: String = "Thinking…") {
        autoHideTask?.cancel()
        autoHideTask = nil
        if !isVisible {
            position = defaultTopCenterAnchor()
            isVisible = true
        }
        state = .thinking
        activeVerb = verb
        syncTimerState()
    }

    public func setWaiting(verb: String = "Waiting…") {
        autoHideTask?.cancel()
        autoHideTask = nil
        if !isVisible {
            position = defaultTopCenterAnchor()
            isVisible = true
        }
        state = .waiting
        activeVerb = verb
        syncTimerState()
    }

    public func setDone(ok: Bool = true, verb: String = "") {
        autoHideTask?.cancel()
        activeFlight = nil
        isFlying = false
        tiltDegrees = 0.0
        trail = []

        if !isVisible {
            position = defaultTopCenterAnchor()
            isVisible = true
        }
        state = ok ? .done : .error
        activeVerb = verb.isEmpty ? (ok ? "Done" : "Error") : verb
        syncTimerState()

        autoHideTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1900))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self else { return }
                if self.state == .done || self.state == .error {
                    self.hide()
                }
            }
        }
    }

    public func hide() {
        autoHideTask?.cancel()
        autoHideTask = nil
        activeFlight = nil
        rippleStartTime = nil
        rippleCenter = nil
        rippleProgress = 0.0
        isFlying = false
        isVisible = false
        tiltDegrees = 0.0
        trail = []
        activeVerb = ""
        micLevel = 0.0
        state = .hidden
        stopTimer()
    }

    // MARK: - 60fps Timer Lifecycle (0% Idle CPU)

    private var currentTimerInterval: TimeInterval = 0

    private var needsAnimationTimer: Bool {
        if activeFlight != nil || rippleStartTime != nil {
            return true
        }
        if reduceMotionProvider() {
            return false
        }
        switch state {
        case .listening, .thinking, .acting:
            return true
        case .waiting, .hidden, .done, .error:
            return false
        }
    }

    private var desiredTimerInterval: TimeInterval {
        (activeFlight != nil || rippleStartTime != nil) ? (1.0 / 60.0) : (1.0 / 20.0)
    }

    private func syncTimerState() {
        if needsAnimationTimer {
            startTimerIfNeeded()
        } else {
            stopTimer()
        }
    }

    private func startTimerIfNeeded() {
        let interval = desiredTimerInterval
        if frameTimer != nil, abs(currentTimerInterval - interval) < 0.001 {
            return
        }
        stopTimer()
        currentTimerInterval = interval
        lastTickTime = CACurrentMediaTime()
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.tick()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        frameTimer = timer
    }

    private func stopTimer() {
        frameTimer?.invalidate()
        frameTimer = nil
        currentTimerInterval = 0
    }

    private func tick() {
        let now = CACurrentMediaTime()
        let dt = min(0.05, max(0.001, now - lastTickTime))
        lastTickTime = now

        if !reduceMotionProvider() {
            phase = (phase + dt * 2.2).truncatingRemainder(dividingBy: 1000.0)
        }

        if let flight = activeFlight {
            let sample = flight.sample(at: now)
            position = sample.point
            tiltDegrees = sample.tiltDegrees
            trail = sample.trail
            if sample.isFinished {
                activeFlight = nil
                isFlying = false
                tiltDegrees = 0.0
                trail = []
            }
        } else if abs(tiltDegrees) > 0.05 {
            tiltDegrees *= 0.80
            if abs(tiltDegrees) <= 0.05 {
                tiltDegrees = 0.0
            }
        }

        if let rippleStart = rippleStartTime {
            let p = (now - rippleStart) / rippleDuration
            if p >= 1.0 {
                rippleStartTime = nil
                rippleCenter = nil
                rippleProgress = 0.0
            } else {
                rippleProgress = max(0.0, p)
            }
        }

        syncTimerState()
    }

    private func defaultTopCenterAnchor() -> CGPoint {
        let screen = NSScreen.main?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        return CGPoint(x: screen.width * 0.5, y: 84.0)
    }
}
