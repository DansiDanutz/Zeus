import CoreGraphics
import Foundation
import Synchronization
import Vision
import ZeusCore

/// Hands the continuation to whoever comes first, the answer or the time limit.
private final class Waiter<Value: Sendable>: Sendable {
    private let continuation: Mutex<CheckedContinuation<Value, any Error>?>

    init(_ continuation: CheckedContinuation<Value, any Error>) { self.continuation = Mutex(continuation) }

    func take() -> CheckedContinuation<Value, any Error>? {
        continuation.withLock { current in
            defer { current = nil }
            return current
        }
    }
}

/// `cancel()` may be called from any thread while the request runs.
private struct CancellableRequest: @unchecked Sendable { let request: VNRecognizeTextRequest }

public enum VisionOCREngine {
    struct TimedOut: LocalizedError {
        var errorDescription: String? { "Reading the text on screen took too long." }
    }

    /// Far longer than any normal read. macOS has been seen never to answer.
    static let limitSeconds = 10.0

    /// Runs blocking work on its own thread and stops waiting for it after the limit. The work cannot be
    /// killed, only asked to stop, so a late answer is ignored.
    static func limited<Value: Sendable>(
        seconds: Double, onTimeout: @escaping @Sendable () -> Void = {}, _ work: @escaping @Sendable () throws -> Value
    ) async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            let shared = Waiter(continuation)
            DispatchQueue.global(qos: .userInitiated).async {
                let result = Result { try work() }
                shared.take()?.resume(with: result)
            }
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + seconds) {
                guard let late = shared.take() else { return }
                late.resume(throwing: TimedOut())
                onTimeout()
            }
        }
    }
    public static func recognizeText(
        in image: CGImage,
        geometry: DisplayGeometry,
        accurate: Bool = false
    ) async throws -> [OCRTextItem] {
        let running = CancellableRequest(request: VNRecognizeTextRequest())
        return try await limited(seconds: limitSeconds, onTimeout: { running.request.cancel() }) {
            let request = running.request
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
        }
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
