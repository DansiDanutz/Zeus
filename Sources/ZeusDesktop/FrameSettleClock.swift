import Accelerate
import CoreGraphics
import Foundation
import ZeusCore

/// Ultra-fast 160x100 8-bit grayscale perceptual fingerprint for ScreenCaptureKit ring buffers.
/// Designed so full frame delta comparisons execute in well under 0.5 ms without encoding JPEG.
public enum FrameLumaFingerprint {
    public static let width: Int = 160
    public static let height: Int = 100
    public static let byteCount: Int = 16_000

    public static func compute(from image: CGImage) -> [UInt8] {
        var pixels = [UInt8](repeating: 0, count: byteCount)
        let colorSpace = CGColorSpaceCreateDeviceGray()
        pixels.withUnsafeMutableBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress,
                  let ctx = CGContext(
                      data: baseAddress,
                      width: width,
                      height: height,
                      bitsPerComponent: 8,
                      bytesPerRow: width,
                      space: colorSpace,
                      bitmapInfo: CGImageAlphaInfo.none.rawValue
                  ) else {
                return
            }
            ctx.interpolationQuality = .none
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return pixels
    }

    /// Computes normalized mean absolute luma difference in [0.0, 1.0] using hardware Accelerate/vDSP.
    public static func normalizedMeanAbsoluteDifference(_ a: [UInt8], _ b: [UInt8]) -> Double {
        let count = min(a.count, b.count)
        guard count > 0 else { return 1.0 }
        let chunkSize = 4_096
        let allocCount = min(count, chunkSize)
        var fa = [Float](repeating: 0, count: allocCount)
        var fb = [Float](repeating: 0, count: allocCount)
        var diff = [Float](repeating: 0, count: allocCount)
        var totalAbs: Float = 0

        a.withUnsafeBufferPointer { lhs in
            b.withUnsafeBufferPointer { rhs in
                guard let lhsBase = lhs.baseAddress, let rhsBase = rhs.baseAddress else { return }
                var offset = 0
                while offset < count {
                    let n = min(chunkSize, count - offset)
                    let len = vDSP_Length(n)
                    vDSP_vfltu8(lhsBase + offset, 1, &fa, 1, len)
                    vDSP_vfltu8(rhsBase + offset, 1, &fb, 1, len)
                    vDSP_vsub(&fb, 1, &fa, 1, &diff, 1, len)
                    vDSP_vabs(&diff, 1, &fa, 1, len)
                    var chunkSum: Float = 0
                    vDSP_sve(&fa, 1, &chunkSum, len)
                    totalAbs += chunkSum
                    offset += n
                }
            }
        }
        return Double(totalAbs) / (Double(count) * 255.0)
    }

    /// Detects whether all significant pixel deltas between two 160x100 luma frames form a single
    /// narrow vertical contiguous cursor/caret stroke (e.g., blinking text-box I-beam), while still
    /// treating a small square dot edit (4x4), disconnected glyph (e.g., dot + stem of 'i'), or
    /// broad low-contrast transition outside the caret box as real progress.
    public static func isCaretBlinkOnly(
        _ a: [UInt8],
        _ b: [UInt8],
        pixelDeltaThreshold: Int = 18,
        maxOutsideNormalizedMAD: Double = 0.002
    ) -> Bool {
        guard a.count == byteCount, b.count == byteCount else { return false }
        var minX = width
        var maxX = -1
        var minY = height
        var maxY = -1
        var changedCount = 0
        var totalAbsDelta = 0
        var rowHasChange = [Bool](repeating: false, count: height)

        for y in 0..<height {
            let rowOffset = y * width
            for x in 0..<width {
                let idx = rowOffset + x
                let delta = abs(Int(a[idx]) - Int(b[idx]))
                totalAbsDelta += delta
                if delta >= pixelDeltaThreshold {
                    changedCount += 1
                    rowHasChange[y] = true
                    if x < minX { minX = x }
                    if x > maxX { maxX = x }
                    if y < minY { minY = y }
                    if y > maxY { maxY = y }
                }
            }
        }
        guard changedCount > 0 else { return false }
        let boxW = maxX - minX + 1
        let boxH = maxY - minY + 1
        guard boxW <= 4 && boxH >= 4 && boxH <= 24 && boxH >= boxW * 2 else {
            return false
        }
        for y in minY...maxY where !rowHasChange[y] {
            return false
        }
        var boxAbsDelta = 0
        var changedMask = [Bool](repeating: false, count: boxW * boxH)
        var firstChangedIndex: Int?
        for y in minY...maxY {
            let rowOffset = y * width
            let localRow = (y - minY) * boxW
            for x in minX...maxX {
                let idx = rowOffset + x
                let delta = abs(Int(a[idx]) - Int(b[idx]))
                boxAbsDelta += delta
                if delta >= pixelDeltaThreshold {
                    let localIdx = localRow + (x - minX)
                    changedMask[localIdx] = true
                    if firstChangedIndex == nil {
                        firstChangedIndex = localIdx
                    }
                }
            }
        }
        let outsideAbsDelta = max(0, totalAbsDelta - boxAbsDelta)
        let outsidePixels = byteCount - (boxW * boxH)
        let outsideMAD = outsidePixels > 0
            ? Double(outsideAbsDelta) / (Double(outsidePixels) * 255.0)
            : 0.0
        guard outsideMAD <= maxOutsideNormalizedMAD, let startIdx = firstChangedIndex else {
            return false
        }

        // Require all changed pixels within the caret bounding box to form a single 8-connected
        // component so two disconnected vertical strokes (e.g., x=50 and x=53) are not suppressed.
        var visited = [Bool](repeating: false, count: boxW * boxH)
        var queue: [Int] = [startIdx]
        visited[startIdx] = true
        var head = 0
        while head < queue.count {
            let cur = queue[head]
            head += 1
            let cx = cur % boxW
            let cy = cur / boxW
            for dy in -1...1 {
                let ny = cy + dy
                guard ny >= 0, ny < boxH else { continue }
                for dx in -1...1 {
                    if dx == 0 && dy == 0 { continue }
                    let nx = cx + dx
                    guard nx >= 0, nx < boxW else { continue }
                    let nIdx = ny * boxW + nx
                    if changedMask[nIdx] && !visited[nIdx] {
                        visited[nIdx] = true
                        queue.append(nIdx)
                    }
                }
            }
        }
        return queue.count == changedCount
    }

    /// Returns `0.0` when the only change between two frames is a blinking text caret; otherwise
    /// returns `normalizedMeanAbsoluteDifference(_:_:)`.
    public static func effectiveMeanAbsoluteDifference(_ a: [UInt8], _ b: [UInt8]) -> Double {
        if isCaretBlinkOnly(a, b) {
            return 0.0
        }
        return normalizedMeanAbsoluteDifference(a, b)
    }

    /// Computes the fraction of tiles in a 4x4 grid (16 tiles of 40x25 pixels) whose normalized
    /// mean absolute luma difference meets or exceeds `tileThreshold`.
    public static func tileChangeFraction(
        _ a: [UInt8],
        _ b: [UInt8],
        tileThreshold: Double = 0.08
    ) -> Double {
        guard a.count == byteCount, b.count == byteCount else { return 1.0 }
        let tileW = width / 4
        let tileH = height / 4
        let tilePixels = tileW * tileH
        var changedTiles = 0

        for ty in 0..<4 {
            for tx in 0..<4 {
                var sum = 0
                let rowStart = ty * tileH
                let colStart = tx * tileW
                for y in rowStart..<(rowStart + tileH) {
                    let rowOffset = y * width + colStart
                    for x in 0..<tileW {
                        let idx = rowOffset + x
                        sum += abs(Int(a[idx]) - Int(b[idx]))
                    }
                }
                let meanDiff = Double(sum) / (Double(tilePixels) * 255.0)
                if meanDiff >= tileThreshold {
                    changedTiles += 1
                }
            }
        }
        return Double(changedTiles) / 16.0
    }
}

/// Raw uncompressed desktop sample buffered at up to 20 fps with zero eager JPEG compression.
public struct RawFrameSample: @unchecked Sendable {
    public let epoch: UInt64
    public let timestamp: ContinuousClock.Instant
    public let cgImage: CGImage
    public let baseGeometry: DisplayGeometry
    public let luma: [UInt8]
    public let deltaFromPrevious: Double
    public let excludedAppCount: Int

    public init(
        epoch: UInt64,
        timestamp: ContinuousClock.Instant = .now,
        cgImage: CGImage,
        baseGeometry: DisplayGeometry,
        luma: [UInt8]? = nil,
        deltaFromPrevious: Double = 0,
        excludedAppCount: Int = 0
    ) {
        self.epoch = epoch
        self.timestamp = timestamp
        self.cgImage = cgImage
        self.baseGeometry = baseGeometry
        self.luma = luma ?? FrameLumaFingerprint.compute(from: cgImage)
        self.deltaFromPrevious = max(0, deltaFromPrevious)
        self.excludedAppCount = max(0, excludedAppCount)
    }
}

public enum FrameSettleOutcome: @unchecked Sendable {
    case waitingForChange
    case animating(latest: RawFrameSample)
    case settled(RawFrameSample)
    case timedOut(RawFrameSample?)
}

/// Adaptive UI-settle state machine that replaces static `Task.sleep` delays with an
/// event-clock watcher keyed by post-action display epochs.
public struct FrameSettleEvaluator: Sendable {
    public static let postChangeSilenceSettleMs: Int = 160

    public let postActionEpoch: UInt64
    public let changeThreshold: Double
    public let settleThreshold: Double
    public let quietFramesRequired: Int
    public let hardDeadlineMs: Int

    public private(set) var sawChange: Bool = false
    public private(set) var consecutiveQuietFrames: Int = 0
    public private(set) var latestAfterEpoch: RawFrameSample?
    public private(set) var baselineLuma: [UInt8]?

    public init(
        postActionEpoch: UInt64,
        baselineLuma: [UInt8]? = nil,
        changeThreshold: Double = 0.008,
        settleThreshold: Double = 0.004,
        quietFramesRequired: Int = 2,
        hardDeadlineMs: Int = 250
    ) {
        self.postActionEpoch = postActionEpoch
        self.baselineLuma = baselineLuma
        self.changeThreshold = max(0.0005, changeThreshold)
        self.settleThreshold = max(0.0002, settleThreshold)
        self.quietFramesRequired = max(1, quietFramesRequired)
        self.hardDeadlineMs = max(20, hardDeadlineMs)
    }

    public mutating func ingest(
        _ sample: RawFrameSample,
        now: ContinuousClock.Instant = .now,
        startedAt: ContinuousClock.Instant
    ) -> FrameSettleOutcome {
        let elapsed = startedAt.duration(to: now)
        let elapsedMs = Double(elapsed.components.seconds) * 1000.0 +
            Double(elapsed.components.attoseconds) / 1_000_000_000_000_000.0

        // Strict epoch barrier: never let pre-action samples satisfy post-action observation.
        guard sample.epoch > postActionEpoch else {
            if elapsedMs >= Double(hardDeadlineMs) {
                return .timedOut(latestAfterEpoch)
            }
            if let latest = latestAfterEpoch, sawChange {
                return .animating(latest: latest)
            }
            return .waitingForChange
        }

        let referenceLuma = latestAfterEpoch?.luma ?? baselineLuma
        let stepDelta: Double
        if let referenceLuma {
            stepDelta = FrameLumaFingerprint.effectiveMeanAbsoluteDifference(sample.luma, referenceLuma)
        } else {
            stepDelta = sample.deltaFromPrevious
        }

        if !sawChange {
            let cumulativeDelta: Double
            if let baselineLuma {
                cumulativeDelta = FrameLumaFingerprint.effectiveMeanAbsoluteDifference(sample.luma, baselineLuma)
            } else {
                cumulativeDelta = stepDelta
            }
            if baselineLuma == nil && stepDelta < changeThreshold {
                baselineLuma = sample.luma
            }
            latestAfterEpoch = sample
            if max(stepDelta, cumulativeDelta) >= changeThreshold {
                sawChange = true
                consecutiveQuietFrames = 0
                if elapsedMs >= Double(hardDeadlineMs) {
                    return .timedOut(sample)
                }
                return .animating(latest: sample)
            }
            if elapsedMs >= Double(hardDeadlineMs) {
                return .timedOut(sample)
            }
            return .waitingForChange
        }

        latestAfterEpoch = sample
        if stepDelta <= settleThreshold {
            consecutiveQuietFrames += 1
            if consecutiveQuietFrames >= quietFramesRequired {
                return .settled(sample)
            }
        } else {
            consecutiveQuietFrames = 0
        }

        if elapsedMs >= Double(hardDeadlineMs) {
            return .timedOut(sample)
        }
        return .animating(latest: sample)
    }

    public func evaluateSilence(
        now: ContinuousClock.Instant = .now,
        startedAt: ContinuousClock.Instant,
        silenceWindowMs: Int = FrameSettleEvaluator.postChangeSilenceSettleMs
    ) -> FrameSettleOutcome? {
        let elapsed = startedAt.duration(to: now)
        let elapsedMs = Double(elapsed.components.seconds) * 1000.0 +
            Double(elapsed.components.attoseconds) / 1_000_000_000_000_000.0
        if elapsedMs >= Double(hardDeadlineMs) {
            return .timedOut(latestAfterEpoch)
        }
        guard sawChange, let latest = latestAfterEpoch else {
            return nil
        }
        let silence = latest.timestamp.duration(to: now)
        let silentMs = Double(silence.components.seconds) * 1000.0 +
            Double(silence.components.attoseconds) / 1_000_000_000_000_000.0
        return silentMs >= Double(max(20, silenceWindowMs)) ? .settled(latest) : nil
    }
}

public enum FrameSettleUtilities {
    /// Picks 2–4 distinct keyframes from a buffered animation span without duplicating identical frames.
    public static func selectDistinctKeyframes(
        from samples: [RawFrameSample],
        maxCount: Int = 4,
        minDelta: Double = 0.008
    ) -> [RawFrameSample] {
        guard !samples.isEmpty else { return [] }
        let limit = max(1, min(4, maxCount))
        guard samples.count > 1 else { return [samples[0]] }

        var selected: [RawFrameSample] = [samples[0]]
        for sample in samples.dropFirst().dropLast() {
            if selected.count >= limit - 1 {
                break
            }
            if let last = selected.last,
               FrameLumaFingerprint.normalizedMeanAbsoluteDifference(last.luma, sample.luma) >= minDelta {
                selected.append(sample)
            }
        }

        if let tail = samples.last,
           tail.epoch != selected.last?.epoch {
            if selected.count >= limit {
                selected[limit - 1] = tail
            } else {
                selected.append(tail)
            }
        }
        return selected
    }
}
