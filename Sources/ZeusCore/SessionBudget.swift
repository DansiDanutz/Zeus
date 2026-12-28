import Foundation

/// Step + estimated-cost budget monitor for a single ZEUS session.
/// Shows cost/step warnings at 80% (warning) and 100% (exhausted), mirroring
/// Skydive's 10/20/30/40/50% usage banners for a BYO-key desktop agent.
public struct SessionBudget: Sendable, Equatable {
    public static let warningFraction = 0.8

    public let maxSteps: Int
    public let maxCostUSD: Double

    public init(maxSteps: Int, maxCostUSD: Double = 0) {
        // 0 disables the step cap for unlimited mission runs while still honoring maxCostUSD.
        self.maxSteps = max(0, maxSteps)
        self.maxCostUSD = max(0, maxCostUSD)
    }

    /// Rough per-million-token rates for budget estimation only (BYO keys vary).
    public static func rates(for provider: ProviderKind) -> (input: Double, output: Double) {
        switch provider {
        case .deepseek: (0.28, 0.42)
        case .openai: (2.50, 10.00)
        case .anthropic: (3.00, 15.00)
        case .gemini: (1.25, 10.00)
        case .kimi: (0.60, 2.50)
        case .openrouter: (1.00, 3.00)
        case .openuncensored, .venice: (0.60, 2.00)
        case .freellmapi, .chatgptCLI, .claudeCodeCLI: (0.50, 1.50)
        case .ollama, .lmstudio, .demo: (0.0, 0.0)
        case .custom: (1.00, 3.00)
        }
    }

    public static func estimateCostUSD(
        provider: ProviderKind,
        inputTokens: Int,
        cachedTokens: Int,
        outputTokens: Int
    ) -> Double {
        let rate = rates(for: provider)
        let input = max(0, inputTokens)
        let cached = min(max(0, cachedTokens), input)
        let uncached = max(0, input - cached)
        let output = max(0, outputTokens)
        let million = 1_000_000.0
        return (Double(uncached) * rate.input
            + Double(cached) * rate.input * 0.25
            + Double(output) * rate.output) / million
    }

    public func snapshot(
        step: Int,
        inputTokens: Int,
        cachedTokens: Int,
        outputTokens: Int,
        provider: ProviderKind
    ) -> SessionBudgetSnapshot {
        let stepFraction = maxSteps > 0 ? Double(max(0, step)) / Double(maxSteps) : 0.0
        let cost = Self.estimateCostUSD(
            provider: provider,
            inputTokens: inputTokens,
            cachedTokens: cachedTokens,
            outputTokens: outputTokens
        )
        let costFraction = maxCostUSD > 0 ? cost / maxCostUSD : 0
        let fraction = max(stepFraction, costFraction)

        let level: SessionBudgetSnapshot.Level
        if fraction >= 1.0 {
            level = .exhausted
        } else if fraction >= Self.warningFraction {
            level = .warning
        } else {
            level = .ok
        }

        var message: String?
        switch level {
        case .ok:
            message = nil
        case .warning:
            if costFraction >= Self.warningFraction {
                message = String(format: "Budget warning: %.0f%% of the $%.2f cost budget used.", costFraction * 100, maxCostUSD)
            } else {
                message = "Budget warning: \(step) of \(maxSteps) steps used."
            }
        case .exhausted:
            if costFraction >= 1.0 {
                message = String(format: "Cost budget reached: $%.2f spent.", cost)
            } else {
                message = "Step budget reached: \(step) of \(maxSteps) steps."
            }
        }

        return SessionBudgetSnapshot(
            stepFraction: stepFraction,
            costFraction: costFraction,
            estimatedCostUSD: cost,
            level: level,
            message: message
        )
    }
}

public struct SessionBudgetSnapshot: Sendable, Equatable {
    public enum Level: String, Sendable, Equatable, Comparable {
        case ok
        case warning
        case exhausted

        private var rank: Int {
            switch self {
            case .ok: 0
            case .warning: 1
            case .exhausted: 2
            }
        }

        public static func < (lhs: Level, rhs: Level) -> Bool {
            lhs.rank < rhs.rank
        }
    }

    public let stepFraction: Double
    public let costFraction: Double
    public let estimatedCostUSD: Double
    public let level: Level
    public let message: String?
}
