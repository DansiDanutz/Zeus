import Foundation

public struct TokenUsage: Codable, Sendable, Equatable {
    public var inputTokens: Int
    public var cachedTokens: Int
    public var outputTokens: Int

    public static let zero = TokenUsage(inputTokens: 0, cachedTokens: 0, outputTokens: 0)

    public init(inputTokens: Int = 0, cachedTokens: Int = 0, outputTokens: Int = 0) {
        self.inputTokens = max(0, inputTokens)
        self.cachedTokens = max(0, cachedTokens)
        self.outputTokens = max(0, outputTokens)
    }

    public var totalTokens: Int { inputTokens + outputTokens }

    public var cacheHitPercent: Int {
        guard inputTokens > 0, cachedTokens > 0 else { return 0 }
        return min(100, Int(((Double(cachedTokens) / Double(inputTokens)) * 100.0).rounded()))
    }

    public mutating func add(_ other: TokenUsage) {
        inputTokens += max(0, other.inputTokens)
        cachedTokens += max(0, other.cachedTokens)
        outputTokens += max(0, other.outputTokens)
    }

    public var formattedSummary: String {
        guard totalTokens > 0 else { return "" }
        if cachedTokens > 0 {
            return "\(inputTokens) in (\(cacheHitPercent)% cached) · \(outputTokens) out"
        }
        return "\(inputTokens) in · \(outputTokens) out"
    }
}

/// Per-step end-to-end latency breakdown from frame capture to post-action settle.
public struct LatencyTrace: Codable, Sendable, Equatable {
    public var step: Int
    public var frameEpoch: UInt64
    public var captureMs: Double
    public var diffMs: Double
    public var encodeMs: Double
    public var requestBuildMs: Double
    public var ttftMs: Double?
    public var firstActionMs: Double?
    public var safetyMs: Double
    public var dispatchMs: Double
    public var settledChangeMs: Double
    public var totalStepMs: Double
    public var promptTokens: Int
    public var cachedTokens: Int
    public var outputTokens: Int
    public var usedFastPath: Bool
    public var modelUsed: String

    public init(
        step: Int,
        frameEpoch: UInt64 = 0,
        captureMs: Double = 0,
        diffMs: Double = 0,
        encodeMs: Double = 0,
        requestBuildMs: Double = 0,
        ttftMs: Double? = nil,
        firstActionMs: Double? = nil,
        safetyMs: Double = 0,
        dispatchMs: Double = 0,
        settledChangeMs: Double = 0,
        totalStepMs: Double = 0,
        promptTokens: Int = 0,
        cachedTokens: Int = 0,
        outputTokens: Int = 0,
        usedFastPath: Bool = false,
        modelUsed: String = ""
    ) {
        self.step = step
        self.frameEpoch = frameEpoch
        self.captureMs = max(0, captureMs)
        self.diffMs = max(0, diffMs)
        self.encodeMs = max(0, encodeMs)
        self.requestBuildMs = max(0, requestBuildMs)
        self.ttftMs = ttftMs
        self.firstActionMs = firstActionMs
        self.safetyMs = max(0, safetyMs)
        self.dispatchMs = max(0, dispatchMs)
        self.settledChangeMs = max(0, settledChangeMs)
        self.totalStepMs = max(0, totalStepMs)
        self.promptTokens = max(0, promptTokens)
        self.cachedTokens = max(0, cachedTokens)
        self.outputTokens = max(0, outputTokens)
        self.usedFastPath = usedFastPath
        self.modelUsed = modelUsed
    }

    public var cacheHitPercent: Int {
        guard promptTokens > 0, cachedTokens > 0 else { return 0 }
        return min(100, Int(((Double(cachedTokens) / Double(promptTokens)) * 100.0).rounded()))
    }
}

public struct LatencyStats: Codable, Sendable, Equatable {
    public let count: Int
    public let min: Double
    public let p50: Double
    public let p95: Double
    public let max: Double
    public let mean: Double

    public static let empty = LatencyStats(count: 0, min: 0, p50: 0, p95: 0, max: 0, mean: 0)

    public init(count: Int, min: Double, p50: Double, p95: Double, max: Double, mean: Double) {
        self.count = count
        self.min = min
        self.p50 = p50
        self.p95 = p95
        self.max = max
        self.mean = mean
    }

    public static func summarize(_ samples: [Double]) -> LatencyStats {
        let valid = samples.filter { $0.isFinite && $0 >= 0 }.sorted()
        guard let first = valid.first, let last = valid.last else {
            return .empty
        }
        let sum = valid.reduce(0, +)
        return LatencyStats(
            count: valid.count,
            min: first,
            p50: percentile(0.50, inSorted: valid),
            p95: percentile(0.95, inSorted: valid),
            max: last,
            mean: sum / Double(valid.count)
        )
    }

    private static func percentile(_ p: Double, inSorted sorted: [Double]) -> Double {
        guard sorted.count > 1 else { return sorted.first ?? 0 }
        let clamped = Swift.min(1.0, Swift.max(0.0, p))
        let pos = clamped * Double(sorted.count - 1)
        let lower = Int(floor(pos))
        let upper = Int(ceil(pos))
        if lower == upper {
            return sorted[lower]
        }
        let fraction = pos - Double(lower)
        return sorted[lower] + (sorted[upper] - sorted[lower]) * fraction
    }
}

public extension ContinuousClock.Instant {
    var elapsedMilliseconds: Double {
        let elapsed = duration(to: .now)
        return max(
            0.0,
            Double(elapsed.components.seconds) * 1000.0 +
                Double(elapsed.components.attoseconds) / 1_000_000_000_000_000.0
        )
    }
}
