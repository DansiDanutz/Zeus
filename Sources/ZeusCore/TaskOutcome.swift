import Foundation

/// How a task ended, in the same words for the app, the command line, MCP, speech, the history and learning.
public struct TaskOutcome: Codable, Sendable, Equatable {
    public enum Status: String, Codable, Sendable, CaseIterable {
        /// The destination was read afterwards and shows what was asked for.
        case verified
        /// The steps were carried out and the screen was looked at, but not everything that was changed was read
        /// again. A booking, order, payment, draft or calendar entry in it was checked.
        case finished
        /// Something was changed or sent, and nobody can tell whether it is right. Look before trying again.
        case unverified
        case incomplete
        case cancelled
        case failed
    }

    public enum Kind: String, Codable, Sendable {
        case change, answer, guide, preview, question
    }

    /// One thing that was asked for and what the destination says about it.
    public struct Change: Codable, Sendable, Equatable {
        /// The latest wording counts: "4 people", "19:00".
        public let requested: [String]
        /// The place, calendar or draft it belongs to.
        public let destination: String?
        /// What the destination said, such as its confirmation.
        public let observed: String?
        public let missing: [String]
        public let contradictions: [String]

        public init(requested: [String] = [], destination: String? = nil, observed: String? = nil, missing: [String] = [], contradictions: [String] = []) {
            self.requested = requested
            self.destination = destination
            self.observed = observed
            self.missing = missing
            self.contradictions = contradictions
        }
    }

    public let status: Status
    public let kind: Kind
    public let summary: String
    public let changes: [Change]
    /// Something was sent whose result is unknown, so repeating the task could do it twice.
    public let mayHaveBeenSent: Bool

    public init(status: Status, kind: Kind = .change, summary: String, changes: [Change] = [], mayHaveBeenSent: Bool = false) {
        self.status = status
        self.kind = kind
        self.summary = summary
        self.changes = changes
        self.mayHaveBeenSent = mayHaveBeenSent
    }

    public var isSuccess: Bool { status == .verified || status == .finished }

    /// The only heading that may stand above the summary.
    public var headline: String {
        switch status {
        case .verified: "Done and checked"
        case .finished:
            switch kind {
            case .preview: "Previewed"
            case .question: "Waiting for reply"
            // Nothing was changed, so nothing was "done".
            case .answer: "Answer"
            case .change, .guide: "Done"
            }
        case .unverified: "Not confirmed"
        case .incomplete: "Not completed"
        case .cancelled: "Stopped"
        case .failed: "Failed"
        }
    }

    /// For scripts: only 0 means that the task was done.
    public var exitCode: Int32 {
        switch status {
        case .verified, .finished: 0
        case .failed: 1
        case .incomplete: 2
        case .unverified: 3
        case .cancelled: 4
        }
    }

    /// What programs that call Zeus get.
    public var json: [String: Any] {
        [
            "status": status.rawValue, "kind": kind.rawValue, "headline": headline, "may_have_been_sent": mayHaveBeenSent,
            "changes": changes.map { change -> [String: Any] in
                var entry: [String: Any] = ["requested": change.requested, "missing": change.missing, "contradictions": change.contradictions]
                entry["destination"] = change.destination
                entry["observed"] = change.observed
                return entry
            },
        ]
    }
}
