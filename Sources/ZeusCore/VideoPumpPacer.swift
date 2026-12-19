import Foundation

/// Tracks whether the live multimodal video pump is keeping up with the model.
/// Implements Skydive's "The model has fallen too far behind the video"
/// back-pressure semantics with bounded, debounced notices.
public struct VideoPumpPacer: Sendable, Equatable {
    public let targetIntervalMs: Int
    public let behindThreshold: Int
    public let noticeCooldownFrames: Int

    public private(set) var consecutiveBehind: Int = 0
    public private(set) var totalFrames: Int = 0
    public private(set) var behindFrames: Int = 0
    public private(set) var noticesEmitted: Int = 0
    private var framesSinceNotice: Int = 0

    public init(targetIntervalMs: Int, behindThreshold: Int = 3, noticeCooldownFrames: Int = 10) {
        self.targetIntervalMs = max(1, targetIntervalMs)
        self.behindThreshold = max(1, behindThreshold)
        self.noticeCooldownFrames = max(1, noticeCooldownFrames)
    }

    public var isBehind: Bool {
        consecutiveBehind >= behindThreshold
    }

    /// Records how long one capture+send cycle took. Returns true on the frame
    /// where the pump first crosses the "fallen behind" threshold (and the
    /// notice cooldown has elapsed), so callers can log a single status line.
    public mutating func record(elapsedMs: Double) -> Bool {
        totalFrames += 1
        framesSinceNotice += 1
        let thresholdMs = Double(targetIntervalMs) * 1.75
        let wasBehind = isBehind
        if elapsedMs > thresholdMs {
            behindFrames += 1
            consecutiveBehind += 1
        } else {
            consecutiveBehind = 0
        }
        let isNowBehind = isBehind
        let crossed = isNowBehind && !wasBehind
        let cooldownElapsed = isNowBehind && wasBehind && framesSinceNotice >= noticeCooldownFrames
        guard crossed || cooldownElapsed else { return false }
        noticesEmitted += 1
        framesSinceNotice = 0
        return true
    }

    public mutating func reset() {
        consecutiveBehind = 0
        framesSinceNotice = 0
    }

    /// Delay before the next capture: the leftover interval, clamped to >= 1 ms.
    public func remainingDelayMs(elapsedMs: Double) -> Int {
        let remaining = Double(targetIntervalMs) - elapsedMs
        return max(1, Int(remaining.rounded()))
    }
}
