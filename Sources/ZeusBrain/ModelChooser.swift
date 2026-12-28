import Foundation
import ZeusCore

/// The settings a task runs with, and why its model was chosen.
public struct ModelChoice: Sendable, Equatable {
    public let config: ZeusConfig
    /// Nil when it is the person's own model.
    public let reason: String?
}

/// Picks the model a task starts with: by the type of the task, by what worked before, and among the models the person allowed.
public enum ModelChooser {
    /// An expectation counts as much as this many results.
    private static let expectationWeight = 4.0
    private static let ownModelExpectation = 0.75
    private static let otherModelExpectation = 0.6
    private static let strongModelExpectation = 0.85
    /// Closer than this, the faster one is better.
    private static let closeCall = 0.05
    private static let minimumWinsForSpeed = 3
    private static let remembered: TimeInterval = 30 * 86_400
    private static let resultsPerModel = 30

    private struct Candidate {
        let target: ModelFallbackTarget
        let isOwn: Bool
        let score: Double
        let wins: Int
        let seconds: Double?
    }

    public static func choose(
        goal: String,
        config: ZeusConfig,
        results: [ModelResult],
        now: Date = Date(),
        canUse: (ProviderKind) -> Bool
    ) -> ModelChoice {
        let own = ModelChoice(config: config, reason: nil)
        guard config.autoChooseModel, config.autoFallbackEnabled, config.provider != .demo else { return own }
        let type = TaskType.of(goal)
        let recent = results.filter { $0.type == type && now.timeIntervalSince($0.date) < remembered }
        let ownTarget = ModelFallbackTarget(id: "own-\(config.provider.rawValue)", provider: config.provider, model: config.model)
        let others = config.fallbackChain.filter { $0.enabled && !$0.isSameModel(as: ownTarget) && isAllowed($0, for: config) && canUse($0.provider) }
        let candidates = [candidate(ownTarget, isOwn: true, type: type, results: recent)]
            + others.map { candidate($0, isOwn: false, type: type, results: recent) }
                .filter { $0.target.provider.isSubscription || $0.wins > 0 }
        let best = best(of: candidates)
        guard !best.isOwn else { return own }

        var chosen = config.using(best.target.provider, model: best.target.model)
        chosen.fallbackChain = [ownTarget] + config.fallbackChain.filter { !$0.isSameModel(as: best.target) && !$0.isSameModel(as: ownTarget) }
        let reason = best.wins > 0 ? "it did well at tasks like this" : "tasks like this need a stronger model"
        return ModelChoice(config: chosen, reason: "\(best.target.provider.displayName) · \(best.target.model) starts, as \(reason)")
    }

    /// Never a new cost: subscriptions, free services, and the service the person pays anyway. What stays on this Mac stays there.
    private static func isAllowed(_ target: ModelFallbackTarget, for config: ZeusConfig) -> Bool {
        if config.provider.isLocalOnly { return target.provider.isLocalOnly && target.provider != .demo }
        // A local model would have to do without the backups in the cloud.
        guard !target.provider.isLocalOnly else { return false }
        return target.provider.isSubscription || target.provider == .freellmapi
            || (target.provider == config.provider && ProviderFactory.strength(of: target.model) <= ProviderFactory.strength(of: config.model))
    }

    private static func candidate(_ target: ModelFallbackTarget, isOwn: Bool, type: TaskType, results: [ModelResult]) -> Candidate {
        let mine = results.filter { $0.provider == target.provider && $0.model == target.model }.suffix(resultsPerModel)
        let wins = mine.filter(\.succeeded)
        let isStrong = (isOwn || target.provider.isSubscription) && ProviderFactory.strength(of: target.model) > 0
        let expected = type.needsStrongModel && isStrong ? strongModelExpectation : isOwn ? ownModelExpectation : otherModelExpectation
        let times = wins.map(\.seconds).sorted()
        return Candidate(
            target: target, isOwn: isOwn,
            score: (expected * expectationWeight + Double(wins.count)) / (expectationWeight + Double(mine.count)),
            wins: wins.count,
            seconds: wins.count >= minimumWinsForSpeed ? times[times.count / 2] : nil
        )
    }

    /// The first of equals, so the person's own model wins a tie.
    private static func best(of candidates: [Candidate]) -> Candidate {
        let top = candidates.dropFirst().reduce(candidates[0]) { $1.score > $0.score ? $1 : $0 }
        guard top.seconds != nil else { return top }
        return candidates.filter { $0.seconds != nil && top.score - $0.score <= closeCall }
            .reduce(top) { ($1.seconds ?? .infinity) < ($0.seconds ?? .infinity) ? $1 : $0 }
    }

    /// Who gets the credit: the model that ended the task, and never the one that had to be replaced.
    static func results(goal: String, config: ZeusConfig, switchedTo: String?, succeeded: Bool, seconds: Double, now: Date = Date()) -> [ModelResult] {
        let type = TaskType.of(goal)
        func result(_ provider: ProviderKind, _ model: String, _ succeeded: Bool) -> ModelResult {
            ModelResult(type: type, provider: provider, model: model, succeeded: succeeded, seconds: seconds, date: now)
        }
        guard let switchedTo, switchedTo != config.model else { return [result(config.provider, config.model, succeeded)] }
        let finisher = (config.fallbackChain + config.refusalFallbackChain).first {
            $0.model == switchedTo || "\($0.provider.displayName) · \($0.model)" == switchedTo
        }
        return [result(config.provider, config.model, false)] + (finisher.map { [result($0.provider, $0.model, succeeded)] } ?? [])
    }
}

private extension ModelFallbackTarget {
    func isSameModel(as other: ModelFallbackTarget) -> Bool { provider == other.provider && model == other.model }
}

private extension ProviderKind {
    /// Paid by the month, so one more task costs nothing.
    var isSubscription: Bool { self == .claudeCodeCLI || self == .chatgptCLI }
}

public extension ProviderFactory {
    /// The settings a task starts with. The app, the command line and MCP all use this.
    static func choice(for goal: String, config: ZeusConfig, store: ModelResultStore = ModelResultStore()) -> ModelChoice {
        ModelChooser.choose(goal: goal, config: config, results: store.all(), canUse: { provider in
            switch provider {
            case .claudeCodeCLI: ClaudeCodeCLIClient.locateBinary() != nil
            case .chatgptCLI: ChatGPTCodexCLIClient.locateBinary() != nil
            default: true
            }
        })
    }
}
