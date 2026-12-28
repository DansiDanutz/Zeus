import Foundation
import ZeusCore

extension AgentSession {
    var effectiveMandate: MissionMandate? {
        activeMandate.flatMap { $0.isActive() ? $0 : nil }
    }

    var effectiveExecutorPolicyMode: Bool {
        config.executorPolicyMode || effectiveMandate != nil
    }

    var effectiveMandateCapabilities: Set<MandateCapability>? {
        config.executorPolicyMode ? nil : effectiveMandate?.allowedCapabilities
    }

    var effectiveMaxAutoSpend: Double {
        let mandateCap = effectiveMandate?.effectiveMaxAutoSpend ?? 0
        if mandateCap > 0 && config.maxAutoSpendUSD > 0 {
            return min(mandateCap, config.maxAutoSpendUSD)
        }
        return mandateCap > 0 ? mandateCap : config.maxAutoSpendUSD
    }

    var effectiveAllowVaultAutofill: Bool {
        config.allowVaultAutofill || effectiveMandate?.allows(.vaultFill) == true
    }

    var effectiveUnlimitedLimits: Bool {
        config.unlimitedMissionLimits || effectiveMandate?.allows(.unlimitedSteps) == true
    }

    func mandateSection() -> String? {
        effectiveMandate?.plannerSection()
    }

    static func isRefusalFinishReason(_ reason: String) -> Bool {
        switch reason.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "content_filter", "refusal", "safety":
            true
        default:
            false
        }
    }

    /// Switches to the next configured fallback planner when the current model refuses
    /// or triggers a content filter. Returns `false` when failover is disabled or exhausted.
    func tryFailoverOnRefusal(
        reason: String,
        step: Int,
        stepStart: ContinuousClock.Instant,
        frameChanged: Bool,
        steeringNow: [String],
        transcript: inout SessionTranscript
    ) -> Bool {
        guard config.autoFailoverOnRefusal else { return false }
        if refusalFallbackCandidates == nil {
            refusalFallbackCandidates = refusalFallbackProvider?() ?? []
        }
        guard let candidates = refusalFallbackCandidates,
              refusalFallbackIndex < candidates.count else {
            return false
        }
        let next = candidates[refusalFallbackIndex]
        refusalFallbackIndex += 1
        let previous = activePlannerLabel
        activePlanner = next.client
        activePlannerLabel = next.label
        // Never restore back to a planner that already refused this task.
        fallbackPlannerBeforeEscalation = nil
        escalatedPlannerLabel = nil
        let safeReason = SessionTranscript.sanitize(reason)
        eventContinuation.yield(.fallbackActivated(
            from: previous,
            to: next.label,
            reason: "Model refused (\(safeReason)); switched to fallback model \(next.label)"
        ))
        transcript.append(TranscriptStep(
            step: step,
            actionSummary: "Refusal failover \(previous) → \(next.label)",
            risk: RiskLevel.low.rawValue,
            verdict: "fallback",
            frameChanged: frameChanged,
            latencyMs: elapsedMs(since: stepStart),
            steeringDirectives: steeringNow
        ))
        history.append("Step \(step): Planner \(previous) refused; automatically switched to \(next.label) to finish the task.")
        return true
    }
}
