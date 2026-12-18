import SwiftUI

/// Opensky-inspired 6-octave real-time mountain ridge waveform rendered in a SwiftUI `Canvas`.
/// Strictly driven by real microphone RMS level & rolling audio samples — sits calm at silence
/// with zero canned/fake wave loops and pure stateless rendering.
public struct VoiceRidgeWaveView: View {
    public let level: Float
    public let samples: [Float]
    public let accentPrimary: Color
    public let accentSecondary: Color

    private static let octaveCount: Int = 6
    private static let frequencies: [Double] = [1.0, 1.75, 2.6, 3.85, 5.2, 7.1]
    private static let amplitudes: [Double] = [1.00, 0.82, 0.66, 0.52, 0.38, 0.26]
    private static let phaseOffsets: [Double] = [0.0, 0.92, 2.05, 3.18, 4.41, 5.65]

    public init(
        level: Float,
        samples: [Float] = [],
        accentPrimary: Color = ZeusTheme.auraEmerald,
        accentSecondary: Color = ZeusTheme.auraCyan
    ) {
        self.level = level
        self.samples = samples
        self.accentPrimary = accentPrimary
        self.accentSecondary = accentSecondary
    }

    public var body: some View {
        let energy = min(1.0, max(0.0, Double(level)))
        let sampleSeries = normalizedSamples(fallbackEnergy: energy)

        Canvas(rendersAsynchronously: true) { ctx, size in
            guard size.width > 4, size.height > 4 else { return }

            let baselineY = size.height - 2.0
            let maxPeakHeight = max(2.0, size.height - 4.0)
            let steps = max(24, Int(size.width / 2.2))

            // Subtle calm horizon line when quiet or underneath ridges.
            var horizon = Path()
            horizon.move(to: CGPoint(x: 0, y: baselineY))
            horizon.addLine(to: CGPoint(x: size.width, y: baselineY))
            ctx.stroke(
                horizon,
                with: .color(accentSecondary.opacity(0.24 + 0.32 * energy)),
                style: StrokeStyle(lineWidth: 1.0, lineCap: .round)
            )

            // Draw 6 harmonic mountain ridge octaves from back (deepest) to front (brightest).
            for octave in (0..<Self.octaveCount).reversed() {
                let freq = Self.frequencies[octave]
                let weight = Self.amplitudes[octave]
                let phaseShift = Self.phaseOffsets[octave]
                let layerRatio = Double(Self.octaveCount - 1 - octave) / Double(Self.octaveCount - 1)

                // Derive real audio-driven drift purely from the real sample stream energy (0 at silence).
                let sampleMean = sampleSeries.reduce(0.0, +) / Double(max(1, sampleSeries.count))
                let dynamicShift = phaseShift + sampleMean * Double(octave + 1) * 3.4

                var ridge = Path()
                var fillPath = Path()

                for i in 0...steps {
                    let normX = Double(i) / Double(steps)
                    let x = CGFloat(normX) * size.width

                    // Smooth Hanning window tapers cleanly to 0 at left and right edges of the pill.
                    let window = sin(normX * .pi)
                    let bell = window * window

                    // Interpolate real mic sample at this horizontal position across the ridge.
                    let localSample = interpolatedSample(at: normX, in: sampleSeries)
                    let blendedEnergy = max(localSample, energy * 0.72)

                    // Multi-octave harmonic shape strictly scaled by real mic energy (0 -> flat).
                    let wave = 0.5 + 0.5 * sin(normX * .pi * freq * 2.0 + dynamicShift)
                    let secondary = 0.5 + 0.5 * cos(normX * .pi * (freq * 1.37) - dynamicShift * 0.7)
                    let crest = (0.64 * wave + 0.36 * secondary)

                    // Smooth nonlinear compression so whispers register clearly without clipping shouts.
                    let shapedEnergy = pow(min(1.0, max(0.0, blendedEnergy)), 0.78)
                    let height = maxPeakHeight * shapedEnergy * weight * bell * (0.28 + 0.72 * crest)
                    let y = baselineY - CGFloat(height)

                    if i == 0 {
                        ridge.move(to: CGPoint(x: x, y: y))
                        fillPath.move(to: CGPoint(x: x, y: baselineY))
                        fillPath.addLine(to: CGPoint(x: x, y: y))
                    } else {
                        ridge.addLine(to: CGPoint(x: x, y: y))
                        fillPath.addLine(to: CGPoint(x: x, y: y))
                    }
                }

                fillPath.addLine(to: CGPoint(x: size.width, y: baselineY))
                fillPath.closeSubpath()

                let tint = octave % 2 == 0 ? accentPrimary : accentSecondary
                let fillOpacity = (0.06 + 0.14 * layerRatio) * (0.35 + 0.65 * energy)
                let strokeOpacity = (0.24 + 0.66 * layerRatio) * (0.30 + 0.70 * energy)

                ctx.fill(
                    fillPath,
                    with: .linearGradient(
                        Gradient(colors: [
                            tint.opacity(fillOpacity * 1.45),
                            tint.opacity(fillOpacity * 0.18),
                        ]),
                        startPoint: CGPoint(x: size.width * 0.5, y: 0),
                        endPoint: CGPoint(x: size.width * 0.5, y: baselineY)
                    )
                )

                ctx.stroke(
                    ridge,
                    with: .linearGradient(
                        Gradient(colors: [
                            accentPrimary.opacity(strokeOpacity),
                            accentSecondary.opacity(strokeOpacity),
                            ZeusTheme.electricGold.opacity(strokeOpacity * 0.65 * energy),
                        ]),
                        startPoint: CGPoint(x: 0, y: baselineY * 0.5),
                        endPoint: CGPoint(x: size.width, y: baselineY * 0.5)
                    ),
                    style: StrokeStyle(
                        lineWidth: octave == 0 ? 1.5 : 1.0,
                        lineCap: .round,
                        lineJoin: .round
                    )
                )
            }
        }
        .accessibilityLabel("Live voice waveform")
    }

    private func normalizedSamples(fallbackEnergy: Double) -> [Double] {
        guard !samples.isEmpty else {
            return Array(repeating: fallbackEnergy, count: 16)
        }
        return samples.map { min(1.0, max(0.0, Double($0))) }
    }

    private func interpolatedSample(at normX: Double, in values: [Double]) -> Double {
        guard values.count > 1 else {
            return values.first ?? 0.0
        }
        let scaled = min(1.0, max(0.0, normX)) * Double(values.count - 1)
        let lo = Int(floor(scaled))
        let hi = min(values.count - 1, lo + 1)
        let frac = scaled - Double(lo)
        return values[lo] * (1.0 - frac) + values[hi] * frac
    }
}
