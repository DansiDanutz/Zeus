import CoreGraphics
import Foundation
import os
import Testing
@testable import ZeusBrain
@testable import ZeusCore
@testable import ZeusDesktop

private struct ServicesTestError: Error {}

private actor ServicesCapturer: ScreenCapturing {
    struct SettleCall: Sendable, Equatable {
        let afterEpoch: UInt64
        let maxWaitMs: Int
        let maxDimension: Int
        let blackoutBundleIDs: [String]
        let incognitoShieldEnabled: Bool
        let hadBaselineLuma: Bool
    }

    private let settledFrame: CapturedFrame?
    private let lumaDelta: Double?
    private(set) var settleCalls: [SettleCall] = []

    init(settledFrame: CapturedFrame? = nil, lumaDelta: Double? = nil) {
        self.settledFrame = settledFrame
        self.lumaDelta = lumaDelta
    }

    func capture(maxDimension: Int, blackoutBundleIDs: [String]) async throws -> CapturedFrame {
        guard let settledFrame else { throw ServicesTestError() }
        return settledFrame
    }

    func waitForSettledFrame(
        afterEpoch: UInt64,
        maxWaitMs: Int,
        maxDimension: Int,
        blackoutBundleIDs: [String],
        incognitoShieldEnabled: Bool
    ) async throws -> CapturedFrame {
        try await waitForSettledFrame(
            afterEpoch: afterEpoch,
            maxWaitMs: maxWaitMs,
            maxDimension: maxDimension,
            blackoutBundleIDs: blackoutBundleIDs,
            incognitoShieldEnabled: incognitoShieldEnabled,
            baselineLuma: nil
        )
    }

    func waitForSettledFrame(
        afterEpoch: UInt64,
        maxWaitMs: Int,
        maxDimension: Int,
        blackoutBundleIDs: [String],
        incognitoShieldEnabled: Bool,
        baselineLuma: [UInt8]?
    ) async throws -> CapturedFrame {
        settleCalls.append(SettleCall(
            afterEpoch: afterEpoch,
            maxWaitMs: maxWaitMs,
            maxDimension: maxDimension,
            blackoutBundleIDs: blackoutBundleIDs,
            incognitoShieldEnabled: incognitoShieldEnabled,
            hadBaselineLuma: baselineLuma != nil
        ))
        guard let settledFrame else { throw ServicesTestError() }
        return settledFrame
    }

    func latestNormalizedDifference(
        fromLuma baselineLuma: [UInt8],
        afterEpoch: UInt64
    ) async -> (delta: Double, changedTileFraction: Double)? {
        lumaDelta.map { ($0, 0) }
    }
}

private actor CallCounter {
    private(set) var count = 0
    func increment() { count += 1 }
}

private let testGeometry = DisplayGeometry(logicalWidth: 1000, logicalHeight: 500, imageWidth: 320, imageHeight: 160)

/// Black frame with an optional rectangle painted at `gray` (0...1). `hasImage: false` mimics AX-only frames.
private func makeFrame(
    rect: CGRect? = nil,
    gray: CGFloat = 1,
    hasImage: Bool = true
) throws -> CapturedFrame {
    let context = try #require(CGContext(
        data: nil, width: 320, height: 160, bitsPerComponent: 8, bytesPerRow: 320 * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ))
    context.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 320, height: 160))
    if let rect {
        context.setFillColor(red: gray, green: gray, blue: gray, alpha: 1)
        context.fill(rect)
    }
    let image = context.makeImage()
    return CapturedFrame(
        geometry: testGeometry,
        imageData: Data(),
        mimeType: "image/jpeg",
        cgImage: hasImage ? image : nil,
        thumbnail16x16: []
    )
}

private func makeElement(id: Int, title: String, x: Double, y: Double, width: Double, height: Double) -> UIElementSummary {
    UIElementSummary(
        elementID: id, role: "AXButton", title: title,
        frameX: x, frameY: y, frameWidth: width, frameHeight: height,
        normalizedCenterX: 0, normalizedCenterY: 0
    )
}

private func click(_ target: ActionTarget) -> DesktopAction {
    .click(target: target, button: .left, clicks: 1)
}

private func gridPoint(_ x: Double, _ y: Double) -> ActionTarget {
    .point(PointSpec(x: x, y: y, unit: .grid1000))
}

@Suite("AgentSessionServicesTests")
struct AgentSessionServicesTests {
    // MARK: - ActionTargetResolver

    private func makeResolver(
        grounder: (@Sendable (String, CGImage, DisplayGeometry) async -> CGPoint?)? = nil,
        ocr: @escaping @Sendable (CGImage, DisplayGeometry) async throws -> [OCRTextItem] = { _, _ in [] }
    ) -> ActionTargetResolver {
        ActionTargetResolver(
            localGrounderProvider: grounder,
            ocrProvider: ocr,
            enableLocalROIGrounder: false,
            localGrounderModel: "unused"
        )
    }

    @Test("Point targets map to logical coordinates and take the innermost element label")
    func resolvesPointWithInnermostLabel() async throws {
        let elements = [
            makeElement(id: 1, title: "Toolbar", x: 0, y: 0, width: 1000, height: 500),
            makeElement(id: 2, title: "Save", x: 480, y: 230, width: 40, height: 40),
        ]
        let resolved = try await makeResolver().resolveActionTargets(
            action: click(gridPoint(500, 500)), frame: makeFrame(), axElements: elements
        )
        let point = try #require(resolved.primaryPoint)
        #expect(abs(point.x - 500) < 1 && abs(point.y - 250) < 1)
        #expect(resolved.resolvedLabel == "Save")
        #expect(makeResolver().nearestElementLabel(x: 2000, y: 2000, in: elements) == nil)
    }

    @Test("Element IDs resolve to the element center and unknown IDs throw targetNotFound")
    func resolvesElementID() async throws {
        let resolver = makeResolver()
        let elements = [makeElement(id: 7, title: "OK", x: 100, y: 100, width: 40, height: 20)]
        let frame = try makeFrame()
        let hit = try await resolver.resolveSingleTarget(.elementID(7), frame: frame, axElements: elements)
        #expect(hit.point == CGPoint(x: 120, y: 110))
        #expect(hit.label == "OK")

        await #expect {
            _ = try await resolver.resolveSingleTarget(.elementID(99), frame: frame, axElements: elements)
        } throws: { error in
            guard case AgentSessionError.targetNotFound = error else { return false }
            return true
        }
    }

    @Test("Queries try accessibility, then OCR, then the injected grounder")
    func queryFallbackOrder() async throws {
        let ocrCalls = CallCounter()
        let grounderCalls = CallCounter()
        let resolver = makeResolver(
            grounder: { query, _, _ in
                await grounderCalls.increment()
                return query == "purple squiggle" ? CGPoint(x: 11, y: 22) : nil
            },
            ocr: { _, _ in
                await ocrCalls.increment()
                return [OCRTextItem(
                    text: "Checkout", confidence: 1, logicalX: 200, logicalY: 100,
                    logicalWidth: 100, logicalHeight: 20, normalizedCenterX: 250, normalizedCenterY: 220
                )]
            }
        )
        let frame = try makeFrame()
        let elements = [makeElement(id: 1, title: "Submit", x: 0, y: 0, width: 100, height: 20)]

        let ax = try await resolver.resolveSingleTarget(.query("Submit"), frame: frame, axElements: elements)
        #expect(ax.point == CGPoint(x: 50, y: 10))
        #expect(await ocrCalls.count == 0)

        let ocr = try await resolver.resolveSingleTarget(.query("Checkout"), frame: frame, axElements: elements)
        #expect(ocr.point == CGPoint(x: 250, y: 110))
        #expect(await grounderCalls.count == 0)

        let grounded = try await resolver.resolveSingleTarget(.query("purple squiggle"), frame: frame, axElements: elements)
        #expect(grounded.point == CGPoint(x: 11, y: 22))
        #expect(grounded.label == "purple squiggle")

        await #expect(throws: AgentSessionError.self) {
            _ = try await resolver.resolveSingleTarget(.query("zzz missing"), frame: frame, axElements: elements)
        }
    }

    @Test("Queries skip OCR and the grounder when the frame has no pixels")
    func queryWithoutPixelsSkipsVision() async throws {
        let visionCalls = CallCounter()
        let resolver = makeResolver(
            grounder: { _, _, _ in await visionCalls.increment(); return .zero },
            ocr: { _, _ in await visionCalls.increment(); return [] }
        )
        let frame = try makeFrame(hasImage: false)
        await #expect(throws: AgentSessionError.self) {
            _ = try await resolver.resolveSingleTarget(.query("Submit"), frame: frame, axElements: [])
        }
        #expect(await visionCalls.count == 0)
    }

    @Test("Drag, arc and targetless actions fill the matching ResolvedTargets fields")
    func resolvesCompoundActions() async throws {
        let resolver = makeResolver()
        let frame = try makeFrame()

        let drag = try await resolver.resolveActionTargets(
            action: .drag(from: gridPoint(100, 100), to: gridPoint(900, 900)), frame: frame, axElements: []
        )
        let start = try #require(drag.primaryPoint)
        let end = try #require(drag.secondaryPoint)
        #expect(start.x < end.x && start.y < end.y)

        let arc = try await resolver.resolveActionTargets(
            action: .drawArc(center: PointSpec(x: 0, y: 0, unit: .grid1000), radius: 200, startDeg: 0, endDeg: 360),
            frame: frame, axElements: []
        )
        let points = try #require(arc.points)
        #expect(points.count >= 21)
        #expect(points.allSatisfy { $0[0] >= 1 && $0[0] <= 999 && $0[1] >= 1 && $0[1] <= 499 })

        let hotkey = try await resolver.resolveActionTargets(action: .hotkey(keys: ["cmd", "s"]), frame: frame, axElements: [])
        #expect(hotkey.primaryPoint == nil && hotkey.points == nil && hotkey.resolvedLabel == nil)
    }

    // MARK: - PostActionSettler

    private func makeSettler(
        capturer: ServicesCapturer = ServicesCapturer(),
        afterWindow: WindowContextSnapshot = WindowContextSnapshot(),
        escalator: (@Sendable (String, CapturedFrame, CapturedFrame) async -> ActionVerificationVerdict?)? = nil,
        verifierEnabled: Bool = true
    ) -> PostActionSettler {
        PostActionSettler(
            capturer: capturer,
            contextProvider: { _ in AccessibilitySnapshot(windowContext: afterWindow, elements: []) },
            visualVerifierEscalator: escalator,
            enableVisualActionVerifier: verifierEnabled,
            enableLocalROIGrounder: false,
            localGrounderModel: "unused",
            privacyBlackoutBundleIDs: ["com.example.secret"],
            incognitoShieldEnabled: true,
            stepSettleMilliseconds: 1
        )
    }

    private func makeRequest(
        frame: CapturedFrame,
        beforeWindow: WindowContextSnapshot = WindowContextSnapshot(),
        sentInput: Bool = true,
        epoch: UInt64 = 5,
        openedApp: Bool = false,
        lastMutatingOpenedApp: Bool? = nil,
        openedAppName: String? = nil,
        openedAppBundleID: String? = nil,
        typedText: Bool = false,
        movedOnly: Bool = false
    ) -> PostActionSettleRequest {
        PostActionSettleRequest(
            beforeFrame: frame, beforeWindow: beforeWindow, sentInput: sentInput,
            postMutatingEpoch: epoch, turnBaselineEpoch: 4, preOpenAppBaseline: nil,
            openedApp: openedApp, lastMutatingOpenedApp: lastMutatingOpenedApp,
            openedAppName: openedAppName, openedAppBundleID: openedAppBundleID, typedText: typedText, movedOnly: movedOnly, captureMaxDimension: 960
        )
    }

    @Test("Settle ceiling depends on what the turn dispatched")
    func settleCeilingByActionKind() async throws {
        let settler = makeSettler()
        let frame = try makeFrame()
        #expect(await settler.maxWaitMs(for: makeRequest(frame: frame)) == 250)
        #expect(await settler.maxWaitMs(for: makeRequest(frame: frame, movedOnly: true)) == 80)
        #expect(await settler.maxWaitMs(for: makeRequest(frame: frame, typedText: true, movedOnly: true)) == 180)
    }

    @Test("openApp ceiling shortens once the window painted or the frontmost app switched")
    func openAppCeiling() async throws {
        let frame = try makeFrame()
        let request = makeRequest(
            frame: frame, beforeWindow: WindowContextSnapshot(frontmostBundleID: "com.apple.finder"), openedApp: true
        )
        #expect(await makeSettler(capturer: ServicesCapturer(lumaDelta: 0.5)).maxWaitMs(for: request) == 120)
        #expect(await makeSettler(capturer: ServicesCapturer(lumaDelta: 0.001)).maxWaitMs(for: request) == 1200)

        let switched = makeSettler(afterWindow: WindowContextSnapshot(frontmostBundleID: "com.apple.Notes"))
        #expect(await switched.maxWaitMs(for: request) == 120)
        let unswitched = makeSettler(afterWindow: WindowContextSnapshot(frontmostBundleID: "com.apple.finder"))
        #expect(await unswitched.maxWaitMs(for: request) == 1200)
    }

    @Test("Streaming settle passes epoch, dimension and privacy config to the capturer")
    func settleForwardsCaptureConfig() async throws {
        let frame = try makeFrame()
        let capturer = ServicesCapturer(settledFrame: frame)
        let settled = await makeSettler(capturer: capturer).settle(makeRequest(frame: frame))
        #expect(settled != nil)
        #expect(await capturer.settleCalls == [ServicesCapturer.SettleCall(
            afterEpoch: 5, maxWaitMs: 250, maxDimension: 960,
            blackoutBundleIDs: ["com.example.secret"], incognitoShieldEnabled: true,
            hadBaselineLuma: false
        )])
    }

    /// Returns how many window polls had happened when the settled frame was requested. Time only
    /// advances through the settler's own sleeps, so the count does not depend on the machine.
    private func pollsAfterLaunch(
        of name: String?, windows: [WindowContextSnapshot], openedApp: Bool = true,
        from before: WindowContextSnapshot = editor, epoch: UInt64 = 5, bundleID: String? = nil
    ) async throws -> Int {
        let polls = OSAllocatedUnfairLock(initialState: 0)
        let clock = OSAllocatedUnfairLock(initialState: 0)
        let frame = try makeFrame()
        let settler = PostActionSettler(
            capturer: ServicesCapturer(settledFrame: frame, lumaDelta: 0.4),
            contextProvider: { _ in AccessibilitySnapshot(windowContext: WindowContextSnapshot(), elements: []) },
            windowContextProvider: { _ in
                windows[min(polls.withLock { $0 += 1; return $0 }, windows.count) - 1]
            },
            visualVerifierEscalator: nil, enableVisualActionVerifier: true, enableLocalROIGrounder: false,
            localGrounderModel: "unused", privacyBlackoutBundleIDs: [], incognitoShieldEnabled: true,
            stepSettleMilliseconds: 1,
            makePollTimer: {
                PollTimer(elapsedMs: { Double(clock.withLock { $0 }) }, sleep: { ms in clock.withLock { $0 += ms } })
            }
        )
        let request = makeRequest(
            frame: frame, beforeWindow: before, epoch: epoch, openedApp: openedApp, openedAppName: name,
            openedAppBundleID: bundleID
        )
        #expect((await settler.settle(request) != nil) == (epoch > 0))
        return polls.withLock { $0 }
    }

    private static let editor = WindowContextSnapshot(
        frontmostAppName: "Editor", frontmostBundleID: "com.example.editor", windowNumber: 7
    )
    private static let calculatorWithoutWindow = WindowContextSnapshot(
        frontmostAppName: "Calculator", frontmostBundleID: "com.apple.calculator"
    )
    private static let calculator = WindowContextSnapshot(
        frontmostAppName: "Calculator", frontmostBundleID: "com.apple.calculator", windowNumber: 42
    )
    private static let pollLimit = PostActionSettler.coldLaunchMaxWaitMs / PostActionSettler.windowPollMs
    private static let gracePolls = PostActionSettler.activationGraceMs / PostActionSettler.windowPollMs + 1

    @Test("A launch waits for the app's own window even when the screen behind it is changing")
    func launchWaitsForWindow() async throws {
        let launching = Self.calculatorWithoutWindow
        #expect(try await pollsAfterLaunch(of: "Calculator", windows: [Self.editor, launching, launching, Self.calculator]) == 4)
        #expect(try await pollsAfterLaunch(of: "Calculator", windows: [Self.calculator]) == 1)
        #expect(try await pollsAfterLaunch(of: "Calculator", windows: [launching], openedApp: false) == 0)
    }

    @Test("A slow launch is not mistaken for the previous app or an unrelated one")
    func launchIgnoresOtherWindows() async throws {
        let chat = WindowContextSnapshot(frontmostAppName: "Chat", frontmostBundleID: "com.example.chat", windowNumber: 9)
        let slow = Array(repeating: Self.editor, count: Self.gracePolls + 5) + [chat, Self.calculator]
        #expect(try await pollsAfterLaunch(of: "Calculator", windows: slow) == slow.count)
    }

    @Test("A similarly named app in front is not mistaken for the one being opened")
    func launchIgnoresSimilarName() async throws {
        let canary = WindowContextSnapshot(
            frontmostAppName: "Google Chrome Canary", frontmostBundleID: "com.google.Chrome.canary", windowNumber: 3
        )
        let chrome = WindowContextSnapshot(
            frontmostAppName: "Google Chrome", frontmostBundleID: "com.google.Chrome", windowNumber: 4
        )
        let slow = Array(repeating: canary, count: Self.gracePolls + 5) + [chrome]
        #expect(try await pollsAfterLaunch(of: "Google Chrome", windows: slow, from: canary) == slow.count)
        // Coming forward while Chrome is still launching.
        #expect(try await pollsAfterLaunch(of: "Google Chrome", windows: [Self.editor, canary, canary, chrome], bundleID: "com.google.Chrome") == 4)
        // Another app with the very same name was already in front.
        let namesake = WindowContextSnapshot(
            frontmostAppName: "Google Chrome", frontmostBundleID: "com.example.chrome", windowNumber: 5
        )
        let behindNamesake = Array(repeating: namesake, count: Self.gracePolls + 5) + [chrome]
        #expect(try await pollsAfterLaunch(
            of: "Google Chrome", windows: behindNamesake, from: namesake, bundleID: "com.google.Chrome"
        ) == behindNamesake.count)
    }

    @Test("A launch waits for its window even without a screen stream")
    func launchWaitsWithoutStream() async throws {
        let windows = [Self.editor, Self.calculatorWithoutWindow, Self.calculator]
        #expect(try await pollsAfterLaunch(of: "Calculator", windows: windows, epoch: 0) == 3)
    }

    @Test("A launch that never shows a window stops waiting at the cold-launch limit")
    func launchWindowWaitIsBounded() async throws {
        #expect(try await pollsAfterLaunch(of: "Calculator", windows: [Self.calculatorWithoutWindow]) == Self.pollLimit)
    }

    @Test("Reopening the front app, or a URL in it, waits only the short grace period", arguments: ["Editor", nil])
    func reopeningFrontAppIsQuick(name: String?) async throws {
        #expect(try await pollsAfterLaunch(of: name, windows: [Self.editor]) == Self.gracePolls)
    }

    @Test("openApp settle avoids contextProvider when luma diff exists and passes baseline only when openApp was last")
    func settleSkipsContextAndGatesBaselineLuma() async throws {
        let contextCalls = OSAllocatedUnfairLock(initialState: 0)
        let frame = try makeFrame()
        let capturer = ServicesCapturer(settledFrame: frame, lumaDelta: 0.4)
        let settler = PostActionSettler(
            capturer: capturer,
            contextProvider: { _ in
                contextCalls.withLock { $0 += 1 }
                return AccessibilitySnapshot(windowContext: WindowContextSnapshot(frontmostBundleID: "com.apple.calculator"), elements: [])
            },
            visualVerifierEscalator: nil,
            enableVisualActionVerifier: true,
            enableLocalROIGrounder: false,
            localGrounderModel: "unused",
            privacyBlackoutBundleIDs: [],
            incognitoShieldEnabled: true,
            stepSettleMilliseconds: 1
        )
        #expect(await settler.maxWaitMs(for: makeRequest(frame: frame, openedApp: true)) == 120)
        #expect(contextCalls.withLock { $0 } == 0)

        _ = await settler.settle(makeRequest(frame: frame, openedApp: true, lastMutatingOpenedApp: true))
        _ = await settler.settle(makeRequest(frame: frame, openedApp: true, lastMutatingOpenedApp: false))
        let calls = await capturer.settleCalls
        #expect(calls.count == 2)
        #expect(calls[0].hadBaselineLuma == true)
        #expect(calls[1].hadBaselineLuma == false)
    }

    @Test("verify short-circuits visual transitions without calling contextProvider")
    func verifySkipsContextOnVisibleTransition() async throws {
        let contextCalls = OSAllocatedUnfairLock(initialState: 0)
        let before = try makeFrame()
        let painted = try makeFrame(rect: CGRect(x: 0, y: 0, width: 320, height: 160))
        let settler = PostActionSettler(
            capturer: ServicesCapturer(),
            contextProvider: { _ in
                contextCalls.withLock { $0 += 1 }
                return AccessibilitySnapshot(windowContext: WindowContextSnapshot(), elements: [])
            },
            visualVerifierEscalator: nil,
            enableVisualActionVerifier: true,
            enableLocalROIGrounder: false,
            localGrounderModel: "unused",
            privacyBlackoutBundleIDs: [],
            incognitoShieldEnabled: true,
            stepSettleMilliseconds: 1
        )
        let verdict = await settler.verify(
            actionSummary: "open app Calculator",
            beforeFrame: before,
            beforeWindow: WindowContextSnapshot(frontmostBundleID: "com.apple.finder"),
            settledFrame: painted
        )
        #expect(verdict == .confirmed(reason: "Visible screen transition confirmed"))
        #expect(contextCalls.withLock { $0 } == 0)
    }

    @Test("Settle returns nil without capturing when idle or non-streaming, and nil when capture fails")
    func settleWithoutFrame() async throws {
        let frame = try makeFrame()
        let capturer = ServicesCapturer(settledFrame: frame)
        let settler = makeSettler(capturer: capturer)
        #expect(await settler.settle(makeRequest(frame: frame, sentInput: false)) == nil)
        #expect(await settler.settle(makeRequest(frame: frame, epoch: 0)) == nil)
        #expect(await capturer.settleCalls.isEmpty)

        #expect(await makeSettler().settle(makeRequest(frame: frame)) == nil)
    }

    @Test("Verification contradicts unchanged screens and confirms visible or window changes")
    func verifyLocalVerdicts() async throws {
        let before = try makeFrame()
        let painted = try makeFrame(rect: CGRect(x: 0, y: 0, width: 320, height: 160))
        let window = WindowContextSnapshot()

        let unchanged = await makeSettler().verify(
            actionSummary: "click Save", beforeFrame: before, beforeWindow: window, settledFrame: before
        )
        #expect(unchanged == .contradicted(reason: "Screen did not visibly change after click Save"))

        let visible = await makeSettler().verify(
            actionSummary: "click", beforeFrame: before, beforeWindow: window, settledFrame: painted
        )
        #expect(visible == .confirmed(reason: "Visible screen transition confirmed"))

        let retitled = await makeSettler(afterWindow: WindowContextSnapshot(windowTitle: "New")).verify(
            actionSummary: "click", beforeFrame: before, beforeWindow: window, settledFrame: before
        )
        #expect(retitled == .confirmed(reason: "Window or focus state updated after action"))
    }

    @Test("Only ambiguous changes escalate to the injected visual verifier")
    func verifyEscalatesAmbiguousChange() async throws {
        let calls = CallCounter()
        let settler = makeSettler(escalator: { summary, _, _ in
            await calls.increment()
            return .contradicted(reason: "vlm: \(summary)")
        })
        let before = try makeFrame()
        // Uniform faint wash: mean delta ~0.012, below both the per-tile and confirm thresholds.
        let faint = try makeFrame(rect: CGRect(x: 0, y: 0, width: 320, height: 160), gray: 0.012)
        let window = WindowContextSnapshot()

        _ = await settler.verify(actionSummary: "click", beforeFrame: before, beforeWindow: window, settledFrame: before)
        #expect(await calls.count == 0)

        let verdict = await settler.verify(actionSummary: "click", beforeFrame: before, beforeWindow: window, settledFrame: faint)
        #expect(verdict == .contradicted(reason: "vlm: click"))
        #expect(await calls.count == 1)
    }

    @Test("Verification is skipped when disabled or when a frame has no pixels")
    func verifySkips() async throws {
        let frame = try makeFrame()
        let axOnlyFrame = try makeFrame(hasImage: false)
        let window = WindowContextSnapshot()
        #expect(await makeSettler(verifierEnabled: false).verify(
            actionSummary: "click", beforeFrame: frame, beforeWindow: window, settledFrame: frame
        ) == nil)
        #expect(await makeSettler().verify(
            actionSummary: "click", beforeFrame: axOnlyFrame, beforeWindow: window, settledFrame: frame
        ) == nil)
    }

    // MARK: - StuckLoopDetector

    private func record(_ action: DesktopAction, at point: CGPoint? = nil) -> ExecutedMutatingRecord {
        ExecutedMutatingRecord(action: action, resolvedPoint: point)
    }

    @Test("Two unchanged repeats trigger a recovery hint and a frame change clears it")
    func stuckLoopLifecycle() {
        var detector = StuckLoopDetector()
        let save = record(.hotkey(keys: ["cmd", "s"]))

        detector.recordExecuted(save)
        #expect(detector.lastExecutedAction?.action == save.action)
        detector.observeStep(frameChanged: false, hasPreviousFrame: true)
        #expect(detector.lastExecutedAction == nil)
        #expect(detector.consecutiveUnchangedCount == 1)
        #expect(detector.recoveryHint == nil)

        detector.recordExecuted(save)
        detector.observeStep(frameChanged: false, hasPreviousFrame: true)
        #expect(detector.isStuck)
        #expect(detector.recoveryHint == PlannerPrompt.stuckLoopRecoveryHint(
            repeatedActionSummary: save.action.summary, repeatCount: 2
        ))

        detector.recordExecuted(save)
        detector.observeStep(frameChanged: true, hasPreviousFrame: true)
        #expect(!detector.isStuck)
        #expect(detector.baseline == nil && detector.lastExecutedAction == nil)
    }

    @Test("The same click taken back twice is a loop, although the screen changes each time")
    func undoneActionIsALoop() {
        func hint(after actions: [ExecutedMutatingRecord]) -> String? {
            var detector = StuckLoopDetector()
            for action in actions {
                detector.recordExecuted(action)
                detector.observeStep(frameChanged: true, hasPreviousFrame: true)
            }
            return detector.recoveryHint
        }
        let menu = record(click(gridPoint(700, 330)), at: CGPoint(x: 700, y: 330)), other = record(click(gridPoint(100, 100)), at: CGPoint(x: 100, y: 100))
        let esc = record(.hotkey(keys: ["esc"])), escape = record(.hotkey(keys: ["Escape"])), next = record(.hotkey(keys: ["tab"]))
        #expect(hint(after: [menu, esc, menu, escape]) == PlannerPrompt.undoneLoopRecoveryHint(actionSummary: menu.action.summary))
        #expect(hint(after: [menu, esc, menu, escape, next]) == nil)
        #expect(hint(after: [menu, esc, menu]) == nil)
        #expect(hint(after: [menu, esc, other, esc]) == nil)
        #expect(hint(after: [menu, next, menu, next]) == nil)
        #expect(hint(after: [esc, esc, esc, esc]) == nil)
    }

    @Test("A different action restarts the count and an idle step resets it")
    func stuckLoopRestartsAndResets() {
        var detector = StuckLoopDetector()
        detector.recordExecuted(record(.hotkey(keys: ["cmd", "s"])))
        detector.observeStep(frameChanged: false, hasPreviousFrame: true)
        detector.recordExecuted(record(.openApp(name: "Notes")))
        detector.observeStep(frameChanged: false, hasPreviousFrame: true)
        #expect(detector.consecutiveUnchangedCount == 1)
        #expect(detector.baseline?.action == .openApp(name: "Notes"))

        detector.observeStep(frameChanged: false, hasPreviousFrame: false)
        #expect(detector.consecutiveUnchangedCount == 1)
        detector.observeStep(frameChanged: false, hasPreviousFrame: true)
        #expect(detector.consecutiveUnchangedCount == 0)
        #expect(detector.baseline == nil)
    }

    @Test("Action similarity ignores small coordinate jitter, case and click multiplicity")
    func actionSimilarity() {
        let origin = record(click(gridPoint(100, 100)), at: CGPoint(x: 100, y: 100))
        let jitter = record(.doubleClick(target: gridPoint(110, 100)), at: CGPoint(x: 110, y: 100))
        let far = record(click(gridPoint(200, 100)), at: CGPoint(x: 200, y: 100))
        #expect(StuckLoopDetector.areSimilarMutatingActions(origin, jitter))
        #expect(!StuckLoopDetector.areSimilarMutatingActions(origin, far))

        #expect(StuckLoopDetector.areSimilarMutatingActions(
            record(.typeText(text: "Hello ", submit: false)), record(.typeText(text: "hello", submit: true))
        ))
        #expect(StuckLoopDetector.areSimilarMutatingActions(
            record(.scroll(target: nil, deltaX: 0, deltaY: -100)), record(.scroll(target: nil, deltaX: 0, deltaY: -300))
        ))
        #expect(!StuckLoopDetector.areSimilarMutatingActions(
            record(.scroll(target: nil, deltaX: 0, deltaY: -100)), record(.scroll(target: nil, deltaX: 0, deltaY: 100))
        ))
        #expect(!StuckLoopDetector.areSimilarMutatingActions(origin, record(.openApp(name: "Notes"))))
    }

    @Test("Target similarity compares identities before falling back to resolved points")
    func targetSimilarity() {
        let point = CGPoint(x: 10, y: 10)
        #expect(!StuckLoopDetector.targetsAreSimilar(.elementID(1), point, .elementID(2), point))
        #expect(StuckLoopDetector.targetsAreSimilar(.query(" Save"), nil, .query("save"), nil))
        #expect(StuckLoopDetector.targetsAreSimilar(.elementID(1), point, .query("Save"), point))
        #expect(!StuckLoopDetector.targetsAreSimilar(.elementID(1), nil, .query("Save"), nil))
    }
}
