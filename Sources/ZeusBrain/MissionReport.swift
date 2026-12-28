import Foundation
import ZeusCore

/// How a session of a mission says what comes next. Without such a line the mission is done when the task is.
public struct MissionReport: Equatable, Sendable {
    public enum Next: Equatable, Sendable {
        case completed
        /// Zeus looks for the answer itself, and costs nothing until it is there.
        case waiting(sender: String?, query: String?)
        case later(hours: Double)
    }

    public let next: Next
    /// The rest of what was said, for the notes.
    public let text: String

    static let instructions = """
    [HOW THIS MISSION GOES ON] It may take several days and many sessions; this is one of them. Do what can be done now, then call done with what was done \
    and what the next session has to know (offers, prices, links, names). End that summary with exactly one of these lines:
    [MISSION waiting sender="seller@example.com" query="words from the subject"] when somebody has to answer by mail first
    [MISSION later hours="6"] when it is better to go on later
    [MISSION completed] only when the whole goal is reached
    """

    /// Nil when nothing was said about it.
    public init?(_ summary: String) {
        guard let found = summary.matches(of: /\[MISSION\s+(waiting|later|completed)\b([^\]\n]*)\]/.ignoresCase()).last else { return nil }
        let details = String(found.2)
        func value(_ name: String) -> String? {
            details.matches(of: /(\w+)\s*=\s*["“”]([^"“”]*)["“”]/).first { $0.1.lowercased() == name }
                .map { $0.2.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
        }
        next = switch found.1.lowercased() {
        case "completed": .completed
        case "waiting": .waiting(sender: value("sender"), query: value("query"))
        default: .later(hours: value("hours").flatMap(Double.init).map { min(max($0, 0.1), 24 * 30) } ?? 6)
        }
        text = summary.replacing(/\[MISSION\s+[^\]\n]*\]/.ignoresCase(), with: "").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

extension MissionStepOutcome {
    /// What the end of a session means for its mission.
    public init(result: Result<String, Error>, outcome: TaskOutcome?, phase: MissionPhase) {
        let said: String = switch result {
        case let .success(text): text
        case let .failure(error): error.localizedDescription
        }
        // "I'm waiting for the answer" sounds unfinished to a single task, but is how a mission goes on.
        if let report = MissionReport(said), outcome?.mayHaveBeenSent != true {
            switch report.next {
            case .completed:
                if case .success = result { self.init(nextPhase: .completed, summary: report.text, notes: report.text); return }
            case let .waiting(sender, query):
                self.init(nextPhase: .awaitingReply, summary: report.text, notes: report.text, watchMailQuery: query, watchMailSender: sender, replacesWatch: true)
                return
            case let .later(hours):
                self.init(nextPhase: phase == .awaitingReply ? .negotiating : phase, summary: report.text, notes: report.text, nextCheckAfterSeconds: hours * 3_600)
                return
            }
        }
        if outcome?.kind == .question { self.init(nextPhase: .paused, summary: "Needs an answer: \(said)", notes: said, wasInterrupted: true); return }
        if outcome?.status == .cancelled { self.init(nextPhase: .paused, summary: "Paused: \(said)", notes: said, wasInterrupted: true); return }
        if case .success = result { self.init(nextPhase: .completed, summary: said, notes: said); return }
        self.init(nextPhase: phase, summary: said, notes: "Not finished: \(said)", isFailure: true)
    }
}
