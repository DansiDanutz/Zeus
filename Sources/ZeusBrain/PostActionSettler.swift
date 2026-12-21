import CoreGraphics
import Foundation
import ZeusCore
import ZeusDesktop

/// What one turn dispatched, as needed to pick a settle strategy.
struct PostActionSettleRequest: Sendable {
    let beforeFrame: CapturedFrame
    let beforeWindow: WindowContextSnapshot
    let sentInput: Bool
    /// Stream epoch right after the last mutating action (0 when the capturer does not stream).
    let postMutatingEpoch: UInt64
    let turnBaselineEpoch: UInt64
    let preOpenAppBaseline: (luma: [UInt8], epoch: UInt64)?
    let openedApp: Bool
    let typedText: Bool
    let movedOnly: Bool
    let captureMaxDimension: Int
}

/// Waits for the screen to settle after a turn's actions and checks that they had a visible effect.
struct PostActionSettler: Sendable {
    static let visibleChangeDelta = 0.008
    static let paintedAppMaxWaitMs = 120
    static let coldLaunchMaxWaitMs = 1200
    static let typedTextMaxWaitMs = 180
    static let moveOnlyMaxWaitMs = 80
    static let defaultMaxWaitMs = 250
    static let typedTextMinSettleMs = 140

    let capturer: any ScreenCapturing
    let contextProvider: @Sendable (DisplayGeometry) -> AccessibilitySnapshot
    let visualVerifierEscalator: (@Sendable (String, CapturedFrame, CapturedFrame) async -> ActionVerificationVerdict?)?
    let enableVisualActionVerifier: Bool
    /// Permits the built-in local escalator when no `visualVerifierEscalator` is injected.
    let enableLocalROIGrounder: Bool
    let localGrounderModel: String
    let privacyBlackoutBundleIDs: [String]
    let incognitoShieldEnabled: Bool
    let stepSettleMilliseconds: Int

    /// Returns the settled frame to reuse for the next step, or `nil` when the capturer does not
    /// stream (a fixed delay is used instead) or the capture failed.
    func settle(_ request: PostActionSettleRequest) async -> CapturedFrame? {
        guard request.sentInput, request.postMutatingEpoch > 0 else {
            let settleMs = request.typedText
                ? max(stepSettleMilliseconds, Self.typedTextMinSettleMs)
                : stepSettleMilliseconds
            try? await Task.sleep(for: .milliseconds(settleMs))
            return nil
        }
        let maxWait = await maxWaitMs(for: request)
        return try? await capturer.waitForSettledFrame(
            afterEpoch: request.postMutatingEpoch,
            maxWaitMs: maxWait,
            maxDimension: request.captureMaxDimension,
            blackoutBundleIDs: privacyBlackoutBundleIDs,
            incognitoShieldEnabled: incognitoShieldEnabled
        )
    }

    func maxWaitMs(for request: PostActionSettleRequest) async -> Int {
        // Cold-launched apps can take longer than 400 ms to put a drawn
        // window on screen; compare against the preserved pre-action
        // fingerprint so ring-buffer eviction does not mistake an
        // already-painted window for an unchanged cold launch.
        if request.openedApp {
            return await Self.openAppSettleMaxWaitMs(
                preActionBaseline: request.preOpenAppBaseline,
                preActionCGImage: request.beforeFrame.cgImage,
                turnBaselineEpoch: request.turnBaselineEpoch,
                preFrontmostBundleID: request.beforeWindow.frontmostBundleID,
                postFrontmostBundleID: contextProvider(request.beforeFrame.geometry).windowContext.frontmostBundleID,
                capturer: capturer
            )
        }
        if request.typedText { return Self.typedTextMaxWaitMs }
        return request.movedOnly ? Self.moveOnlyMaxWaitMs : Self.defaultMaxWaitMs
    }

    /// Judges whether the action visibly took effect, escalating ambiguous changes to the visual
    /// verifier. Returns `nil` when verification is disabled or either frame has no pixels.
    func verify(
        actionSummary: String,
        beforeFrame: CapturedFrame,
        beforeWindow: WindowContextSnapshot,
        settledFrame: CapturedFrame
    ) async -> ActionVerificationVerdict? {
        guard enableVisualActionVerifier,
              let beforeCG = beforeFrame.cgImage,
              let afterCG = settledFrame.cgImage else {
            return nil
        }
        let beforeLuma = FrameLumaFingerprint.compute(from: beforeCG)
        let afterLuma = FrameLumaFingerprint.compute(from: afterCG)
        let caretOnly = FrameLumaFingerprint.isCaretBlinkOnly(beforeLuma, afterLuma)
        let context = ActionVerificationContext(
            actionSummary: actionSummary,
            beforeWindow: beforeWindow,
            afterWindow: contextProvider(settledFrame.geometry).windowContext,
            lumaDelta: caretOnly ? 0.0 : FrameLumaFingerprint.normalizedMeanAbsoluteDifference(beforeLuma, afterLuma),
            changedTileFraction: caretOnly ? 0.0 : FrameLumaFingerprint.tileChangeFraction(beforeLuma, afterLuma),
            beforeFrame: beforeFrame,
            afterFrame: settledFrame
        )
        return await VisualActionVerifier.verify(context, visualEscalate: resolvedEscalator())
    }

    private func resolvedEscalator() -> (@Sendable (String, CapturedFrame, CapturedFrame) async -> ActionVerificationVerdict?)? {
        if let visualVerifierEscalator { return visualVerifierEscalator }
        guard enableLocalROIGrounder else { return nil }
        return VisualActionVerifier.makeLocalOllamaEscalator(model: localGrounderModel, skipIfCold: true)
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
            return diff.delta >= visibleChangeDelta ? paintedAppMaxWaitMs : coldLaunchMaxWaitMs
        }
        if !postFrontmostBundleID.isEmpty && postFrontmostBundleID != preFrontmostBundleID {
            return paintedAppMaxWaitMs
        }
        return coldLaunchMaxWaitMs
    }
}
