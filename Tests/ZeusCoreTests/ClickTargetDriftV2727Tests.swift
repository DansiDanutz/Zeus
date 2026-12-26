import Foundation
import Synchronization
import Testing
import ZeusBrain
import ZeusCore
import ZeusDesktop

private final class DriftCapture: ScreenCapturing {
    let invalidations = Mutex(0)
    let settledAfter = Mutex<[UInt64]>([])
    let returnStale: Bool

    enum Fallback { case fresh, stale, unverified }
    let fallback: Fallback?
    let beforeDrift = ContinuousClock.now

    init(returnStale: Bool, fallback: Fallback?) {
        self.returnStale = returnStale
        self.fallback = fallback
    }

    func currentFrameEpoch() async -> UInt64 { invalidations.withLock { 10 + UInt64($0) * 2 } }

    func capture(maxDimension: Int, blackoutBundleIDs: [String]) async throws -> CapturedFrame {
        let epoch = await currentFrameEpoch()
        let cold = epoch > 10 ? fallback : nil
        let startedAt: ContinuousClock.Instant? = switch cold {
        case .fresh: .now
        case .stale: beforeDrift
        case .unverified, nil: nil
        }
        let streamEpoch = returnStale && epoch > 10 ? epoch : epoch + 1
        return CapturedFrame(geometry: SyntheticScreenCapture().geometry, imageData: Data(),
                             mimeType: "image/jpeg", cgImage: nil, thumbnail16x16: [UInt8(epoch)],
                             epoch: cold == nil ? streamEpoch : 0, coldCaptureStartedAt: startedAt)
    }

    func waitForSettledFrame(afterEpoch: UInt64, maxWaitMs: Int, maxDimension: Int,
                             blackoutBundleIDs: [String]) async throws -> CapturedFrame {
        settledAfter.withLock { $0.append(afterEpoch) }
        return try await capture(maxDimension: maxDimension, blackoutBundleIDs: blackoutBundleIDs)
    }

    func invalidateCachedFrame() async {
        invalidations.withLock { $0 += 1 }
    }
}

private let fieldClick = DesktopAction.click(target: .elementID(1), button: .left, clicks: 1)

private final class DriftPlanner: VisionPlannerClient {
    let requests = Mutex<[PlannerRequest]>([])
    let turns: [[DesktopAction]]

    init(turns: [[DesktopAction]]) { self.turns = turns }
    func ping() async throws -> PingResult { throw CancellationError() }
    func planNextStep(request: PlannerRequest) async throws -> PlannerResponse { throw CancellationError() }

    func streamNextStep(request: PlannerRequest) -> AsyncThrowingStream<PlannerStreamEvent, Error> {
        requests.withLock { $0.append(request) }
        let actions = request.step <= turns.count ? turns[request.step - 1] : [.done(summary: "Finished")]
        return AsyncThrowingStream { stream in
            for action in actions { stream.yield(.action(action)) }
            // The assistant can also echo field contents in its rationale.
            let reply = actions.map(\.summary).joined(separator: "\n") + request.windowContext.focusedValuePreview
            stream.yield(.completed(modelUsed: "test", latencyMs: 1, ttftMs: 1, usage: nil, rawAssistantText: reply))
            stream.finish()
        }
    }
}

struct ClickTargetDriftV2727Tests {
    private struct Outcome {
        let result: Result<String, Error>
        let operations: [String]
        let steps: [Int]
        let skipped: [TranscriptStep]
        let audit: String
        let presses: Int
        let epochs: [UInt64]
        let settledAfter: [UInt64]
        let transcript: String
        let history: [String]
        let anchors: [String]
        let priorTurns: [AppendOnlyTurn]
        let observedRecipient: Bool
    }

    private func run(
        action: DesktopAction = fieldClick,
        labels: [String?] = ["To", "Recipients"], retry: Bool = false,
        bundle: String = "com.apple.mail", liveBundle: String? = nil,
        livePID: Int32 = 23, liveWindow: UInt32 = 7, secure: Bool = false,
        review: ReviewMode = .safe, approve: Bool = true, role: String? = "AXTextField", subrole: String? = nil,
        timedOut: Bool = false, pid: Int32? = 23, title: String? = "New Message",
        hashes: [Int?] = [91], originalRole: String = "AXTextField", liveFocus: String = "AXTextField",
        identityLabels: [String?] = ["To", "Recipients", "To", "To"],
        turns: [[DesktopAction]]? = nil, privateLabel: String? = nil,
        focusedWindows: [Bool] = [true], stale: Bool = false, changeAfterRead: Int = 2, pressSucceeds: Bool = false,
        runTwice: Bool = false, recoveredFocus: String? = nil, snapshotHashes: [Int?] = [91],
        fallback: DriftCapture.Fallback? = nil, goal: String = "Select a field"
    ) async -> Outcome {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let audit = directory.appendingPathComponent("audit.jsonl")
        let capture = DriftCapture(returnStale: stale, fallback: fallback)
        let driver = DryRunInputDriver()
        let planner = DriftPlanner(turns: turns ?? (retry
            ? [[action, .typeText(text: "stale", submit: false)], [action]]
            : [[action]]))
        let presses = Mutex(0)
        let identityReads = Mutex(0)
        let learning = SelfLearningStore(memoryURL: directory.appendingPathComponent("learning.json"))
        let reads = Mutex(0)
        var config = ZeusConfig()
        config.interactionMode = .act
        config.reviewMode = review
        config.provider = .demo
        config.fastCommandRoutingEnabled = false
        config.selfLearningEnabled = privateLabel != nil
        config.useStreamingCommands = true
        config.decision2Enabled = false
        config.deepSeekFastMode = true
        config.enableVisualActionVerifier = false
        config.preferBackgroundAXClicks = true
        config.maxSteps = 4
        config.speedProfile = .fastest
        let session = AgentSession(
            goal: goal, config: config, planner: planner, capturer: capture, inputDriver: driver,
            auditLogger: AuditLogger(logURL: audit),
            contextProvider: { _ in
                let live = reads.withLock { $0 >= changeAfterRead }
                let generation = capture.invalidations.withLock { $0 }
                let refreshed = generation > 0
                var snapshotIdentities: [Int: AXClickTargetIdentity] = [:]
                if let hash = snapshotHashes[min(generation, snapshotHashes.count - 1)] {
                    snapshotIdentities[1] = AXClickTargetIdentity(
                        label: "To", role: originalRole, subrole: subrole, pid: 23, windowTitle: "New Message",
                        elementIdentityHash: hash, matchesFocusedWindow: true
                    )
                }
                let x: Double = refreshed ? 300 : 100
                let focus = live ? liveFocus : "AXTextField"
                return AccessibilitySnapshot(windowContext: WindowContextSnapshot(
                    frontmostAppName: "Mail", frontmostBundleID: live ? liveBundle ?? bundle : bundle,
                    windowTitle: "New Message", focusedRole: refreshed ? recoveredFocus ?? focus : focus,
                    isSecureTextFieldFocused: live && secure, focusedValuePreview: privateLabel ?? "",
                    frontmostPID: live ? livePID : 23,
                    windowNumber: live ? liveWindow : 7
                ), elements: [UIElementSummary(elementID: 1, role: originalRole, title: privateLabel ?? "To",
                    value: privateLabel ?? "",
                    frameX: x, frameY: 100, frameWidth: 80, frameHeight: 30,
                    normalizedCenterX: 140, normalizedCenterY: 115)], elementIdentities: snapshotIdentities)
            },
            ocrProvider: { _, _ in [] }, sessionsDirectory: directory.appendingPathComponent("sessions"),
            learningStore: learning,
            backgroundPressProvider: { _, _ in
                presses.withLock { $0 += 1 }
                return pressSucceeds
            },
            backgroundTypeProvider: { _, _, _ in false },
            closeButtonInspector: { _ in
                reads.withLock { index in
                    defer { index += 1 }
                    return labels[min(index, labels.count - 1)]
                }
            },
            clickTargetIdentityInspector: { _ in
                let index = identityReads.withLock { count in
                    defer { count += 1 }
                    return count
                }
                return AXClickTargetIdentity(
                    label: identityLabels[min(index, identityLabels.count - 1)], role: role, subrole: subrole,
                    pid: pid, windowTitle: title, timedOut: timedOut,
                    elementIdentityHash: hashes[min(index, hashes.count - 1)],
                    matchesFocusedWindow: focusedWindows[min(index, focusedWindows.count - 1)]
                )
            },
            confirmationHandler: { _ in approve }, screenLockChecker: { false }
        )
        if runTwice {
            let first = await session.run()
            if case .failure(let error) = first { Issue.record("First run failed: \(error)") }
            #expect(await session.lastTranscript?.steps.filter { $0.verdict == "skipped" }.count == 1)
        }
        let result = await session.run()
        let transcript = await session.lastTranscript
        let requests = planner.requests.withLock { $0 }
        return Outcome(result: result, operations: await driver.recordedOperations, steps: requests.map(\.step),
                       skipped: transcript?.steps.filter { $0.verdict == "skipped" } ?? [],
                       audit: (try? String(contentsOf: audit, encoding: .utf8)) ?? "",
                       presses: presses.withLock { $0 }, epochs: requests.map { $0.frame.epoch },
                       settledAfter: capture.settledAfter.withLock { $0 },
                       transcript: String(decoding: (try? JSONEncoder().encode(transcript)) ?? Data(), as: UTF8.self),
                       history: requests.flatMap(\.history), anchors: learning.load().uiAnchors.map(\.label),
                       priorTurns: requests.flatMap(\.priorTurns),
                       observedRecipient: privateLabel.map { recipient in
                           requests.contains { $0.formattedUserText().contains(recipient) }
                       } ?? false)
    }

    @Test func stableRecipientClicksOnce() async throws {
        let outcome = await run(labels: ["To"])
        _ = try outcome.result.get()
        #expect(outcome.operations == ["click(140, 115, left, x1)"])
        #expect(outcome.skipped.isEmpty)
    }

    @Test func driftDiscardsBatchAndResolvesMovedField() async throws {
        let recipient = "private@example.test"
        let outcome = await run(labels: ["To", recipient, "To", "To"], retry: true,
                                identityLabels: ["To", recipient, "To", "To"], privateLabel: recipient)
        _ = try outcome.result.get()
        #expect(outcome.operations == ["click(340, 115, left, x1)"])
        #expect(outcome.steps == [1, 2, 3])
        #expect(outcome.skipped.count == 1)
        #expect(!outcome.audit.contains(recipient))
        #expect(!outcome.transcript.contains(recipient))
        #expect(!outcome.history.joined().contains(recipient))
        #expect(outcome.anchors.isEmpty)
        #expect(!outcome.history.isEmpty)
        #expect(!outcome.transcript.isEmpty)
        #expect(outcome.presses == 1)
        #expect(outcome.audit.contains("AXTextField"))
    }

    @Test func emptyRecipientAndTokenFieldCanReobserve() async throws {
        for (role, subrole) in [("AXTextField", nil), ("AXGroup", "AXTokenField")] as [(String, String?)] {
            let outcome = await run(labels: ["To", nil, "To", "To"], retry: true, role: role, subrole: subrole,
                                    originalRole: role, identityLabels: ["To", nil, "To", "To"])
            _ = try outcome.result.get()
            #expect(outcome.skipped.count == 1)
            #expect(outcome.operations == ["click(340, 115, left, x1)"])
        }
    }

    @Test func freshObservationRequiresNewSafetyDecision() async {
        let outcome = await run(labels: ["To", "Recipients", "Send", "Send"], retry: true, approve: false)
        #expect(outcome.skipped.count == 1)
        #expect(outcome.steps == [1, 2])
        #expect(outcome.operations.isEmpty)
        #expect(outcome.audit.contains("denied"))
    }

    /// Zeus's own earlier action in the turn moved the layout: the click is dropped, not the whole task.
    @Test func layoutMovedByAnEarlierActionInTheTurnIsLookedAtAgain() async throws {
        let outcome = await run(labels: ["To", "Send"], turns: [[.hotkey(keys: ["cmd", "a"]), fieldClick]])
        _ = try outcome.result.get()
        #expect(outcome.operations == ["hotkey(cmd+a)"])
        #expect(outcome.skipped.count == 1)
        #expect(outcome.presses == 0)
    }

    /// The window opened in the turn before was still settling, as with a new Mail message.
    @Test func layoutStillSettlingAfterTheTurnBeforeIsLookedAtAgain() async throws {
        let outcome = await run(labels: ["To", "Send"], turns: [[.hotkey(keys: ["cmd", "n"])], [fieldClick]])
        _ = try outcome.result.get()
        #expect(outcome.operations == ["hotkey(cmd+n)"])
        #expect(outcome.presses == 0)
    }

    /// A refused "done" in between sends nothing, so the new window can still be settling.
    @Test func layoutStillSettlingAfterARefusedDoneIsLookedAtAgain() async throws {
        let outcome = await run(
            labels: ["To", "Send"],
            turns: [[.hotkey(keys: ["cmd", "n"])], [.done(summary: "The Mail draft is ready with the file attached.")], [fieldClick]],
            goal: "Create a Mail draft and attach /tmp/report.csv to it"
        )
        if case let .failure(error) = outcome.result { #expect(!"\(error)".contains("Click target changed")) }
        #expect(outcome.transcript.contains("rejected premature done"))
        #expect(outcome.operations == ["hotkey(cmd+n)"])
        #expect(outcome.presses == 0)
    }

    @Test func onlyRejectionsKeepTheLastInputRecent() {
        func entry(_ step: Int, _ verdict: String) -> TranscriptStep {
            TranscriptStep(step: step, actionSummary: "x", risk: "low", verdict: verdict)
        }
        var transcript = SessionTranscript(sessionID: "s", goal: "g", provider: .demo, model: "m", interactionMode: .act, reviewMode: .safe)
        transcript.steps = [entry(1, "executed"), entry(2, "rejected"), entry(3, "executed")]
        #expect(transcript.onlyRejections(after: 1, before: 2))
        #expect(transcript.onlyRejections(after: 1, before: 3))
        #expect(!transcript.onlyRejections(after: 1, before: 4))
        #expect(!transcript.onlyRejections(after: 1, before: 6))
        #expect(!transcript.onlyRejections(after: nil, before: 2))
        #expect(!transcript.onlyRejections(after: 2, before: 2))
    }

    private func expectBlocked(_ outcome: Outcome, deferrals: Int = 0) {
        guard case let .failure(error) = outcome.result,
              case let AgentSessionError.blocked(reason) = error else {
            Issue.record("Expected blocked click, got \(outcome.result)")
            return
        }
        #expect(reason == "Click target changed before input.")
        #expect(outcome.operations.isEmpty)
        #expect(outcome.skipped.count == deferrals)
        #expect(outcome.steps.count == deferrals + 1)
        #expect(outcome.presses == 0)
    }

    @Test(arguments: ["Send", "Delete", "AXCloseButton", SafetyGate.unavailableControlLabel])
    func dangerousOrMissingLabelBlocks(label: String) async {
        expectBlocked(await run(labels: ["To", label]))
    }

    @Test func uncertainIdentityBlocks() async {
        expectBlocked(await run(role: nil))
        expectBlocked(await run(role: "AXButton"))
        expectBlocked(await run(role: "AXGroup"))
        expectBlocked(await run(role: "AXGroup", subrole: "AXTokenField", originalRole: "AXButton"))
        expectBlocked(await run(subrole: "AXSecureTextField"))
        expectBlocked(await run(subrole: "AXCloseButton"))
        expectBlocked(await run(timedOut: true))
        expectBlocked(await run(pid: 24))
        expectBlocked(await run(title: "Another Message"))
        expectBlocked(await run(hashes: [nil]))
    }

    @Test func changedContextOrConfirmationBlocks() async {
        expectBlocked(await run(liveBundle: "com.apple.TextEdit"))
        expectBlocked(await run(livePID: 24))
        expectBlocked(await run(liveWindow: 8))
        expectBlocked(await run(secure: true))
        expectBlocked(await run(liveFocus: "AXTextArea"))
        expectBlocked(await run(review: .always))
        expectBlocked(await run(labels: ["Send", "To"]))
    }

    @Test func repeatedDriftStopsAfterOneDeferral() async {
        expectBlocked(await run(labels: ["To", "Recipients", "To", "Recipients"], retry: true), deferrals: 1)
    }

    @Test func ineligibleClicksBlockImmediately() async {
        let target = ActionTarget.elementID(1)
        let actions: [DesktopAction] = [
            .rightClick(target: target), .doubleClick(target: target), .tripleClick(target: target),
            .click(target: target, button: .right, clicks: 1), .click(target: target, button: .left, clicks: 2),
            .click(target: .point(PointSpec(x: 200, y: 150)), button: .left, clicks: 1)
        ]
        for action in actions { expectBlocked(await run(action: action)) }
        expectBlocked(await run(bundle: "com.apple.TextEdit"))
    }

    @Test func rejectedIdentityNeverReachesEitherBackend() async {
        expectBlocked(await run(hashes: [91, 92]))
        expectBlocked(await run(identityLabels: ["Other", "Recipients"]))
        expectBlocked(await run(identityLabels: ["To", "Send"]))
        for label in ["To", nil] as [String?] {
            let hits = ["To", "Recipients", label, label]
            for hashes in [[91, 91, 91, nil], [91, 91, 92, 92], [91, 91, 91, 92]] as [[Int?]] {
                expectBlocked(await run(labels: hits, retry: true, hashes: hashes, identityLabels: hits,
                                        pressSucceeds: true), deferrals: 1)
            }
        }
        expectBlocked(await run(labels: ["To", "Recipients", "To", "To"], retry: true,
                                liveWindow: 8, changeAfterRead: 4), deferrals: 1)
    }

    @Test func sameTitleDifferentAXWindowBlocks() async {
        expectBlocked(await run(focusedWindows: [false, true]))
        expectBlocked(await run(focusedWindows: [true, false]))
        expectBlocked(await run(labels: ["To", "Recipients", "To", "To"], retry: true,
                                focusedWindows: [true, true, true, false]), deferrals: 1)
    }

    @Test func heldMouseBlocksAndCleansUp() async {
        let outcome = await run(turns: [[.holdMouse(button: .left), fieldClick, .releaseMouse(button: .left)]])
        guard case .failure(AgentSessionError.blocked) = outcome.result else {
            Issue.record("Expected terminal failure with held mouse")
            return
        }
        #expect(outcome.operations == ["holdMouse(left)", "releaseMouse(left)"])
        #expect(outcome.skipped.isEmpty)
        #expect(outcome.steps == [1])
        #expect(outcome.presses == 0)
    }

    @Test func snapshotMustIdentifyTheSameFieldBeforeEitherHit() async {
        // Both point probes agree, but a different text field replaced the original.
        expectBlocked(await run(hashes: [92, 92], snapshotHashes: [91]))
        expectBlocked(await run(snapshotHashes: [nil]))
        for snapshot in [nil, 92] as [Int?] {
            expectBlocked(await run(labels: ["To", "Recipients", "To", "To"], retry: true,
                                    pressSucceeds: true, snapshotHashes: [91, snapshot]), deferrals: 1)
        }
    }

    @Test func recoveredClickNeedsPositiveFocusEvidence() async {
        for focus in ["", "  ", SafetyGate.unavailableControlLabel] {
            expectBlocked(await run(labels: ["To", "Recipients", "To", "To"], retry: true,
                                    pressSucceeds: true, recoveredFocus: focus), deferrals: 1)
        }
    }

    @Test func mouseHeldInPreviousTurnBlocksDeferralAndReleases() async {
        let outcome = await run(turns: [[.holdMouse(button: .left)], [fieldClick, .releaseMouse(button: .left)]])
        guard case .failure(AgentSessionError.blocked) = outcome.result else {
            Issue.record("A held button from an earlier turn must prevent recovery")
            return
        }
        #expect(outcome.operations == ["holdMouse(left)", "releaseMouse(left)"])
        #expect(outcome.skipped.isEmpty)
        #expect(outcome.steps == [1, 2])
        #expect(outcome.presses == 0)
    }

    @Test func driverClickReleasesHoldBeforeLaterDrift() async throws {
        // A stable click takes one identity sample. Only the drifting click needs a second.
        let hits = ["To", "To", "To", "Recipients"]
        let hold = DesktopAction.holdMouse(button: .left)
        for turns in [[[hold], [fieldClick], [fieldClick]], [[hold, fieldClick, fieldClick]]] {
            let outcome = await run(labels: hits, identityLabels: ["To", "To", "Recipients"], turns: turns)
            _ = try outcome.result.get()
            let click = turns.count == 1 ? "click(140, 115, left, x1)" : "click(340, 115, left, x1)"
            #expect(outcome.operations == ["holdMouse(left)", click])
            #expect(outcome.skipped.count == 1)
            #expect(outcome.steps.count == turns.count + 1)
            #expect(outcome.presses == 1)
        }
    }

    @Test func otherDriverGesturesReleaseEarlierHold() async throws {
        let start = PointSpec(x: 150, y: 120)
        let end = PointSpec(x: 250, y: 220)
        let gestures: [DesktopAction] = [
            .doubleClick(target: .elementID(1)), .tripleClick(target: .elementID(1)), .rightClick(target: .elementID(1)),
            .drag(from: .point(start), to: .point(end)), .drawPath(points: [start, end]),
            .drawArc(center: start, radius: 25, startDeg: 0, endDeg: 90)
        ]
        for gesture in gestures {
            let hits: [String?] = switch gesture {
            case .doubleClick, .tripleClick, .rightClick: ["To", "To", "To", "Recipients"]
            default: ["To", "Recipients"]
            }
            let outcome = await run(labels: hits, turns: [[.holdMouse(button: .left)], [gesture], [fieldClick]])
            _ = try outcome.result.get()
            #expect(outcome.operations.count == 2, "\(gesture.toolName)")
            #expect(outcome.skipped.count == 1)
            #expect(outcome.steps == [1, 2, 3, 4])
            #expect(outcome.presses == 0)
        }
    }

    @Test func backgroundPressPreservesPhysicalHoldAcrossTurns() async {
        let hits = ["To", "To", "To", "Recipients"]
        let outcome = await run(labels: hits, identityLabels: ["To", "To", "Recipients"],
                                turns: [[.holdMouse(button: .left)], [fieldClick], [fieldClick]],
                                pressSucceeds: true)
        guard case .failure(AgentSessionError.blocked) = outcome.result else {
            Issue.record("An AX press cannot release the physical button")
            return
        }
        #expect(outcome.operations == ["holdMouse(left)", "releaseMouse(left)"])
        #expect(outcome.skipped.isEmpty)
        #expect(outcome.steps == [1, 2, 3])
        #expect(outcome.presses == 1)
    }

    @Test func executedReleaseClearsEarlierHold() async throws {
        for release in [DesktopAction.releaseMouse(button: .left), .releaseAll] {
            let outcome = await run(turns: [[.holdMouse(button: .left)], [release, fieldClick]])
            _ = try outcome.result.get()
            #expect(outcome.operations == ["holdMouse(left)", "releaseMouse(left)"])
            #expect(outcome.skipped.count == 1)
            #expect(outcome.steps == [1, 2, 3])
            #expect(outcome.presses == 0)
        }
    }

    @Test func priorMailTurnsDoNotReplayRecipientData() async throws {
        let recipient = "replay-private@example.test"
        let body = "Confidential draft body"
        let actions: [DesktopAction] = [
            .hotkey(keys: ["cmd", "n"]), fieldClick,
            .typeText(text: recipient, submit: false), .paste(text: body),
            .hotkey(keys: ["cmd", "shift", "a"]), .wait(seconds: 0.1), .openApp(name: "Finder")
        ]
        for retry in [false, true] {
            let hits = retry ? ["To", "Recipients", "To", "To"] : ["To", "To"]
            let outcome = await run(labels: hits, turns: retry ? [[fieldClick], actions] : [actions],
                                    privateLabel: recipient)
            _ = try outcome.result.get()
            #expect(outcome.observedRecipient)
            #expect(!outcome.history.joined().contains(recipient))
            #expect(!outcome.history.joined().contains(body))
            try #require(!outcome.priorTurns.isEmpty)
            for turn in outcome.priorTurns {
                #expect(turn.userText == "Step \(retry ? 2 : 1): Mail observation omitted for privacy.")
                #expect(turn.frameJPEGData == nil)
                #expect(!turn.assistantText.contains(recipient))
                #expect(!turn.assistantText.contains(body))
                #expect(turn.assistantText.components(separatedBy: "\n") == [
                    "hotkey cmd+n", "click #1", "type_text (redacted)", "paste (redacted)",
                    "hotkey cmd+shift+a", "wait 0.1s", "open_app Finder"
                ])
            }
        }
    }

    @Test func mailReplayDoesNotEchoQueryTargets() async throws {
        let recipient = "query-private@example.test"
        let outcome = await run(action: .click(target: .query(recipient), button: .left, clicks: 1),
                                labels: ["To"], privateLabel: recipient)
        _ = try outcome.result.get()
        let replay = try #require(outcome.priorTurns.last)
        #expect(replay.assistantText == "click")
        #expect(!replay.userText.contains(recipient))
    }

    @Test func earlierInputCannotPrefetchAcrossDrift() async throws {
        let outcome = await run(turns: [[.hotkey(keys: ["tab"]), fieldClick]])
        _ = try outcome.result.get()
        #expect(outcome.skipped.count == 1)
        #expect(outcome.settledAfter.isEmpty)
        #expect(outcome.epochs == [11, 15])
        #expect(outcome.operations.count == 1)
        #expect(outcome.presses == 0)
    }

    @Test func freshColdCaptureAfterStreamDriftCanReplan() async throws {
        let outcome = await run(labels: ["To", "Recipients", "To", "To"], retry: true, fallback: .fresh)
        _ = try outcome.result.get()
        #expect(outcome.epochs.prefix(2) == [11, 0])
        #expect(outcome.skipped.count == 1)
        #expect(outcome.operations == ["click(340, 115, left, x1)"])
    }

    @Test func staleOrUnverifiedFallbackStopsBeforeReplanning() async {
        for fallback in [DriftCapture.Fallback.stale, .unverified] {
            let outcome = await run(retry: true, fallback: fallback)
            guard case .failure(AgentSessionError.blocked) = outcome.result else {
                Issue.record("Fallback must prove capture began after drift")
                return
            }
            #expect(outcome.epochs == [11])
            #expect(outcome.skipped.count == 1)
            #expect(outcome.operations.isEmpty)
            #expect(outcome.presses == 0)
        }
    }

    @Test func staleFrameStopsBeforeReplanning() async {
        let outcome = await run(stale: true)
        guard case .failure(AgentSessionError.blocked) = outcome.result else {
            Issue.record("Stale capture must block")
            return
        }
        #expect(outcome.steps == [1])
        #expect(outcome.operations.isEmpty)
        #expect(outcome.presses == 0)
    }

    @Test func freshRunHasItsOwnBudget() async throws {
        let hits = ["To", "Recipients", "To", "Recipients"]
        let outcome = await run(labels: hits, identityLabels: hits, runTwice: true)
        _ = try outcome.result.get()
        #expect(outcome.skipped.count == 1)
        #expect(outcome.steps == [1, 2, 1, 2])
        #expect(outcome.operations.isEmpty)
    }

    @Test func successfulRecoveryCannotReplenishBudget() async {
        let hits = ["To", "Recipients", "To", "To", "Cc", "Copy"]
        let outcome = await run(labels: hits, hashes: [91, 91, 91, 91, 92, 92], identityLabels: hits,
                                turns: [[fieldClick], [fieldClick], [fieldClick]], pressSucceeds: true,
                                snapshotHashes: [91, 91, 92])
        guard case .failure(AgentSessionError.blocked) = outcome.result else {
            Issue.record("Second drift must block after a successful recovery")
            return
        }
        #expect(outcome.skipped.count == 1)
        #expect(outcome.steps == [1, 2, 3])
        #expect(outcome.operations.isEmpty)
        #expect(outcome.presses == 1)
    }

    @Test func interveningObservationDoesNotResetBudget() async {
        let hits = ["To", "Recipients", "To", "Recipients"]
        let outcome = await run(labels: hits, hashes: [91, 91, 92, 92], identityLabels: hits,
                                turns: [[fieldClick], [.inspect(reason: "Check")], [fieldClick]], snapshotHashes: [91, 92])
        guard case .failure(AgentSessionError.blocked) = outcome.result else {
            Issue.record("Second deferral must block")
            return
        }
        #expect(outcome.skipped.count == 1)
        #expect(outcome.steps == [1, 2, 3])
        #expect(outcome.operations.isEmpty)
        #expect(outcome.presses == 0)
    }
}
