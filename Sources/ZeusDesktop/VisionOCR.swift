import CoreGraphics
import Foundation
import Vision
import ZeusCore

public enum VisionOCREngine {
    public static func recognizeText(
        in image: CGImage,
        geometry: DisplayGeometry,
        accurate: Bool = false
    ) async throws -> [OCRTextItem] {
        try await Task.detached(priority: .userInitiated) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = accurate ? .accurate : .fast
            request.usesLanguageCorrection = false

            let handler = VNImageRequestHandler(cgImage: image, options: [:])
            try handler.perform([request])

            let observations = request.results ?? []
            return observations.compactMap { obs in
                guard let candidate = obs.topCandidates(1).first else { return nil }
                let text = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { return nil }

                // Vision coordinates are bottom-left normalized [0, 1]. Flip Y to top-left macOS coords.
                let bb = obs.boundingBox
                let logicalW = bb.width * geometry.logicalWidth
                let logicalH = bb.height * geometry.logicalHeight
                let logicalX = geometry.logicalOriginX + bb.minX * geometry.logicalWidth
                let logicalY = geometry.logicalOriginY + (1.0 - bb.maxY) * geometry.logicalHeight

                let normCenterX = (bb.midX * 1000.0).rounded()
                let normCenterY = ((1.0 - bb.midY) * 1000.0).rounded()

                return OCRTextItem(
                    text: text,
                    confidence: candidate.confidence,
                    logicalX: logicalX,
                    logicalY: logicalY,
                    logicalWidth: logicalW,
                    logicalHeight: logicalH,
                    normalizedCenterX: normCenterX,
                    normalizedCenterY: normCenterY
                )
            }
        }.value
    }

    public static func findBestMatch(query: String, in items: [OCRTextItem]) -> OCRTextItem? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return nil }

        if let exact = items.first(where: { $0.text.lowercased() == trimmed }) {
            return exact
        }
        if let prefix = items.first(where: { $0.text.lowercased().hasPrefix(trimmed) }) {
            return prefix
        }
        let containing = items.filter { $0.text.lowercased().contains(trimmed) }
        if let best = containing.min(by: { $0.text.count < $1.text.count }) {
            return best
        }
        let tokens = trimmed.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard tokens.count > 1 else { return nil }
        return items.max { lhs, rhs in
            tokenScore(lhs.text.lowercased(), tokens: tokens) < tokenScore(rhs.text.lowercased(), tokens: tokens)
        }.flatMap { item in
            tokenScore(item.text.lowercased(), tokens: tokens) > 0 ? item : nil
        }
    }

    private static func tokenScore(_ text: String, tokens: [String]) -> Int {
        tokens.reduce(0) { acc, tok in
            acc + (text.contains(tok) ? 1 : 0)
        }
    }
}
