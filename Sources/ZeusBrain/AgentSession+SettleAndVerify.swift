import CoreGraphics
import Foundation
import ZeusCore
import ZeusDesktop

extension AgentSession {
    /// Settle stage: waits for the post-action frame, then runs the visual action verifier.
    /// Returns the milliseconds spent settling.
    func settleAndVerify(
        observed: StepObservation,
        loop: inout SessionLoopState,
        tick: StepTick
    ) async -> Double {
        let step = observed.step
        let captureDim = observed.captureDim
        let frame = observed.frame
        let turnBaselineEpoch = observed.turnBaselineEpoch
        let axSnapshot = observed.axSnapshot
        let settledChangeMs: Double
        inFlightPlannerCancel = nil
        let maxStepCount = max(1, config.maxSteps)
        if step < maxStepCount {
            let settleStart = ContinuousClock.now
            if tick.sentInputInTurn && tick.postMutatingEpoch > 0 {
                let movedOnlyInStep = !tick.nonMoveMutatingInStep
                // Cold-launched apps can take longer than 400 ms to put a drawn
                // window on screen; compare against the preserved pre-action
                // fingerprint so ring-buffer eviction does not mistake an
                // already-painted window for an unchanged cold launch.
                let adaptiveMaxWaitMs: Int = tick.openedAppInTurn
                    ? await Self.openAppSettleMaxWaitMs(
                        preActionBaseline: tick.preOpenAppBaseline,
                        preActionCGImage: frame.cgImage,
                        turnBaselineEpoch: turnBaselineEpoch,
                        preFrontmostBundleID: axSnapshot.windowContext.frontmostBundleID,
                        postFrontmostBundleID: contextProvider(frame.geometry).windowContext.frontmostBundleID,
                        capturer: capturer
                    )
                    : (tick.typedTextInStep ? 180 : (movedOnlyInStep ? 80 : 250))
                loop.prefetchedNextFrame = try? await capturer.waitForSettledFrame(
                    afterEpoch: tick.postMutatingEpoch,
                    maxWaitMs: adaptiveMaxWaitMs,
                    maxDimension: captureDim,
                    blackoutBundleIDs: config.privacyBlackoutBundleIDs,
                    incognitoShieldEnabled: config.incognitoShieldEnabled
                )
            } else {
                let settleMs = tick.typedTextInStep
                    ? max(config.speedProfile.stepSettleMilliseconds, 140)
                    : config.speedProfile.stepSettleMilliseconds
                try? await Task.sleep(for: .milliseconds(settleMs))
            }
            settledChangeMs = settleStart.elapsedMilliseconds
        } else {
            settledChangeMs = 0
        }
        if tick.sentInputInTurn,
           tick.nonMoveMutatingInStep,
           config.enableVisualActionVerifier,
           !tick.planInvalidated,
           interruptionEpoch == tick.planEpoch,
           let beforeCG = frame.cgImage,
           let settled = loop.prefetchedNextFrame,
           let afterCG = settled.cgImage {
            let beforeLuma = FrameLumaFingerprint.compute(from: beforeCG)
            let afterLuma = FrameLumaFingerprint.compute(from: afterCG)
            let caretOnly = FrameLumaFingerprint.isCaretBlinkOnly(beforeLuma, afterLuma)
            let lumaDelta = caretOnly ? 0.0 : FrameLumaFingerprint.normalizedMeanAbsoluteDifference(beforeLuma, afterLuma)
            let tileFrac = caretOnly ? 0.0 : FrameLumaFingerprint.tileChangeFraction(beforeLuma, afterLuma)
            let verifyCtx = ActionVerificationContext(
                actionSummary: loop.lastExecutedMutatingAction?.action.summary ?? "mutating action",
                beforeWindow: axSnapshot.windowContext,
                afterWindow: contextProvider(settled.geometry).windowContext,
                lumaDelta: lumaDelta,
                changedTileFraction: tileFrac,
                beforeFrame: frame,
                afterFrame: settled
            )
            let escalator: (@Sendable (String, CapturedFrame, CapturedFrame) async -> ActionVerificationVerdict?)? =
                visualVerifierEscalator ?? (
                    config.enableLocalROIGrounder
                        ? VisualActionVerifier.makeLocalOllamaEscalator(model: config.localGrounderModel, skipIfCold: true)
                        : nil
                )
            let verdict = await VisualActionVerifier.verify(verifyCtx, visualEscalate: escalator)
            if case let .contradicted(reason) = verdict {
                history.append("Step \(step) [Verifier]: \(reason)")
            }
        }
        return settledChangeMs
    }

    static func openAppSettleMaxWaitMs(
        preActionBaseline: (luma: [UInt8], epoch: UInt64)? = nil,
        preActionCGImage: CGImage?,
        turnBaselineEpoch: UInt64,
        preFrontmostBundleID: String = "",
        postFrontmostBundleID: String = "",
        capturer: any ScreenCapturing
    ) async -> Int {
        let baseline: (luma: [UInt8], epoch: UInt64)? = preActionBaseline
            ?? preActionCGImage.map { (FrameLumaFingerprint.compute(from: $0), turnBaselineEpoch) }
        let diff: (delta: Double, changedTileFraction: Double)?
        if let baseline {
            if let lumaDiff = await capturer.latestNormalizedDifference(
                fromLuma: baseline.luma,
                afterEpoch: baseline.epoch
            ) {
                diff = lumaDiff
            } else {
                diff = await capturer.latestNormalizedDifference(fromEpoch: baseline.epoch)
            }
        } else {
            diff = await capturer.latestNormalizedDifference(fromEpoch: turnBaselineEpoch)
        }
        if let diff {
            return diff.delta >= 0.008 ? 120 : 1200
        }
        if !postFrontmostBundleID.isEmpty && postFrontmostBundleID != preFrontmostBundleID {
            return 120
        }
        return 1200
    }

    struct ExecutedMutatingRecord: Sendable {
        let action: DesktopAction
        let resolvedPoint: CGPoint?
    }

    static func areSimilarMutatingActions(
        _ lhs: ExecutedMutatingRecord,
        _ rhs: ExecutedMutatingRecord
    ) -> Bool {
        if lhs.action == rhs.action {
            return true
        }

        switch (lhs.action, rhs.action) {
        case (.click, .click), (.click, .doubleClick), (.doubleClick, .click),
             (.doubleClick, .doubleClick), (.tripleClick, .tripleClick),
             (.rightClick, .rightClick), (.move, .move):
            return targetsAreSimilar(lhs.action.primaryTarget, lhs.resolvedPoint, rhs.action.primaryTarget, rhs.resolvedPoint)

        case let (.drag(_, to1), .drag(_, to2)):
            return targetsAreSimilar(lhs.action.primaryTarget, lhs.resolvedPoint, rhs.action.primaryTarget, rhs.resolvedPoint) && to1 == to2

        case let (.drawPath(p1), .drawPath(p2)):
            return p1 == p2

        case let (.drawArc(c1, r1, s1, e1), .drawArc(c2, r2, s2, e2)):
            return c1 == c2 && r1 == r2 && s1 == s2 && e1 == e2

        case let (.typeText(t1, _), .typeText(t2, _)):
            return t1.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ==
                t2.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        case let (.hotkey(k1), .hotkey(k2)):
            let norm1 = k1.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            let norm2 = k2.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            return norm1 == norm2

        case let (.scroll(_, dx1, dy1), .scroll(_, dx2, dy2)):
            return (dx1 == 0 && dx2 == 0 || (dx1 * dx2 > 0)) &&
                (dy1 == 0 && dy2 == 0 || (dy1 * dy2 > 0))

        case let (.openApp(n1), .openApp(n2)):
            return n1.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ==
                n2.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        default:
            return false
        }
    }

    static func targetsAreSimilar(
        _ lhsTarget: ActionTarget?,
        _ lhsPoint: CGPoint?,
        _ rhsTarget: ActionTarget?,
        _ rhsPoint: CGPoint?
    ) -> Bool {
        if let lhsTarget, let rhsTarget {
            switch (lhsTarget, rhsTarget) {
            case let (.elementID(a), .elementID(b)):
                return a == b
            case let (.query(a), .query(b)):
                return a.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ==
                    b.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            default:
                break
            }
        }
        if let pt1 = lhsPoint, let pt2 = rhsPoint {
            return hypot(pt1.x - pt2.x, pt1.y - pt2.y) <= 24.0
        }
        return lhsTarget == rhsTarget
    }
}
