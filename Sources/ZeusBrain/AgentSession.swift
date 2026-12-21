import CoreGraphics
import Foundation
import ZeusCore
import ZeusDesktop

public enum ConfirmationChoice: Sendable {
    case allowOnce
    case allowSession
    case deny
}

public enum SessionEvent: Sendable {
    case started(sessionID: String, goal: String, mode: InteractionMode)
    case observing(step: Int, geometry: DisplayGeometry)
    case setOfMarksUpdated([UIElementSummary])
    case planned(step: Int, action: DesktopAction, thought: String)
    case resolvedTarget(step: Int, logicalX: Double, logicalY: Double, label: String)
    case annotated(ScreenAnnotation)
    case annotationErased(id: String)
    case annotationsCleared
    case steered(String)
    case awaitingConfirmation(step: Int, action: DesktopAction, reason: String, logicalX: Double? = nil, logicalY: Double? = nil)
    case confirmReview(step: Int, logicalX: Double?, logicalY: Double?, milliseconds: Int)
    case dryRunPreview(step: Int, action: DesktopAction, logicalX: Double?, logicalY: Double?, reason: String)
    case executing(step: Int, action: DesktopAction)
    case stepCompleted(step: Int, summary: String, frameChanged: Bool, durationMs: Int)
    case paused(reason: String)
    case resumed
    case stopped(reason: String)
    case learned(String)
    case spoke(String)
    case askedUser(question: String)
    case hangupRequested
    case glideScrollRequested(direction: String, speed: String)
    case inkCommand(InkCommand)
    case fallbackActivated(from: String, to: String, reason: String)
    case completed(summary: String)
    case failed(error: String)
}

public struct SpeculativePreplan: Sendable {
    public let transcript: String
    public let normalizedClause: String
    public let frame: CapturedFrame
    public let frameEpoch: UInt64
    public let actions: [DesktopAction]
    public let rawAssistantText: String?
    public let ttftMs: Double?
    public let usage: TokenUsage?
    public let modelUsed: String
    public let createdAt: ContinuousClock.Instant
    public let interruptionEpoch: UInt64

    public init(
        transcript: String,
        normalizedClause: String,
        frame: CapturedFrame,
        frameEpoch: UInt64,
        actions: [DesktopAction],
        rawAssistantText: String? = nil,
        ttftMs: Double? = nil,
        usage: TokenUsage? = nil,
        modelUsed: String,
        createdAt: ContinuousClock.Instant = .now,
        interruptionEpoch: UInt64 = 0
    ) {
        self.transcript = transcript
        self.normalizedClause = normalizedClause
        self.frame = frame
        self.frameEpoch = frameEpoch
        self.actions = actions
        self.rawAssistantText = rawAssistantText
        self.ttftMs = ttftMs
        self.usage = usage
        self.modelUsed = modelUsed
        self.createdAt = createdAt
        self.interruptionEpoch = interruptionEpoch
    }
}

public actor AgentSession {
    public let sessionID: String
    public let goal: String
    let config: ZeusConfig
    let planner: VisionPlannerClient
    let capturer: ScreenCapturing
    let inputDriver: DesktopInputDriver
    let auditLogger: AuditLogger
    let contextProvider: @Sendable (DisplayGeometry) -> AccessibilitySnapshot
    let ocrProvider: @Sendable (CGImage, DisplayGeometry) async throws -> [OCRTextItem]
    private let sessionsDirectory: URL
    let learningStore: SelfLearningStore
    let shouldRecordLearning: Bool
    let notesStore: NotesStore
    let taskQueueStore: TaskQueueStore
    let backgroundPressProvider: @Sendable (CGPoint, String?) -> Bool
    let backgroundTypeProvider: @Sendable (String, Bool) -> Bool
    let appExistsProvider: @Sendable (String) -> Bool
    let closeButtonInspector: @Sendable (CGPoint) -> String?
    private let confirmationHandler: (@Sendable (String) async -> Bool)?
    let screenLockChecker: @Sendable () -> Bool
    let localGrounderProvider: (@Sendable (String, CGImage, DisplayGeometry) async -> CGPoint?)?
    let visualVerifierEscalator: (@Sendable (String, CapturedFrame, CapturedFrame) async -> ActionVerificationVerdict?)?
    let decision2Judge: (any Decision2Judging)?
    let escalationPlannerProvider: (@Sendable () -> (label: String, client: VisionPlannerClient)?)?
    let gazeHintProvider: (@Sendable () -> PointSpec?)?
    let taskArbiter: ConcurrentTaskArbiter?
    let laneID: String?
    let notificationCenterSnapshotProvider: @Sendable (DisplayGeometry) -> AccessibilitySnapshot?
    let openNotificationCenterProvider: @Sendable () -> Bool
    private let conversationContext: [ConversationTurn]
    private let initialPrefetchedFrame: CapturedFrame?
    private let initialPrefetchedPlan: SpeculativePreplan?
    let eventContinuation: AsyncStream<SessionEvent>.Continuation

    public nonisolated let events: AsyncStream<SessionEvent>

    var activePlanner: VisionPlannerClient
    var didEscalateModel: Bool = false
    var fallbackPlannerBeforeEscalation: VisionPlannerClient?
    var escalatedPlannerLabel: String?
    var needsVisionImage: Bool = true
    private var glimpsesSent: Int = 0
    var targetingNotificationCenter: Bool = false
    var interactionMode: InteractionMode
    var reviewMode: ReviewMode
    var isPaused: Bool = false
    var stopReason: String?
    var sessionApprovedElevated: Bool = false
    var pendingSteering: [String] = []
    var history: [String] = []
    var stepFrameData: [Int: Data] = [:]
    /// Bumped whenever user intent or execution control changes. A planner
    /// response produced under an older epoch must be observed again, not run.
    var interruptionEpoch: UInt64 = 0

    private var pauseWaiters: [CheckedContinuation<Void, Never>] = []
    private var announcedBudgetLevel: SessionBudgetSnapshot.Level = .ok
    private var confirmationContinuation: CheckedContinuation<ConfirmationChoice, Never>?
    var inFlightPlannerCancel: (@Sendable () -> Void)?

    public init(
        sessionID: String = UUID().uuidString,
        goal: String,
        config: ZeusConfig,
        planner: VisionPlannerClient,
        capturer: ScreenCapturing,
        inputDriver: DesktopInputDriver,
        auditLogger: AuditLogger = AuditLogger(),
        contextProvider: @escaping @Sendable (DisplayGeometry) -> AccessibilitySnapshot = { AccessibilityInspector.captureSnapshot(geometry: $0) },
        ocrProvider: @escaping @Sendable (CGImage, DisplayGeometry) async throws -> [OCRTextItem] = { try await VisionOCREngine.recognizeText(in: $0, geometry: $1) },
        sessionsDirectory: URL = SessionTranscript.defaultDirectory,
        learningStore: SelfLearningStore? = nil,
        notesStore: NotesStore? = nil,
        taskQueueStore: TaskQueueStore? = nil,
        backgroundPressProvider: @escaping @Sendable (CGPoint, String?) -> Bool = { AccessibilityInspector.performBackgroundPress(atLogicalPoint: $0, preferredLabel: $1) },
        backgroundTypeProvider: @escaping @Sendable (String, Bool) -> Bool = { AccessibilityInspector.performBackgroundType($0, submit: $1) },
        appExistsProvider: @escaping @Sendable (String) -> Bool = { FastCommandRouter.defaultAppExists($0) },
        closeButtonInspector: (@Sendable (CGPoint) -> String?)? = nil,
        confirmationHandler: (@Sendable (String) async -> Bool)? = nil,
        screenLockChecker: @escaping @Sendable () -> Bool = { ScreenLockInspector.isScreenLocked() },
        localGrounderProvider: (@Sendable (String, CGImage, DisplayGeometry) async -> CGPoint?)? = nil,
        visualVerifierEscalator: (@Sendable (String, CapturedFrame, CapturedFrame) async -> ActionVerificationVerdict?)? = nil,
        decision2Judge: (any Decision2Judging)? = nil,
        escalationPlannerProvider: (@Sendable () -> (label: String, client: VisionPlannerClient)?)? = nil,
        gazeHintProvider: (@Sendable () -> PointSpec?)? = nil,
        taskArbiter: ConcurrentTaskArbiter? = nil,
        laneID: String? = nil,
        notificationCenterSnapshotProvider: @escaping @Sendable (DisplayGeometry) -> AccessibilitySnapshot? = { AccessibilityInspector.captureNotificationCenterSnapshot(geometry: $0) },
        openNotificationCenterProvider: @escaping @Sendable () -> Bool = { AccessibilityInspector.openNotificationCenter() },
        conversationContext: [ConversationTurn] = [],
        prefetchedFrame: CapturedFrame? = nil,
        prefetchedPlan: SpeculativePreplan? = nil
    ) {
        self.sessionID = sessionID
        self.goal = goal
        self.config = config
        self.interactionMode = config.interactionMode
        self.reviewMode = config.reviewMode
        self.planner = planner
        self.activePlanner = planner
        self.escalationPlannerProvider = escalationPlannerProvider
        self.gazeHintProvider = gazeHintProvider
        self.taskArbiter = taskArbiter
        self.laneID = laneID
        self.notificationCenterSnapshotProvider = notificationCenterSnapshotProvider
        self.openNotificationCenterProvider = openNotificationCenterProvider
        self.needsVisionImage = !config.preferAXFirstOnDemandVision
        self.capturer = capturer
        self.inputDriver = inputDriver
        self.auditLogger = auditLogger
        self.contextProvider = contextProvider
        self.ocrProvider = ocrProvider
        self.sessionsDirectory = sessionsDirectory
        self.learningStore = learningStore ?? SelfLearningStore()
        self.shouldRecordLearning = config.selfLearningEnabled && (learningStore != nil || config.provider != .demo)
        self.notesStore = notesStore ?? NotesStore()
        self.taskQueueStore = taskQueueStore ?? TaskQueueStore()
        self.backgroundPressProvider = backgroundPressProvider
        self.backgroundTypeProvider = backgroundTypeProvider
        self.appExistsProvider = appExistsProvider
        // Synthetic coordinates have no corresponding control on the user's display.
        let synthetic = capturer is SyntheticScreenCapture || inputDriver is DryRunInputDriver
        self.closeButtonInspector = closeButtonInspector ?? { point in
            guard !synthetic else { return nil }
            return AccessibilityInspector.closeButtonSubroleAt(logicalPoint: point)
                ?? AccessibilityInspector.actionLabelAt(logicalPoint: point)
        }
        self.confirmationHandler = confirmationHandler
        self.screenLockChecker = screenLockChecker
        self.localGrounderProvider = localGrounderProvider
        self.visualVerifierEscalator = visualVerifierEscalator
        if let decision2Judge {
            self.decision2Judge = decision2Judge
        } else if config.decision2Enabled,
                  !config.provider.isLocalOnly,
                  config.provider != .demo,
                  let googleKey = KeychainStore().resolveGoogleDecisionKey().apiKey {
            self.decision2Judge = GeminiDecision2Client(
                apiKey: googleKey,
                dailyBudgetUSD: config.decision2DailyBudgetUSD
            )
        } else {
            self.decision2Judge = nil
        }
        self.conversationContext = conversationContext
        self.initialPrefetchedFrame = prefetchedFrame
        self.initialPrefetchedPlan = prefetchedPlan

        var continuation: AsyncStream<SessionEvent>.Continuation!
        self.events = AsyncStream<SessionEvent> { cont in
            continuation = cont
        }
        self.eventContinuation = continuation
    }

    var hasDecision2Judge: Bool {
        decision2Judge != nil
    }

    public func currentInteractionMode() -> InteractionMode {
        interactionMode
    }

    public func steer(_ directive: String) {
        let trimmed = directive.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        interruptionEpoch &+= 1
        inFlightPlannerCancel?()

        if let requestedMode = Self.detectModeSwitch(in: trimmed), requestedMode != interactionMode {
            interactionMode = requestedMode
            pendingSteering.append(trimmed)
            pendingSteering.append("Switched interaction mode to \(requestedMode.displayName).")
            eventContinuation.yield(.steered("Mode -> \(requestedMode.displayName): \(trimmed)"))
            return
        }

        pendingSteering.append(trimmed)
        eventContinuation.yield(.steered(trimmed))
    }

    public static func detectModeSwitch(in directive: String) -> InteractionMode? {
        let normalized = directive
            .lowercased()
            .replacingOccurrences(of: "’", with: "'")
            .components(separatedBy: CharacterSet.whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard !normalized.isEmpty else { return nil }

        let guidePatterns = [
            #"\bjust show me\b"#,
            #"\bguide mode\b"#,
            #"\bonly annotate\b"#,
            #"\bannotate only\b"#,
            #"\bswitch to guide\b"#,
            #"\bgo to guide\b"#,
            #"\bstop acting\b"#,
            #"\bdon't click\b"#,
            #"\bdo not click\b"#,
        ]
        if matchesAnyPattern(guidePatterns, in: normalized) {
            return .guide
        }

        let actPatterns = [
            #"\bdo it for me\b"#,
            #"\btake over\b"#,
            #"\bact mode\b"#,
            #"\bswitch to act\b"#,
            #"\bgo to act\b"#,
            #"\byou do it\b"#,
        ]
        let hasNegation = matchesAnyPattern([#"\bdon't\b"#, #"\bdo not\b"#, #"\bnever\b"#], in: normalized)
        if !hasNegation && matchesAnyPattern(actPatterns, in: normalized) {
            return .act
        }

        return nil
    }

    private static func matchesAnyPattern(_ patterns: [String], in text: String) -> Bool {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern),
               regex.firstMatch(in: text, range: range) != nil {
                return true
            }
        }
        return false
    }

    public func setInteractionMode(_ mode: InteractionMode) {
        interruptionEpoch &+= 1
        inFlightPlannerCancel?()
        interactionMode = mode
        pendingSteering.append("Switched interaction mode to \(mode.displayName).")
        eventContinuation.yield(.steered("Mode -> \(mode.displayName)"))
    }

    var activeInput: Task<Void, Error>?

    public func pause(reason: String = "Paused by user") async {
        guard !isPaused else { return }
        interruptionEpoch &+= 1
        inFlightPlannerCancel?()
        isPaused = true
        let epoch = interruptionEpoch
        let pending = activeInput
        pending?.cancel()
        await inputDriver.releaseAllHeld()
        _ = await pending?.result
        guard isPaused, interruptionEpoch == epoch else { return }
        eventContinuation.yield(.paused(reason: reason))
    }

    public func resume() {
        guard isPaused else { return }
        interruptionEpoch &+= 1
        isPaused = false
        let waiters = pauseWaiters
        pauseWaiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
        eventContinuation.yield(.resumed)
    }

    public func emergencyStop(reason: String = "Stopped by user") {
        interruptionEpoch &+= 1
        stopReason = reason
        activeInput?.cancel()
        isPaused = false
        inFlightPlannerCancel?()
        let driver = inputDriver
        Task { await driver.releaseAllHeld() }
        let waiters = pauseWaiters
        pauseWaiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
        if let confirm = confirmationContinuation {
            confirmationContinuation = nil
            confirm.resume(returning: .deny)
        }
        eventContinuation.yield(.stopped(reason: reason))
    }

    public func resolveConfirmation(_ choice: ConfirmationChoice) {
        guard let cont = confirmationContinuation else { return }
        confirmationContinuation = nil
        cont.resume(returning: choice)
    }

    public func run(autoDenyConfirmations: Bool = false) async -> Result<String, Error> {
        defer {
            eventContinuation.finish()
        }

        completedExplicitly = false
        hadStuckLoopRecovery = false
        usedFastPathOnly = false
        activePlanner = planner
        didEscalateModel = false
        fallbackPlannerBeforeEscalation = nil
        escalatedPlannerLabel = nil
        lastTranscript = nil
        sessionTokenUsage = .zero
        frameEpochCounter = 0
        stepFrameData = [:]

        var transcript = SessionTranscript(
            sessionID: sessionID,
            goal: goal,
            provider: config.provider,
            model: config.model,
            interactionMode: interactionMode,
            reviewMode: reviewMode
        )

        let result = await runSessionLoop(
            transcript: &transcript,
            autoDenyConfirmations: autoDenyConfirmations
        )
        await inputDriver.releaseAllHeld()
        transcript.finalize(with: result)
        lastTranscript = transcript
        if !stepFrameData.isEmpty {
            _ = try? transcript.attachFrames(stepFrameData, in: sessionsDirectory)
            stepFrameData.removeAll()
        }
        _ = try? transcript.save(to: sessionsDirectory)
        if config.historyBackend == .sqlite {
            try? SQLiteHistoryStore().upsert(transcript)
        }

        if shouldRecordLearning && reviewMode != .dryRun && !usedFastPathOnly {
            let isSuccess = completedExplicitly
            let executedSteps = transcript.steps.filter {
                $0.verdict == "executed"
            }
            let avgLatency = executedSteps.isEmpty
                ? 0
                : executedSteps.map(\.latencyMs).reduce(0, +) / executedSteps.count
            let allSteering = transcript.steps
                .flatMap(\.steeringDirectives)
                .filter { !$0.hasPrefix("Switched interaction mode to ") }
            if let learnedSummary = learningStore.recordSessionOutcome(
                goal: goal,
                appBundleID: lastObservedBundleID,
                appName: lastObservedAppName,
                succeeded: isSuccess,
                steps: executedSteps.map(\.actionSummary),
                avgLatencyMs: avgLatency,
                steeringDirectives: allSteering,
                recoveredFromStuckLoop: hadStuckLoopRecovery
            ) {
                eventContinuation.yield(.learned(learnedSummary))
            }
        }
        return result
    }

    public private(set) var lastTranscript: SessionTranscript?
    public private(set) var sessionTokenUsage: TokenUsage = .zero
    var frameEpochCounter: UInt64 = 0

    var lastObservedBundleID: String = ""
    var lastObservedAppName: String = ""
    var hadStuckLoopRecovery: Bool = false
    var completedExplicitly: Bool = false
    var usedFastPathOnly: Bool = false

    struct StreamMeta: Sendable {
        var modelUsed: String = ""
        var ttftMs: Double?
        var usage: TokenUsage?
        var rawAssistantText: String?
        var completed = false
    }

    private func runSessionLoop(
        transcript: inout SessionTranscript,
        autoDenyConfirmations: Bool
    ) async -> Result<String, Error> {
        eventContinuation.yield(.started(sessionID: sessionID, goal: goal, mode: interactionMode))
        var loop = SessionLoopState(prefetchedNextFrame: initialPrefetchedFrame)
        await capturer.clearFrameBarrier()

        if let plan = initialPrefetchedPlan,
           !plan.actions.isEmpty,
           SpeculativeTranscriptGuard.isFinalCompatible(
               speculative: plan.normalizedClause.isEmpty ? plan.transcript : plan.normalizedClause,
               final: goal
           ),
           plan.createdAt.elapsedMilliseconds < 2_500.0,
           pendingSteering.isEmpty,
           interruptionEpoch == 0 {
            let liveEpoch = await capturer.currentFrameEpoch()
            if plan.frameEpoch == 0 || liveEpoch == plan.frameEpoch {
                loop.validatedStep1Preplan = plan
                loop.prefetchedNextFrame = plan.frame
            }
        }

        if let fastResult = await runFastCommandPath(
            transcript: &transcript,
            autoDenyConfirmations: autoDenyConfirmations
        ) {
            return fastResult
        }

        let totalSteps = max(1, config.maxSteps)
        for step in 1...totalSteps {
            await waitIfPaused()
            if let reason = stopReason {
                return .failure(AgentSessionError.stopped(reason))
            }
            if Task.isCancelled {
                return .failure(AgentSessionError.stopped(stopReason ?? "Stopped by user."))
            }
            if config.reviewMode != .dryRun && screenLockChecker() {
                let err = AgentSessionError.stopped("macOS screen is locked — pausing desktop control.")
                eventContinuation.yield(.failed(error: err.localizedDescription))
                return .failure(err)
            }

            let observed: StepObservation
            switch await observeStep(step: step, loop: &loop, transcript: &transcript) {
            case let .success(value): observed = value
            case let .failure(error): return .failure(error)
            }

            let steering = pendingSteering
            pendingSteering.removeAll()
            var tick = StepTick(
                steeringNow: steering,
                planEpoch: interruptionEpoch,
                stepUsedZoomCrop: loop.pendingZoomCrop != nil,
                requestBuildMs: observed.axMs,
                stepModelUsed: config.model
            )

            let plannedCommandStream: AsyncThrowingStream<PlannerStreamEvent, Error>.Iterator?
            switch await planStep(observed: observed, loop: &loop, tick: &tick, transcript: &transcript) {
            case let .proceed(commandStream): plannedCommandStream = commandStream
            case .nextStep: continue
            case let .finish(result): return result
            }

            switch await executeTurnActions(
                observed: observed,
                loop: &loop,
                tick: &tick,
                initialCommandStream: plannedCommandStream,
                transcript: &transcript,
                autoDenyConfirmations: autoDenyConfirmations
            ) {
            case .proceed: break
            case .nextStep: continue
            case let .finish(result): return result
            }

            let step = observed.step
            let stepStart = observed.stepStart
            let frame = observed.frame
            let axSnapshot = observed.axSnapshot
            let frameChangedSincePreviousCapture = observed.frameChangedSincePreviousCapture

            loop.previousFrame = frame
            loop.previousFocusedValue = axSnapshot.windowContext.focusedValuePreview
            loop.previousBundleID = axSnapshot.windowContext.frontmostBundleID
            loop.previousWindowTitle = axSnapshot.windowContext.windowTitle
            loop.consecutiveAnnotationSteps = tick.drewAnnotation ? loop.consecutiveAnnotationSteps + 1 : 0
            loop.consecutiveZoomCount = tick.allowedZoomInStep ? min(2, loop.consecutiveZoomCount + 1) : 0
            if tick.blockedZoomInStep && !tick.nonZoomActionExecuted && !tick.allowedZoomInStep {
                loop.consecutiveBlockedZoomSteps += 1
            } else {
                loop.consecutiveBlockedZoomSteps = 0
            }
            if loop.consecutiveBlockedZoomSteps >= 2 {
                let question = "I'm having trouble locating the exact control in this window — could you clarify or point to what you'd like me to click or type?"
                await auditLogger.append(
                    sessionID: sessionID,
                    step: step,
                    action: "ask_user: \(question)",
                    risk: .low,
                    verdict: "ask_user",
                    durationMs: elapsedMs(since: stepStart)
                )
                transcript.append(TranscriptStep(
                    step: step,
                    actionSummary: "ask user: \(question)",
                    risk: RiskLevel.low.rawValue,
                    verdict: "ask_user",
                    frameChanged: frameChangedSincePreviousCapture,
                    latencyMs: elapsedMs(since: stepStart),
                    steeringDirectives: []
                ))
                eventContinuation.yield(.askedUser(question: question))
                return .success(question)
            }
            if tick.refusedOrBlockedActionsInStep > 0 && !tick.executedEffectiveActionInStep {
                loop.consecutiveAllRefusedTurns += 1
            } else {
                loop.consecutiveAllRefusedTurns = 0
            }
            if loop.consecutiveAllRefusedTurns >= 3 {
                let reason = "Stopped after 3 consecutive turns with every proposed action refused or blocked."
                await auditLogger.append(
                    sessionID: sessionID,
                    step: step,
                    action: "stopped: \(reason)",
                    risk: .destructive,
                    verdict: "blocked",
                    durationMs: elapsedMs(since: stepStart)
                )
                transcript.append(TranscriptStep(
                    step: step,
                    actionSummary: reason,
                    risk: RiskLevel.destructive.rawValue,
                    verdict: "blocked",
                    frameChanged: frameChangedSincePreviousCapture,
                    latencyMs: elapsedMs(since: stepStart),
                    steeringDirectives: []
                ))
                eventContinuation.yield(.stopped(reason: reason))
                return .failure(AgentSessionError.blocked(reason))
            }
            let settledChangeMs = await settleAndVerify(observed: observed, loop: &loop, tick: tick)
            if config.deepSeekFastMode,
               !tick.containsSecureInput,
               !tick.isContextualFastPath,
               !tick.planInvalidated,
               !tick.stepUsedZoomCrop,
               interruptionEpoch == tick.planEpoch,
               let turnUserText = tick.sentUserTextForTurn,
               let rawAssistant = tick.streamMeta.rawAssistantText ?? tick.nonStreamingAssistantText,
               !rawAssistant.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                loop.appendOnlyTurns.append(AppendOnlyTurn(
                    userText: turnUserText,
                    frameJPEGData: tick.encodedFrameData,
                    frameMimeType: tick.encodedFrameMime,
                    assistantText: rawAssistant
                ))
            }
            recordStepTrace(observed: observed, tick: tick, transcript: &transcript, settledChangeMs: settledChangeMs, totalStepMs: observed.stepStart.elapsedMilliseconds)
        }

        let msg = "Reached max steps (\(config.maxSteps))."
        eventContinuation.yield(.failed(error: msg))
        return .failure(AgentSessionError.stopped(msg))
    }

    /// Planning stage: local fast routing, Decision 2, speculative pre-plan, streaming
    /// and the bounded parse-repair loop. Fills `tick.queuedActions`.
    private func planStep(
        observed: StepObservation,
        loop: inout SessionLoopState,
        tick: inout StepTick,
        transcript: inout SessionTranscript
    ) async -> PlanOutcome {
        var plannedCommandStream: AsyncThrowingStream<PlannerStreamEvent, Error>.Iterator?
        let step = observed.step
        let stepStart = observed.stepStart
        let stepUseGrid = observed.stepUseGrid
        let frame = observed.frame
        let axSnapshot = observed.axSnapshot
        let windowGeometryText = observed.windowGeometryText
        let gazeHintPoint = observed.gazeHintPoint
        let axMs = observed.axMs
        let frameChangedSincePreviousCapture = observed.frameChangedSincePreviousCapture
        let pixelDelta = observed.pixelDelta
        let recoveryHint = observed.recoveryHint
        let combinedMemorySection = observed.combinedMemorySection
        let totalSteps = max(1, config.maxSteps)
        let activePriorTurns: [AppendOnlyTurn] = config.deepSeekFastMode
            ? Array(loop.appendOnlyTurns.suffix(3))
            : []
        let omitImageBecauseUnchanged = step >= 2
            && config.deepSeekFastMode
            && activePriorTurns.contains(where: { $0.frameJPEGData != nil })
            && !frameChangedSincePreviousCapture
            && pixelDelta < 0.004
            && !tick.stepUsedZoomCrop
            && loop.consecutiveUnchangedSimilarCount == 0
            && axSnapshot.windowContext.frontmostBundleID == loop.previousBundleID
            && axSnapshot.windowContext.windowTitle == loop.previousWindowTitle
        let includeImageForStep: Bool = {
            if !config.preferAXFirstOnDemandVision { return true }
            if Self.goalNeedsCoordinateGrid(goal) { return true }
            if needsVisionImage && glimpsesSent < 8 { return true }
            return axSnapshot.elements.count < 2
        }()
        if includeImageForStep && config.preferAXFirstOnDemandVision && glimpsesSent < 8 {
            glimpsesSent += 1
        }

        let encodedFrameData: Data? = (!includeImageForStep || omitImageBecauseUnchanged)
            ? nil
            : CoordinateGridOverlay.jpegData(for: frame, drawGrid: stepUseGrid)
        let encodedFrameMime = (stepUseGrid && frame.cgImage != nil) ? "image/jpeg" : frame.mimeType
        tick.encodedFrameData = encodedFrameData
        tick.encodedFrameMime = encodedFrameMime

        func plannerRequest(attempt: Int, streaming: Bool) -> PlannerRequest {
            let ocrLines: [String]
            if config.includeOCRContext, let stepOCRItems = tick.stepOCRItems {
                ocrLines = stepOCRItems.prefix(40).compactMap { item in
                    let trimmed = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return nil }
                    let gx = Int((item.normalizedCenterX * 1000.0).rounded())
                    let gy = Int((item.normalizedCenterY * 1000.0).rounded())
                    return "(\(gx),\(gy)) \(trimmed)"
                }
            } else {
                ocrLines = []
            }
            return PlannerRequest(
                goal: goal,
                step: step,
                maxSteps: config.maxSteps,
                interactionMode: interactionMode,
                frame: frame,
                windowContext: axSnapshot.windowContext,
                elements: axSnapshot.elements,
                history: history,
                steeringDirectives: attempt == 0 ? tick.steeringNow : [],
                correctionFeedback: tick.correctionFeedback,
                recoveryHint: recoveryHint,
                activeAnnotations: loop.activeAnnotations,
                learnedMemorySection: combinedMemorySection,
                reviewMode: reviewMode,
                useCoordinateGrid: stepUseGrid,
                deepSeekFastMode: config.deepSeekFastMode,
                zoomedCropImageData: loop.pendingZoomCrop?.jpegData,
                zoomedCropNote: loop.pendingZoomCrop?.cropSummary,
                conversationContext: conversationContext,
                useStreamingCommands: streaming,
                priorTurns: (config.deepSeekFastMode && attempt == 0) ? activePriorTurns : [],
                preEncodedFrameData: encodedFrameData,
                preEncodedFrameMimeType: encodedFrameMime,
                omitImageBecauseUnchanged: attempt == 0 ? omitImageBecauseUnchanged : false,
                customInstructions: config.resolvedCustomInstructions,
                includeImage: includeImageForStep,
                windowGeometryText: windowGeometryText,
                gazeHintGridPoint: gazeHintPoint,
                ocrContextLines: ocrLines
            )
        }

        let fastPathHit: (action: DesktopAction, thought: String, model: String)?
        if step == 1 && config.fastCommandRoutingEnabled && tick.steeringNow.isEmpty {
            if let localAction = FastCommandRouter.matchContextual(
                goal: goal,
                interactionMode: interactionMode,
                windowContext: axSnapshot.windowContext,
                elements: axSnapshot.elements,
                appExists: appExistsProvider
            ) {
                fastPathHit = (localAction, "Fast-path contextual routing (0ms VLM overhead)", "fast-path")
            } else if FastCommandRouter.looksLikeSingleTargetClickOrPoint(goal, interactionMode: interactionMode) {
                let ocrItems: [OCRTextItem]
                if let cgImage = frame.cgImage {
                    let ocrStart = ContinuousClock.now
                    ocrItems = (try? await ocrProvider(cgImage, frame.geometry)) ?? []
                    tick.stepOCRItems = ocrItems
                    tick.requestBuildMs += ocrStart.elapsedMilliseconds
                } else {
                    ocrItems = []
                }
                if let ocrAction = FastCommandRouter.matchContextualOCR(
                    goal: goal,
                    interactionMode: interactionMode,
                    ocrItems: ocrItems
                ) {
                    fastPathHit = (ocrAction, "Fast-path local OCR routing (0ms VLM overhead)", "fast-path-ocr")
                } else if config.selfLearningEnabled,
                          let anchorAction = FastCommandRouter.matchVerifiedAnchor(
                              goal: goal,
                              interactionMode: interactionMode,
                              windowContext: axSnapshot.windowContext,
                              geometry: frame.geometry,
                              learningStore: learningStore,
                              elements: axSnapshot.elements,
                              ocrItems: ocrItems
                          ) {
                    fastPathHit = (anchorAction, "Fast-path verified learned-anchor routing (0ms VLM overhead)", "fast-path-anchor")
                } else {
                    fastPathHit = nil
                }
            } else {
                fastPathHit = nil
            }
        } else {
            fastPathHit = nil
        }
        if tick.queuedActions.isEmpty, let hit = fastPathHit {
            tick.queuedActions = [hit.action]
            tick.turnThought = hit.thought
            tick.isContextualFastPath = true
            usedFastPathOnly = true
            tick.firstActionMs = stepStart.elapsedMilliseconds
            tick.stepModelUsed = hit.model
        } else if tick.queuedActions.isEmpty,
                  fastPathHit == nil,
                  tick.steeringNow.isEmpty,
                  let judge = decision2Judge,
                  !axSnapshot.elements.isEmpty {
            let d2Start = ContinuousClock.now
            let recentHistory = history.suffix(6).joined(separator: " | ")
            let previousActionNote: String? = recentHistory.isEmpty ? nil : recentHistory
            do {
                let verdict = try await judge.judgeStep(
                    goal: goal,
                    elements: axSnapshot.elements,
                    windowContext: axSnapshot.windowContext,
                    previousAction: previousActionNote,
                    screenshotJPEG: nil
                )
                if verdict.promptInjectionDetected >= GeminiDecision2Client.promptInjectionBlockThreshold {
                    let reason = "Blocked by Gemini Decision 2 safety/prompt-injection guard (score=\(String(format: "%.2f", verdict.promptInjectionDetected)))."
                    let duration = elapsedMs(since: stepStart)
                    await auditLogger.append(sessionID: sessionID, step: step, action: reason, risk: .destructive, verdict: "blocked", durationMs: duration)
                    transcript.append(TranscriptStep(step: step, actionSummary: reason, risk: RiskLevel.destructive.rawValue, verdict: "blocked", frameChanged: frameChangedSincePreviousCapture, latencyMs: duration))
                    eventContinuation.yield(.stopped(reason: reason))
                    return .finish(.failure(AgentSessionError.blocked(reason)))
                }
                if verdict.clarityScore >= GeminiDecision2Client.claritySure,
                   verdict.targetAction != "escalate_planner",
                   verdict.targetAction != "wait_loading" {
                    let mappedAction: DesktopAction?
                    if interactionMode == .guide {
                        if verdict.targetAction.hasPrefix("el_"),
                           let id = Int(verdict.targetAction.dropFirst(3)) {
                            let rawLabel = axSnapshot.elements.first(where: { $0.elementID == id })?.bestLabel
                                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                            let label = rawLabel.isEmpty ? "Target #\(id)" : rawLabel
                            mappedAction = .annotate(
                                target: .elementID(id),
                                style: .callout,
                                label: label,
                                durationSeconds: 5.0
                            )
                        } else if verdict.targetAction == "step_complete" {
                            mappedAction = .done(summary: "Goal already satisfied (verified by Decision 2).")
                        } else {
                            mappedAction = nil
                        }
                    } else if verdict.targetAction.hasPrefix("el_"),
                              let id = Int(verdict.targetAction.dropFirst(3)) {
                        mappedAction = .click(target: .elementID(id), button: .left, clicks: 1)
                    } else if verdict.targetAction == "scroll_down" {
                        mappedAction = .scroll(target: nil, deltaX: 0, deltaY: -360)
                    } else if verdict.targetAction == "scroll_up" {
                        mappedAction = .scroll(target: nil, deltaX: 0, deltaY: 360)
                    } else if verdict.targetAction == "press_enter" {
                        mappedAction = .hotkey(keys: ["return"])
                    } else if verdict.targetAction == "step_complete" {
                        mappedAction = .done(summary: "Goal already satisfied (verified by Decision 2).")
                    } else {
                        mappedAction = nil
                    }
                    if let mappedAction {
                        tick.queuedActions = [mappedAction]
                        tick.turnThought = "Gemini Decision 2 fast judge (\(Int(d2Start.elapsedMilliseconds.rounded())) ms, clarity \(String(format: "%.2f", verdict.clarityScore)))"
                        tick.firstActionMs = stepStart.elapsedMilliseconds
                        tick.stepTTFTMs = verdict.latencyMs
                        tick.stepModelUsed = GeminiDecision2Client.modelID
                        tick.usedDecision2FastJudge = true
                        // Only terminate early in Guide mode (a single annotation answers the turn).
                        // In Act mode, multi-step goals (e.g. Calculator 7 + 5 =) must settle, verify,
                        // record history, and continue to the next step; `step_complete` (.done) already
                        // completes inside the action execution switch.
                        tick.isContextualFastPath = (interactionMode == .guide)
                        tick.decision2FlaggedDestructive = verdict.isDestructiveOrExternal >= 0.50
                    }
                }
            } catch Decision2Error.safetyBlocked {
                let reason = Decision2Error.safetyBlocked.localizedDescription
                let duration = elapsedMs(since: stepStart)
                await auditLogger.append(sessionID: sessionID, step: step, action: reason, risk: .destructive, verdict: "blocked", durationMs: duration)
                transcript.append(TranscriptStep(step: step, actionSummary: reason, risk: RiskLevel.destructive.rawValue, verdict: "blocked", frameChanged: frameChangedSincePreviousCapture, latencyMs: duration))
                eventContinuation.yield(.stopped(reason: reason))
                return .finish(.failure(AgentSessionError.blocked(reason)))
            } catch {
                // Unavailable / budget exhausted falls through to main VLM unless caller enforces fail-closed policy externally.
                history.append("Step \(step): Decision 2 skipped (\(error.localizedDescription)); escalated to main planner.")
            }
        }

        if tick.queuedActions.isEmpty,
           config.includeOCRContext,
           tick.stepOCRItems == nil,
           let cgImage = frame.cgImage {
            let ocrStart = ContinuousClock.now
            tick.stepOCRItems = (try? await ocrProvider(cgImage, frame.geometry)) ?? []
            tick.requestBuildMs += ocrStart.elapsedMilliseconds
        }

        if tick.queuedActions.isEmpty, step == 1, let specPlan = loop.validatedStep1Preplan {
            loop.validatedStep1Preplan = nil
            tick.queuedActions = specPlan.actions
            tick.turnThought = "Speculative partial-transcript pre-plan hit"
            tick.firstActionMs = stepStart.elapsedMilliseconds
            tick.stepTTFTMs = specPlan.ttftMs
            tick.stepUsage = specPlan.usage
            tick.stepModelUsed = specPlan.modelUsed
            tick.nonStreamingAssistantText = specPlan.rawAssistantText
            tick.sentUserTextForTurn = plannerRequest(attempt: 0, streaming: config.useStreamingCommands).formattedUserText()
            loop.pendingZoomCrop = nil
        } else if tick.queuedActions.isEmpty && config.useStreamingCommands {
            let buildStart = ContinuousClock.now
            let streamRequest = plannerRequest(attempt: 0, streaming: true)
            tick.sentUserTextForTurn = streamRequest.formattedUserText()
            tick.requestBuildMs = axMs + buildStart.elapsedMilliseconds
            let bridge = Self.cancellablePlannerStream(activePlanner.streamNextStep(request: streamRequest))
            inFlightPlannerCancel = bridge.cancel
            var iterator = bridge.stream.makeAsyncIterator()
            do {
                let first = try await nextStreamedAction(&iterator, meta: &tick.streamMeta)
                await waitIfPaused()
                if let reason = stopReason {
                    inFlightPlannerCancel = nil
                    return .finish(.failure(AgentSessionError.stopped(reason)))
                }
                if Task.isCancelled {
                    inFlightPlannerCancel = nil
                    return .finish(.failure(AgentSessionError.stopped(stopReason ?? "Stopped by user.")))
                }
                if interruptionEpoch != tick.planEpoch {
                    inFlightPlannerCancel = nil
                    history.append("Step \(step): User steered or paused while the model was thinking — discarded that stale proposal and will observe the screen again.")
                    tick.planInvalidated = true
                } else if let first {
                    fallbackPlannerBeforeEscalation = nil
                    escalatedPlannerLabel = nil
                    tick.firstActionMs = stepStart.elapsedMilliseconds
                    tick.stepModelUsed = tick.streamMeta.modelUsed
                    tick.queuedActions = [first]
                    plannedCommandStream = iterator
                    loop.pendingZoomCrop = nil
                } else {
                    inFlightPlannerCancel = nil
                }
            } catch let parseError as ActionParseError {
                inFlightPlannerCancel = nil
                await waitIfPaused()
                if let reason = stopReason {
                    return .finish(.failure(AgentSessionError.stopped(reason)))
                }
                if Task.isCancelled {
                    return .finish(.failure(AgentSessionError.stopped(stopReason ?? "Stopped by user.")))
                }
                if interruptionEpoch != tick.planEpoch {
                    history.append("Step \(step): User steered or paused while the model was thinking — discarded that stale proposal and will observe the screen again.")
                    tick.planInvalidated = true
                } else {
                    tick.correctionFeedback = Self.correctionFeedback(for: parseError)
                    tick.firstAttempt = 1
                }
            } catch let sessionError as AgentSessionError {
                inFlightPlannerCancel = nil
                await waitIfPaused()
                if let reason = stopReason {
                    return .finish(.failure(AgentSessionError.stopped(reason)))
                }
                if Task.isCancelled {
                    return .finish(.failure(AgentSessionError.stopped(stopReason ?? "Stopped by user.")))
                }
                if interruptionEpoch != tick.planEpoch {
                    history.append("Step \(step): User steered or paused while the model was thinking — discarded that stale proposal and will observe the screen again.")
                    tick.planInvalidated = true
                } else if case let .incompleteResponse(reason) = sessionError,
                          reason.lowercased() == "length" || reason.lowercased() == "max_tokens" {
                    tick.correctionFeedback = "The previous answer was cut off by the output token limit. Reply with the smallest valid tool call only."
                    tick.firstAttempt = 1
                } else {
                    transcript.append(TranscriptStep(
                        step: step,
                        actionSummary: sessionError.localizedDescription,
                        risk: RiskLevel.low.rawValue,
                        verdict: "failed",
                        frameChanged: frameChangedSincePreviousCapture,
                        latencyMs: elapsedMs(since: stepStart),
                        steeringDirectives: tick.steeringNow
                    ))
                    eventContinuation.yield(.failed(error: sessionError.localizedDescription))
                    return .finish(.failure(sessionError))
                }
            } catch is CancellationError {
                inFlightPlannerCancel = nil
                if let reason = stopReason {
                    return .finish(.failure(AgentSessionError.stopped(reason)))
                }
                if Task.isCancelled {
                    return .finish(.failure(AgentSessionError.stopped("Stopped by user.")))
                }
                if interruptionEpoch != tick.planEpoch {
                    await waitIfPaused()
                    if let reason = stopReason {
                        return .finish(.failure(AgentSessionError.stopped(reason)))
                    }
                    if Task.isCancelled {
                        return .finish(.failure(AgentSessionError.stopped("Stopped by user.")))
                    }
                    history.append("Step \(step): Aborted in-flight planner call immediately on live steering/pause — re-observing.")
                    tick.planInvalidated = true
                } else {
                    return .finish(.failure(AgentSessionError.stopped("Stopped by user.")))
                }
            } catch {
                inFlightPlannerCancel = nil
                if let reason = stopReason {
                    return .finish(.failure(AgentSessionError.stopped(reason)))
                }
                if Task.isCancelled {
                    return .finish(.failure(AgentSessionError.stopped("Stopped by user.")))
                }
                if interruptionEpoch != tick.planEpoch {
                    await waitIfPaused()
                    if let reason = stopReason {
                        return .finish(.failure(AgentSessionError.stopped(reason)))
                    }
                    if Task.isCancelled {
                        return .finish(.failure(AgentSessionError.stopped("Stopped by user.")))
                    }
                    history.append("Step \(step): Aborted in-flight planner call immediately on live steering/pause — re-observing.")
                    tick.planInvalidated = true
                } else if (error as? URLError)?.code == .cancelled {
                    return .finish(.failure(AgentSessionError.stopped("Stopped by user.")))
                } else if let previousPlanner = fallbackPlannerBeforeEscalation {
                    let failedLabel = escalatedPlannerLabel ?? "escalated planner"
                    activePlanner = previousPlanner
                    fallbackPlannerBeforeEscalation = nil
                    escalatedPlannerLabel = nil
                    eventContinuation.yield(.fallbackActivated(
                        from: failedLabel,
                        to: config.model,
                        reason: "Escalated planner failed (\(error.localizedDescription)); restored original planner"
                    ))
                } else {
                    eventContinuation.yield(.fallbackActivated(
                        from: "\(config.model) (streaming)",
                        to: config.model,
                        reason: error.localizedDescription
                    ))
                }
            }
            if let reason = stopReason {
                inFlightPlannerCancel = nil
                return .finish(.failure(AgentSessionError.stopped(reason)))
            }
            if Task.isCancelled {
                inFlightPlannerCancel = nil
                return .finish(.failure(AgentSessionError.stopped(stopReason ?? "Stopped by user.")))
            }
        }

        // Bounded parse-repair loop (up to 2 correction retries per step instead of failing immediately).
        var attempt = tick.firstAttempt
        var restoredFromFailedEscalation = false
        while attempt < 3 && tick.queuedActions.isEmpty && !tick.planInvalidated {
            var shouldAdvanceAttempt = true
            defer {
                if shouldAdvanceAttempt {
                    attempt += 1
                }
            }
            do {
                let buildStart = ContinuousClock.now
                let req = plannerRequest(attempt: attempt, streaming: false)
                tick.requestBuildMs = buildStart.elapsedMilliseconds
                let stepPlanner = activePlanner
                let planTask = Task {
                    try await stepPlanner.planNextStep(request: req)
                }
                inFlightPlannerCancel = { planTask.cancel() }
                defer { inFlightPlannerCancel = nil }
                let response = try await withTaskCancellationHandler {
                    try await planTask.value
                } onCancel: {
                    planTask.cancel()
                }
                await waitIfPaused()
                if let reason = stopReason {
                    return .finish(.failure(AgentSessionError.stopped(reason)))
                }
                if Task.isCancelled {
                    return .finish(.failure(AgentSessionError.stopped(stopReason ?? "Stopped by user.")))
                }
                if interruptionEpoch != tick.planEpoch {
                    history.append("Step \(step): User steered or paused while the model was thinking — discarded that stale proposal and will observe the screen again.")
                    tick.planInvalidated = true
                    break
                }
                if let refusal = response.refusal?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !refusal.isEmpty {
                    let error = AgentSessionError.providerRefused(refusal)
                    transcript.append(TranscriptStep(
                        step: step,
                        actionSummary: error.localizedDescription,
                        risk: RiskLevel.low.rawValue,
                        verdict: "failed",
                        frameChanged: frameChangedSincePreviousCapture,
                        latencyMs: elapsedMs(since: stepStart),
                        steeringDirectives: tick.steeringNow
                    ))
                    eventContinuation.yield(.failed(error: error.localizedDescription))
                    return .finish(.failure(error))
                }
                if let finishReason = response.finishReason?.lowercased(),
                   finishReason != "stop", finishReason != "tool_calls" {
                    let isTruncation = finishReason == "length" || finishReason == "max_tokens"
                    if isTruncation, attempt < 2 {
                        tick.correctionFeedback = "The previous answer was cut off by the output token limit. Reply with the smallest valid tool call only."
                        continue
                    }
                    if isTruncation,
                       let previousPlanner = fallbackPlannerBeforeEscalation,
                       !restoredFromFailedEscalation {
                        let failedLabel = escalatedPlannerLabel ?? "escalated planner"
                        activePlanner = previousPlanner
                        fallbackPlannerBeforeEscalation = nil
                        escalatedPlannerLabel = nil
                        tick.correctionFeedback = nil
                        eventContinuation.yield(.fallbackActivated(
                            from: failedLabel,
                            to: config.model,
                            reason: "Escalated planner failed (incomplete response: \(finishReason)); restored original planner"
                        ))
                        restoredFromFailedEscalation = true
                        attempt = 0
                        shouldAdvanceAttempt = false
                        continue
                    }
                    let error = AgentSessionError.incompleteResponse(finishReason)
                    transcript.append(TranscriptStep(
                        step: step,
                        actionSummary: error.localizedDescription,
                        risk: RiskLevel.low.rawValue,
                        verdict: "failed",
                        frameChanged: frameChangedSincePreviousCapture,
                        latencyMs: elapsedMs(since: stepStart),
                        steeringDirectives: tick.steeringNow
                    ))
                    eventContinuation.yield(.failed(error: error.localizedDescription))
                    return .finish(.failure(error))
                }
                loop.pendingZoomCrop = nil
                if let notice = response.fallbackNotice {
                    eventContinuation.yield(.fallbackActivated(from: config.model, to: response.modelUsed, reason: notice))
                }
                tick.parsedTurn = try ActionParser.parse(toolCalls: response.toolCalls, assistantText: response.assistantText)
                if let parsedTurn = tick.parsedTurn, !parsedTurn.actions.isEmpty {
                    fallbackPlannerBeforeEscalation = nil
                    escalatedPlannerLabel = nil
                }
                tick.sentUserTextForTurn = req.formattedUserText()
                tick.nonStreamingAssistantText = response.assistantText
                    ?? response.toolCalls.map { "\($0.name)(\($0.argumentsJSON))" }.joined(separator: "\n")
                tick.firstActionMs = stepStart.elapsedMilliseconds
                tick.stepTTFTMs = response.ttftMs
                tick.stepUsage = response.usage
                tick.stepModelUsed = response.modelUsed
                break
            } catch ActionParseError.missingActionName where attempt == 2 && !loop.activeAnnotations.isEmpty {
                let summary = "Highlighted \(loop.activeAnnotations.count) target(s) on screen."
                completedExplicitly = true
                eventContinuation.yield(.completed(summary: summary))
                return .finish(.success(summary))
            } catch ActionParseError.missingActionName where attempt == 2 && step > 1 && step < totalSteps && loop.emptyPlanRelookCount < 1 && !tick.planInvalidated {
                loop.emptyPlanRelookCount += 1
                loop.pendingOverrideHint = "Your previous response returned no action while the page or app may still be transitioning. Re-observe the updated screen and emit the next concrete action or call done(summary) if the goal is complete."
                try? await Task.sleep(for: .milliseconds(250))
                tick.planInvalidated = true
                break
            } catch let parseErr as ActionParseError where attempt < 2 {
                tick.correctionFeedback = Self.correctionFeedback(for: parseErr)
            } catch is CancellationError {
                if let reason = stopReason {
                    return .finish(.failure(AgentSessionError.stopped(reason)))
                }
                if Task.isCancelled {
                    return .finish(.failure(AgentSessionError.stopped("Stopped by user.")))
                }
                if interruptionEpoch != tick.planEpoch {
                    await waitIfPaused()
                    if let reason = stopReason {
                        return .finish(.failure(AgentSessionError.stopped(reason)))
                    }
                    if Task.isCancelled {
                        return .finish(.failure(AgentSessionError.stopped("Stopped by user.")))
                    }
                    history.append("Step \(step): Aborted in-flight planner call immediately on live steering/pause — re-observing.")
                    tick.planInvalidated = true
                    break
                }
                return .finish(.failure(AgentSessionError.stopped("Stopped by user.")))
            } catch {
                if let reason = stopReason {
                    return .finish(.failure(AgentSessionError.stopped(reason)))
                }
                if Task.isCancelled {
                    return .finish(.failure(AgentSessionError.stopped("Stopped by user.")))
                }
                if interruptionEpoch != tick.planEpoch {
                    await waitIfPaused()
                    if let reason = stopReason {
                        return .finish(.failure(AgentSessionError.stopped(reason)))
                    }
                    if Task.isCancelled {
                        return .finish(.failure(AgentSessionError.stopped("Stopped by user.")))
                    }
                    history.append("Step \(step): Aborted in-flight planner call immediately on live steering/pause — re-observing.")
                    tick.planInvalidated = true
                    break
                }
                if (error as? URLError)?.code == .cancelled {
                    return .finish(.failure(AgentSessionError.stopped("Stopped by user.")))
                }
                if let previousPlanner = fallbackPlannerBeforeEscalation {
                    let failedLabel = escalatedPlannerLabel ?? "escalated planner"
                    activePlanner = previousPlanner
                    fallbackPlannerBeforeEscalation = nil
                    escalatedPlannerLabel = nil
                    eventContinuation.yield(.fallbackActivated(
                        from: failedLabel,
                        to: config.model,
                        reason: "Escalated planner failed (\(error.localizedDescription)); restored original planner"
                    ))
                    if !restoredFromFailedEscalation {
                        restoredFromFailedEscalation = true
                        shouldAdvanceAttempt = false
                        continue
                    }
                }
                transcript.append(TranscriptStep(
                    step: step,
                    actionSummary: "planner failed: \(error.localizedDescription)",
                    risk: RiskLevel.low.rawValue,
                    verdict: "failed",
                    frameChanged: frameChangedSincePreviousCapture,
                    latencyMs: elapsedMs(since: stepStart),
                    steeringDirectives: tick.steeringNow
                ))
                eventContinuation.yield(.failed(error: error.localizedDescription))
                return .finish(.failure(error))
            }
        }

        if tick.planInvalidated { return .nextStep }

        if tick.queuedActions.isEmpty {
            guard let turn = tick.parsedTurn, !turn.actions.isEmpty else {
                if step > 1 && loop.emptyPlanRelookCount < 1 && !tick.planInvalidated {
                    loop.emptyPlanRelookCount += 1
                    loop.pendingOverrideHint = "Your previous response returned no action while the page or app may still be transitioning. Re-observe the updated screen and emit the next concrete action or call done(summary) if the goal is complete."
                    try? await Task.sleep(for: .milliseconds(250))
                    return .nextStep
                }
                let err = AgentSessionError.noValidAction
                transcript.append(TranscriptStep(
                    step: step,
                    actionSummary: err.localizedDescription,
                    risk: RiskLevel.low.rawValue,
                    verdict: "failed",
                    frameChanged: frameChangedSincePreviousCapture,
                    latencyMs: elapsedMs(since: stepStart),
                    steeringDirectives: tick.steeringNow
                ))
                eventContinuation.yield(.failed(error: err.localizedDescription))
                return .finish(.failure(err))
            }
            tick.queuedActions = turn.actions
            tick.turnThought = turn.thought
        }
        return .proceed(commandStream: plannedCommandStream)
    }

    func recordStepTrace(
        observed: StepObservation,
        tick: StepTick,
        transcript: inout SessionTranscript,
        settledChangeMs: Double = 0,
        totalStepMs: Double,
        usedFastPathOverride: Bool? = nil
    ) {
        let step = observed.step
        let captureMs = observed.captureMs
        let frame = observed.frame
        let frameEpoch = observed.frameEpoch
        let diffMs = observed.diffMs
        let usage = tick.streamMeta.usage ?? tick.stepUsage
        if let usage {
            sessionTokenUsage.add(usage)
        }
        let resolvedModel = tick.streamMeta.modelUsed.isEmpty ? tick.stepModelUsed : tick.streamMeta.modelUsed
        transcript.appendTrace(LatencyTrace(
            step: step,
            frameEpoch: frameEpoch,
            captureMs: captureMs,
            diffMs: max(diffMs, frame.diffMs),
            encodeMs: frame.encodeMs,
            requestBuildMs: tick.requestBuildMs,
            ttftMs: tick.streamMeta.ttftMs ?? tick.stepTTFTMs,
            firstActionMs: tick.firstActionMs,
            safetyMs: tick.stepSafetyMs,
            dispatchMs: tick.stepDispatchMs,
            settledChangeMs: settledChangeMs,
            totalStepMs: totalStepMs,
            promptTokens: usage?.inputTokens ?? 0,
            cachedTokens: usage?.cachedTokens ?? 0,
            outputTokens: usage?.outputTokens ?? 0,
            usedFastPath: usedFastPathOverride ?? (tick.isContextualFastPath || tick.usedDecision2FastJudge),
            modelUsed: resolvedModel
        ))
        let budget = SessionBudget(maxSteps: config.maxSteps, maxCostUSD: config.costBudgetUSD)
        let snapshot = budget.snapshot(
            step: step,
            inputTokens: sessionTokenUsage.inputTokens,
            cachedTokens: sessionTokenUsage.cachedTokens,
            outputTokens: sessionTokenUsage.outputTokens,
            provider: config.provider
        )
        if snapshot.level != .ok,
           snapshot.level > announcedBudgetLevel,
           let message = snapshot.message {
            announcedBudgetLevel = snapshot.level
            eventContinuation.yield(.spoke(message))
        }
    }

    // MARK: - Planner Stream

    private final class StreamCancellationBridge: @unchecked Sendable {
        let lock = NSLock()
        var task: Task<Void, Never>?
        var continuation: AsyncThrowingStream<PlannerStreamEvent, Error>.Continuation?
    }

    private static func cancellablePlannerStream(
        _ upstream: AsyncThrowingStream<PlannerStreamEvent, Error>
    ) -> (stream: AsyncThrowingStream<PlannerStreamEvent, Error>, cancel: @Sendable () -> Void) {
        let bridge = StreamCancellationBridge()
        let stream = AsyncThrowingStream<PlannerStreamEvent, Error> { cont in
            let producer = Task {
                do {
                    for try await event in upstream {
                        if Task.isCancelled {
                            cont.finish(throwing: CancellationError())
                            return
                        }
                        cont.yield(event)
                    }
                    cont.finish()
                } catch {
                    cont.finish(throwing: error)
                }
            }
            bridge.lock.withLock {
                bridge.task = producer
                bridge.continuation = cont
            }
            cont.onTermination = { _ in
                producer.cancel()
            }
        }
        let cancelFn: @Sendable () -> Void = {
            let (task, cont) = bridge.lock.withLock { (bridge.task, bridge.continuation) }
            cont?.finish(throwing: CancellationError())
            task?.cancel()
        }
        return (stream, cancelFn)
    }

    /// Advances the planner stream to its next action, surfacing fallback notices and collecting metadata.
    func nextStreamedAction(
        _ iterator: inout AsyncThrowingStream<PlannerStreamEvent, Error>.Iterator,
        meta: inout StreamMeta
    ) async throws -> DesktopAction? {
        while let event = try await iterator.next(isolation: self) {
            switch event {
            case let .action(action):
                return action
            case let .fallbackActivated(from, to, reason):
                eventContinuation.yield(.fallbackActivated(from: from.isEmpty ? config.model : from, to: to, reason: reason))
            case let .completed(modelUsed, _, ttftMs, usage, rawAssistantText):
                if !modelUsed.isEmpty { meta.modelUsed = modelUsed }
                if let ttftMs { meta.ttftMs = ttftMs }
                if let usage { meta.usage = usage }
                if let rawAssistantText { meta.rawAssistantText = rawAssistantText }
                meta.completed = true
                continue
            }
        }
        return nil
    }

    func drainStreamMeta(
        _ iterator: inout AsyncThrowingStream<PlannerStreamEvent, Error>.Iterator,
        meta: inout StreamMeta
    ) async {
        while !meta.completed {
            do {
                guard let event = try await iterator.next(isolation: self) else { break }
                switch event {
                case .action:
                    continue
                case let .fallbackActivated(from, to, reason):
                    eventContinuation.yield(.fallbackActivated(from: from.isEmpty ? config.model : from, to: to, reason: reason))
                case let .completed(modelUsed, _, ttftMs, usage, rawAssistantText):
                    if !modelUsed.isEmpty { meta.modelUsed = modelUsed }
                    if let ttftMs { meta.ttftMs = ttftMs }
                    if let usage { meta.usage = usage }
                    if let rawAssistantText { meta.rawAssistantText = rawAssistantText }
                    meta.completed = true
                }
            } catch {
                break
            }
        }
    }

    static func correctionFeedback(for error: ActionParseError) -> String {
        if error == .missingActionName {
            return "Keep reasoning brief and emit a valid tool call immediately (e.g. annotate or done)."
        }
        return "\(error.localizedDescription) Return valid JSON matching one of the declared tools."
    }

    func waitIfPaused() async {
        guard isPaused && stopReason == nil else { return }
        await withCheckedContinuation { continuation in
            pauseWaiters.append(continuation)
        }
    }

    func reviewAction(_ reason: String, autoDeny: Bool) async -> ConfirmationChoice {
        guard !autoDeny, !Task.isCancelled, stopReason == nil else { return .deny }
        guard let confirmationHandler else { return await awaitUserConfirmation() }
        guard !screenLockChecker(), await confirmationHandler(reason),
              !Task.isCancelled, stopReason == nil, !screenLockChecker() else { return .deny }
        return .allowOnce
    }

    private func awaitUserConfirmation() async -> ConfirmationChoice {
        await withCheckedContinuation { continuation in
            confirmationContinuation = continuation
        }
    }

    /// Skydive `confirm MILLISECONDS X,Y`: wait for the user's click/key or the model-chosen
    /// timeout, whichever comes first. Timeout continues; an explicit deny cancels the turn.
    func awaitConfirmationOrTimeout(milliseconds: Int) async -> ConfirmationChoice {
        let bounded = min(max(milliseconds, 100), 30_000)
        let timeoutTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(bounded))
            guard !Task.isCancelled else { return }
            await self?.resolveConfirmation(.allowOnce)
        }
        let choice = await awaitUserConfirmation()
        timeoutTask.cancel()
        return choice
    }

    func elapsedMs(since start: ContinuousClock.Instant) -> Int {
        let dur = start.duration(to: .now)
        return max(1, Int(dur.components.seconds * 1000) + Int(dur.components.attoseconds / 1_000_000_000_000_000))
    }
}

public enum AgentSessionError: Error, LocalizedError, Sendable {
    case stopped(String)
    case blocked(String)
    case noValidAction
    case targetNotFound(String)
    case incompleteResponse(String)
    case providerRefused(String)

    public var errorDescription: String? {
        switch self {
        case let .stopped(reason): reason
        case let .blocked(reason): "Blocked by safety policy: \(reason)"
        case .noValidAction: "Model produced no valid action."
        case let .targetNotFound(msg): msg
        case let .incompleteResponse(reason):
            "The model stopped before completing its answer (finish_reason=\(reason)). No action was executed."
        case let .providerRefused(reason):
            "The model refused the request: \(reason)"
        }
    }
}
