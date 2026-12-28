import Foundation
import ZeusCore

extension AgentSession {
    /// Tells that another model carries on, and keeps in mind which.
    func reportModelSwitch(from: String, to: String, reason: String) {
        lastModelSwitch = to
        yieldEvent(.fallbackActivated(from: from, to: to, reason: reason))
    }

    /// Remembers how the model did, for the choice at the next task of this type.
    func recordModelResult(outcome: TaskOutcome, result: Result<String, Error>, seconds: Double) {
        guard let modelResults, config.provider != .demo, outcome.teaches, !endedByAskUser else { return }
        // Without a connection no model could have done it.
        if case let .failure(error) = result, error is URLError { return }
        let finished = ModelChooser.results(goal: goal, config: config, switchedTo: lastModelSwitch,
                                            succeeded: outcome.isSuccess, seconds: seconds)
        do { try modelResults.add(finished) } catch {
            yieldEvent(.learned("Could not remember how the model did: \(error.localizedDescription)"))
        }
    }
}
