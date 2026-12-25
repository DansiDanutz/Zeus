import CoreGraphics
import Foundation
import Synchronization

/// Remembers when the person last moved the mouse, so Zeus can use the pointer in the gaps instead of
/// stopping whenever the mouse moves.
public enum PersonPointer {
    /// A hand still on its way somewhere pauses for less than this.
    static let gapSeconds: Double = 0.3
    /// Someone who keeps moving the mouse for this long is not aiming at anything Zeus could disturb.
    static let maxWaitSeconds: Double = 5
    static let pollMs = 30

    private static let lastMove = Mutex<ContinuousClock.Instant?>(nil)

    static func noteMove() { lastMove.withLock { $0 = .now } }

    private static func secondsSinceMove() -> Double {
        lastMove.withLock { $0 }.map { $0.elapsedMilliseconds / 1000 } ?? .infinity
    }

    /// Waits for a short gap in the person's mouse movement; true if it had to. Throws only when cancelled.
    public static func waitForGap() async throws -> Bool {
        try await waitForGap(secondsSinceMove: secondsSinceMove) { try await Task.sleep(for: .milliseconds($0)) }
    }

    @discardableResult
    static func waitForGap(
        secondsSinceMove: () -> Double, sleep: (Int) async throws -> Void
    ) async throws -> Bool {
        var waited = false
        for _ in 0..<Int(maxWaitSeconds * 1000 / Double(pollMs)) where secondsSinceMove() < gapSeconds {
            waited = true
            try await sleep(pollMs)
        }
        return waited
    }
}
