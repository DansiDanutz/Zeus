import Foundation
import simd

/// Pure Ridge-regression eye/head gaze mapper inspired by OsmoDive `GazeFit.swift` (MIT).
/// Calibrates from setup dots and learns continuously from the user's real clicks
/// ("people look where they click"). Stores numbers only — never images.
public struct GazeFit: Codable, Equatable, Sendable {
    public let mean: [Double]
    public let scale: [Double]
    public let weightsX: [Double]
    public let weightsY: [Double]
    /// Leave-one-dot-out median error as a fraction of screen width.
    public let medianMissFraction: Double
    public let displayID: UInt32

    public struct Sample: Codable, Equatable, Sendable {
        public let dot: Int
        public let normalizedPoint: SIMD2<Double>
        public let features: [Double]

        public init(dot: Int, normalizedPoint: SIMD2<Double>, features: [Double]) {
            self.dot = dot
            self.normalizedPoint = normalizedPoint
            self.features = features
        }
    }

    /// Minimum per-feature scale floors so small head shifts during calibration do not blow up weights.
    public static let minimumScales: [Double] = [
        0.03, 0.02, 0.05, 0.06, 0.06, 0.08, 0.08, 0.08, 0.06, 0.06, 0.02,
    ]

    public init(
        mean: [Double],
        scale: [Double],
        weightsX: [Double],
        weightsY: [Double],
        medianMissFraction: Double,
        displayID: UInt32
    ) {
        self.mean = mean
        self.scale = scale
        self.weightsX = weightsX
        self.weightsY = weightsY
        self.medianMissFraction = medianMissFraction
        self.displayID = displayID
    }

    /// Learns a gaze mapping from at least 6 distinct calibration dots plus optional click refinements.
    public static func learn(
        samples: [Sample],
        clicks: [Sample] = [],
        aspectRatio: Double,
        displayID: UInt32,
        lambda: Double = 0.25
    ) -> GazeFit? {
        let dotIDs = Set(samples.map(\.dot))
        guard dotIDs.count >= 6,
              let dim = samples.first?.features.count,
              dim > 0,
              (samples + clicks).allSatisfy({ $0.features.count == dim }),
              let full = solveRidge(samples: samples, clicks: clicks, lambda: lambda) else {
            return nil
        }

        let aspect = max(0.2, aspectRatio)
        var misses: [Double] = []
        misses.reserveCapacity(dotIDs.count)

        for heldDot in dotIDs {
            let held = samples.filter { $0.dot == heldDot }
            let train = samples.filter { $0.dot != heldDot }
            guard !held.isEmpty,
                  let cv = solveRidge(samples: train, clicks: clicks, lambda: lambda) else {
                return nil
            }
            let preds = held.map { cv.predictNormalized($0.features) }
            let meanX = preds.reduce(0.0) { $0 + $1.x } / Double(preds.count)
            let meanY = preds.reduce(0.0) { $0 + $1.y } / Double(preds.count)
            let dx = meanX - held[0].normalizedPoint.x
            let dy = (meanY - held[0].normalizedPoint.y) * aspect
            misses.append((dx * dx + dy * dy).squareRoot())
        }

        misses.sort()
        let medianMiss = misses[misses.count / 2]
        return GazeFit(
            mean: full.mean,
            scale: full.scale,
            weightsX: full.weightsX,
            weightsY: full.weightsY,
            medianMissFraction: medianMiss,
            displayID: displayID
        )
    }

    /// Predicts normalized `(0..1, 0..1)` screen coordinates from a feature vector.
    public func predictNormalized(_ features: [Double]) -> SIMD2<Double> {
        guard features.count == mean.count,
              weightsX.count == mean.count + 1,
              weightsY.count == mean.count + 1 else {
            return SIMD2<Double>(0.5, 0.5)
        }
        var z = [Double]()
        z.reserveCapacity(features.count + 1)
        z.append(1.0)
        for i in features.indices {
            let denom = max(scale[i], 1e-6)
            z.append((features[i] - mean[i]) / denom)
        }
        let px = min(1.0, max(0.0, zip(weightsX, z).reduce(0.0) { $0 + $1.0 * $1.1 }))
        let py = min(1.0, max(0.0, zip(weightsY, z).reduce(0.0) { $0 + $1.0 * $1.1 }))
        return SIMD2<Double>(px, py)
    }

    /// Returns the center of the tightest gaze cluster so quick saccades do not pull the target away.
    public static func fixationRest(_ points: [SIMD2<Double>], radius: Double = 0.08) -> SIMD2<Double>? {
        guard !points.isEmpty else { return nil }
        func distance(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double {
            let d = a - b
            return (d.x * d.x + d.y * d.y).squareRoot()
        }
        guard let anchor = points.min(by: { a, b in
            let scoreA = points.reduce(0.0) { $0 + min(0.15, distance(a, $1)) }
            let scoreB = points.reduce(0.0) { $0 + min(0.15, distance(b, $1)) }
            return scoreA < scoreB
        }) else {
            return nil
        }
        let near = points.filter { distance($0, anchor) < radius }
        guard !near.isEmpty else { return anchor }
        let sum = near.reduce(SIMD2<Double>.zero, +)
        return sum / Double(near.count)
    }

    private struct RawFit {
        let mean: [Double]
        let scale: [Double]
        let weightsX: [Double]
        let weightsY: [Double]

        func predictNormalized(_ features: [Double]) -> SIMD2<Double> {
            var z = [1.0]
            z.reserveCapacity(features.count + 1)
            for i in features.indices {
                z.append((features[i] - mean[i]) / max(scale[i], 1e-6))
            }
            let px = min(1.0, max(0.0, zip(weightsX, z).reduce(0.0) { $0 + $1.0 * $1.1 }))
            let py = min(1.0, max(0.0, zip(weightsY, z).reduce(0.0) { $0 + $1.0 * $1.1 }))
            return SIMD2<Double>(px, py)
        }
    }

    private static func solveRidge(samples: [Sample], clicks: [Sample], lambda: Double) -> RawFit? {
        let all = samples + clicks
        guard let dim = all.first?.features.count, all.count >= 2 else { return nil }
        let n = Double(all.count)

        var mean = [Double](repeating: 0, count: dim)
        for s in all {
            for i in 0..<dim { mean[i] += s.features[i] }
        }
        for i in 0..<dim { mean[i] /= n }

        var scale = [Double](repeating: 0, count: dim)
        for s in all {
            for i in 0..<dim {
                let d = s.features[i] - mean[i]
                scale[i] += d * d
            }
        }
        for i in 0..<dim {
            let std = (scale[i] / max(1.0, n - 1.0)).squareRoot()
            let floorVal = i < minimumScales.count ? minimumScales[i] : 0.05
            scale[i] = max(std, floorVal)
        }

        let cols = dim + 1
        var xtx = [Double](repeating: 0, count: cols * cols)
        var xtyX = [Double](repeating: 0, count: cols)
        var xtyY = [Double](repeating: 0, count: cols)

        for (index, s) in all.enumerated() {
            // Setup dots get higher weight than noisy online click samples.
            let w = index < samples.count ? 1.0 : 0.5
            var z = [Double](repeating: 1.0, count: cols)
            for i in 0..<dim {
                z[i + 1] = (s.features[i] - mean[i]) / scale[i]
            }
            for r in 0..<cols {
                let wr = w * z[r]
                xtyX[r] += wr * s.normalizedPoint.x
                xtyY[r] += wr * s.normalizedPoint.y
                for c in 0..<cols {
                    xtx[r * cols + c] += wr * z[c]
                }
            }
        }

        // Ridge penalty on non-intercept weights only.
        for i in 1..<cols {
            xtx[i * cols + i] += max(0.001, lambda)
        }

        guard let wx = solveLinearSystem(matrix: xtx, rhs: xtyX, size: cols),
              let wy = solveLinearSystem(matrix: xtx, rhs: xtyY, size: cols) else {
            return nil
        }
        return RawFit(mean: mean, scale: scale, weightsX: wx, weightsY: wy)
    }

    private static func solveLinearSystem(matrix: [Double], rhs: [Double], size: Int) -> [Double]? {
        var a = matrix
        var b = rhs
        for col in 0..<size {
            var pivotRow = col
            var pivotMag = abs(a[col * size + col])
            for row in (col + 1)..<size {
                let mag = abs(a[row * size + col])
                if mag > pivotMag {
                    pivotMag = mag
                    pivotRow = row
                }
            }
            guard pivotMag > 1e-12 else { return nil }
            if pivotRow != col {
                for c in col..<size {
                    a.swapAt(col * size + c, pivotRow * size + c)
                }
                b.swapAt(col, pivotRow)
            }
            let diag = a[col * size + col]
            for row in (col + 1)..<size {
                let factor = a[row * size + col] / diag
                if factor == 0 { continue }
                a[row * size + col] = 0
                for c in (col + 1)..<size {
                    a[row * size + c] -= factor * a[col * size + c]
                }
                b[row] -= factor * b[col]
            }
        }
        var x = [Double](repeating: 0, count: size)
        for row in stride(from: size - 1, through: 0, by: -1) {
            var sum = b[row]
            for c in (row + 1)..<size {
                sum -= a[row * size + c] * x[c]
            }
            let val = sum / a[row * size + row]
            guard val.isFinite else { return nil }
            x[row] = val
        }
        return x
    }
}
