import CoreGraphics
import Foundation
import ZeusCore

/// One replayable step of a persisted session (iCode Dive-style history Console).
public struct HistoryReplayStep: Equatable, Sendable, Identifiable {
    public let index: Int
    public let actionSummary: String
    public let verdict: String
    public let risk: String
    public let logicalX: Double?
    public let logicalY: Double?
    public let latencyMs: Int
    public let timestamp: String
    public let steeringDirectives: [String]

    public var id: Int { index }

    public init(index: Int, step: TranscriptStep) {
        self.index = index
        self.actionSummary = step.actionSummary
        self.verdict = step.verdict
        self.risk = step.risk
        self.logicalX = step.logicalX
        self.logicalY = step.logicalY
        self.latencyMs = step.latencyMs
        self.timestamp = step.timestamp
        self.steeringDirectives = step.steeringDirectives
    }

    public var succeeded: Bool {
        verdict == "executed" || verdict == "confirmed"
    }
}

/// Pure controller for the History Console: session filtering, transcript loading, replay stepping.
public struct HistoryConsoleModel: Sendable {
    public let store: HistoryStore

    public init(store: HistoryStore = HistoryStore()) {
        self.store = store
    }

    public func sessions(query: String, limit: Int = 30) -> [HistorySessionSummary] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return store.recent(limit: limit)
        }
        return store.search(trimmed, limit: limit)
    }

    public func transcript(sessionID: String) -> SessionTranscript? {
        try? store.transcript(sessionID: sessionID)
    }

    public static func replaySteps(for transcript: SessionTranscript) -> [HistoryReplayStep] {
        transcript.steps.enumerated().map { offset, step in
            HistoryReplayStep(index: offset, step: step)
        }
    }

    public static func nextReplayIndex(after current: Int?, stepCount: Int) -> Int? {
        guard stepCount > 0 else { return nil }
        guard let current else { return 0 }
        return min(max(current + 1, 0), stepCount - 1)
    }

    public static func previousReplayIndex(before current: Int?, stepCount: Int) -> Int? {
        guard stepCount > 0 else { return nil }
        guard let current else { return 0 }
        return min(max(current - 1, 0), stepCount - 1)
    }

    public static func replayProgress(index: Int?, stepCount: Int) -> Double {
        guard stepCount > 0, let index else { return 0 }
        return min(1, max(0, Double(index + 1) / Double(stepCount)))
    }

    /// Maps recorded logical screen points into 0…1 replay-canvas coordinates.
    public static func normalizedReplayPoint(
        x: Double?,
        y: Double?,
        referenceWidth: Double = 1_440,
        referenceHeight: Double = 900
    ) -> (x: Double, y: Double)? {
        guard let x, let y, referenceWidth > 0, referenceHeight > 0 else { return nil }
        return (
            x: min(1, max(0, x / referenceWidth)),
            y: min(1, max(0, y / referenceHeight))
        )
    }
}
