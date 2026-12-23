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
    let lastMutatingOpenedApp: Bool
    let typedText: Bool
    let movedOnly: Bool
    let captureMaxDimension: Int

    init(
        beforeFrame: CapturedFrame,
        beforeWindow: WindowContextSnapshot,
        sentInput: Bool,
        postMutatingEpoch: UInt64,
        turnBaselineEpoch: UInt64,
        preOpenAppBaseline: (luma: [UInt8], epoch: UInt64)?,
        openedApp: Bool,
        lastMutatingOpenedApp: Bool? = nil,
        typedText: Bool,
        movedOnly: Bool,
        captureMaxDimension: Int
    ) {
        self.beforeFrame = beforeFrame
        self.beforeWindow = beforeWindow
        self.sentInput = sentInput
        self.postMutatingEpoch = postMutatingEpoch
        self.turnBaselineEpoch = turnBaselineEpoch
        self.preOpenAppBaseline = preOpenAppBaseline
        self.openedApp = openedApp
        self.lastMutatingOpenedApp = lastMutatingOpenedApp ?? openedApp
        self.typedText = typedText
        self.movedOnly = movedOnly
        self.captureMaxDimension = captureMaxDimension
    }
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
    let windowContextProvider: (@Sendable (String?) -> WindowContextSnapshot)?
    let visualVerifierEscalator: (@Sendable (String, CapturedFrame, CapturedFrame) async -> ActionVerificationVerdict?)?
    let enableVisualActionVerifier: Bool
    /// Permits the built-in local escalator when no `visualVerifierEscalator` is injected.
    let enableLocalROIGrounder: Bool
    let localGrounderModel: String
    let privacyBlackoutBundleIDs: [String]
    let incognitoShieldEnabled: Bool
    let stepSettleMilliseconds: Int

    init(
        capturer: any ScreenCapturing,
        contextProvider: @escaping @Sendable (DisplayGeometry) -> AccessibilitySnapshot,
        windowContextProvider: (@Sendable (String?) -> WindowContextSnapshot)? = nil,
        visualVerifierEscalator: (@Sendable (String, CapturedFrame, CapturedFrame) async -> ActionVerificationVerdict?)?,
        enableVisualActionVerifier: Bool,
        enableLocalROIGrounder: Bool,
        localGrounderModel: String,
        privacyBlackoutBundleIDs: [String],
        incognitoShieldEnabled: Bool,
        stepSettleMilliseconds: Int
    ) {
        self.capturer = capturer
        self.contextProvider = contextProvider
        self.windowContextProvider = windowContextProvider
        self.visualVerifierEscalator = visualVerifierEscalator
        self.enableVisualActionVerifier = enableVisualActionVerifier
        self.enableLocalROIGrounder = enableLocalROIGrounder
        self.localGrounderModel = localGrounderModel
        self.privacyBlackoutBundleIDs = privacyBlackoutBundleIDs
        self.incognitoShieldEnabled = incognitoShieldEnabled
        self.stepSettleMilliseconds = stepSettleMilliseconds
    }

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
        let settleBaselineLuma: [UInt8]? = request.lastMutatingOpenedApp
            ? (request.preOpenAppBaseline?.luma ?? request.beforeFrame.cgImage.map { FrameLumaFingerprint.compute(from: $0) })
            : nil
        return try? await capturer.waitForSettledFrame(
            afterEpoch: request.postMutatingEpoch,
            maxWaitMs: maxWait,
            maxDimension: request.captureMaxDimension,
            blackoutBundleIDs: privacyBlackoutBundleIDs,
            incognitoShieldEnabled: incognitoShieldEnabled,
            baselineLuma: settleBaselineLuma
        )
    }

    func maxWaitMs(for request: PostActionSettleRequest) async -> Int {
        // Cold-launched apps can take longer than 400 ms to put a drawn
        // window on screen; compare against the preserved pre-action
        // fingerprint so ring-buffer eviction does not mistake an
        // already-painted window for an unchanged cold launch.
        if request.openedApp {
            let previousBundleID = request.beforeWindow.frontmostBundleID
            let geometry = request.beforeFrame.geometry
            let lightProvider = windowContextProvider
            let fullProvider = contextProvider
            return await Self.openAppSettleMaxWaitMs(
                preActionBaseline: request.preOpenAppBaseline,
                preActionCGImage: request.beforeFrame.cgImage,
                turnBaselineEpoch: request.turnBaselineEpoch,
                preFrontmostBundleID: previousBundleID,
                postFrontmostBundleIDProvider: {
                    lightProvider?(previousBundleID).frontmostBundleID
                        ?? fullProvider(geometry).windowContext.frontmostBundleID
                },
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
        let lumaDelta = caretOnly ? 0.0 : FrameLumaFingerprint.normalizedMeanAbsoluteDifference(beforeLuma, afterLuma)
        let changedTileFraction = caretOnly ? 0.0 : FrameLumaFingerprint.tileChangeFraction(beforeLuma, afterLuma)
        if !caretOnly && (changedTileFraction >= 0.125 || lumaDelta >= 0.03) {
            return .confirmed(reason: "Visible screen transition confirmed")
        }
        let afterWindow: WindowContextSnapshot
        if let windowContextProvider {
            let rawAfter = windowContextProvider(beforeWindow.frontmostBundleID)
            afterWindow = AccessibilityInspector.privacyFilteredSnapshot(
                AccessibilitySnapshot(windowContext: rawAfter, elements: []),
                blackoutBundleIDs: privacyBlackoutBundleIDs,
                incognitoShieldEnabled: incognitoShieldEnabled
            ).windowContext
        } else {
            afterWindow = contextProvider(settledFrame.geometry).windowContext
        }
        let context = ActionVerificationContext(
            actionSummary: actionSummary,
            beforeWindow: beforeWindow,
            afterWindow: afterWindow,
            lumaDelta: lumaDelta,
            changedTileFraction: changedTileFraction,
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
        await openAppSettleMaxWaitMs(
            preActionBaseline: preActionBaseline,
            preActionCGImage: preActionCGImage,
            turnBaselineEpoch: turnBaselineEpoch,
            preFrontmostBundleID: preFrontmostBundleID,
            postFrontmostBundleIDProvider: { postFrontmostBundleID },
            capturer: capturer
        )
    }

    static func openAppSettleMaxWaitMs(
        preActionBaseline: (luma: [UInt8], epoch: UInt64)? = nil,
        preActionCGImage: CGImage?,
        turnBaselineEpoch: UInt64,
        preFrontmostBundleID: String = "",
        postFrontmostBundleIDProvider: @Sendable () -> String,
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
        let postFrontmostBundleID = postFrontmostBundleIDProvider()
        if !postFrontmostBundleID.isEmpty && postFrontmostBundleID != preFrontmostBundleID {
            return paintedAppMaxWaitMs
        }
        return coldLaunchMaxWaitMs
    }
}
