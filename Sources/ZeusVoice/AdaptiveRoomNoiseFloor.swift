import Foundation

/// Rolling 3-second quietest-floor tracker inspired by OsmoDive `RoomEar.swift` (MIT).
/// Prevents fans, AC hum, or background videos starting mid-sentence from locking VAD open.
public struct AdaptiveRoomNoiseFloor: Sendable, Equatable {
    private var bucketMs: Int = 0
    private var bucketWeightedSum: Float = 0
    private var recentBuckets: [Float] = []
    private let maxBuckets: Int = 60 // 60 × 50ms = 3.0s rolling window
    private let minLearnedBuckets: Int = 4 // 200ms room learning period
    public private(set) var loudestPeak: Float = 0

    public init() {}

    public var isLearned: Bool {
        recentBuckets.count >= minLearnedBuckets
    }

    /// Quietest 50ms average seen within the last 3 seconds.
    public var floorRMS: Float {
        recentBuckets.min() ?? 0
    }

    public mutating func observe(rms: Float, durationMs: Int) {
        let clampedRMS = max(0, rms)
        let ms = max(1, durationMs)
        bucketWeightedSum += clampedRMS * Float(ms)
        bucketMs += ms
        loudestPeak = max(clampedRMS, loudestPeak * 0.998)

        while bucketMs >= 50 {
            let avg = bucketWeightedSum / Float(bucketMs)
            recentBuckets.append(avg)
            if recentBuckets.count > maxBuckets {
                recentBuckets.removeFirst()
            }
            bucketWeightedSum = 0
            bucketMs = 0
        }
    }

    public mutating func reset() {
        bucketMs = 0
        bucketWeightedSum = 0
        recentBuckets.removeAll()
        loudestPeak = 0
    }

    /// Effective onset threshold combining the configured minimum with 3× the room noise floor.
    public func effectiveStartThreshold(base: Float) -> Float {
        guard isLearned else { return base }
        return max(base, floorRMS * 3.0)
    }

    /// Effective continuation threshold combining configured minimum, 1.8× room floor, and 10% peak.
    public func effectiveContinueThreshold(base: Float) -> Float {
        guard isLearned else { return base }
        return max(base, floorRMS * 1.8, loudestPeak * 0.10)
    }
}
