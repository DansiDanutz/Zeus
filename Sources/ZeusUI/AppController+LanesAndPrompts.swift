import AppKit
import CoreGraphics
import Foundation
import ZeusBrain
import ZeusCore
import ZeusDesktop
import ZeusVoice

extension AppController {
    func installActiveLaneForTesting(id: String, session: AgentSession) {
        activeLanes[id] = (session: session, task: Task {}, useLiveStream: false)
        activeLaneCount = activeLanes.count
        pausedLaneIDs.remove(id)
        isRunning = true
    }

    func isLanePausedForTesting(id: String) -> Bool {
        pausedLaneIDs.contains(id)
    }

    func setConfirmationOwnerForTesting(_ session: AgentSession?) {
        confirmationOwner = session
    }

    func removeActiveLaneForTesting(id: String) {
        activeLanes.removeValue(forKey: id)
        pausedLaneIDs.remove(id)
        activeLaneCount = activeLanes.count
        isRunning = !activeLanes.isEmpty
        syncAggregatePausedState()
    }

    func syncAggregatePausedState() {
        isPaused = LanePromptPolicy.aggregateIsPaused(activeLaneIDs: activeLanes.keys, pausedLaneIDs: pausedLaneIDs)
    }

    // MARK: - Sessions & Workflows

    var canStartParallelTask: Bool {
        config.allowConcurrentLanes && config.provider != .demo && isRunning && pendingQuestion == nil
            && (1..<3).contains(activeLaneCount)
    }

    func submitParallelTask() {
        let goal = parallelPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canStartParallelTask, !goal.isEmpty else { return }
        showingParallelPrompt = false
        parallelPrompt = ""
        if isPaused { setLanesPaused(false) }
        startSession(goal: goal)
    }

    public func submitOrSteer(text overrideText: String? = nil) {
        let prompt = (overrideText ?? inputText).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return }
        // The asking lane ends when it emits the question. Its reply starts a
        // new session with the conversation context, never a steer of a sibling.
        if pendingQuestion != nil && isRunning && (!config.allowConcurrentLanes || activeLanes.count >= 3) {
            inputText = prompt
            return
        }
        if overrideText == nil {
            inputText = ""
        }
        isInputFocused = false
        onResignHUDFocus?()

        if pendingQuestion == nil, let session = activeSession, isRunning {
            Task {
                await session.steer(prompt)
            }
            return
        }

        startSession(goal: prompt, useFakeDemo: config.provider == .demo)
    }

    public func runWorkflow(_ workflow: SavedWorkflow) {
        config.interactionMode = workflow.mode
        if let review = workflow.reviewMode {
            config.reviewMode = review
        }
        saveConfig()
        if isRunning {
            emergencyStop(endLiveSession: false)
        }
        startSession(goal: workflow.prompt, useFakeDemo: config.provider == .demo)
    }

    public func runSafeDemoPreview() {
        runGuideAnnotationPreview()
    }

    public func runGuideAnnotationPreview() {
        if isRunning {
            emergencyStop(endLiveSession: false)
        }
        startSession(
            goal: "Highlight target control safely (Guide Preview)",
            useFakeDemo: true,
            forcedMode: .guide,
            forcedReview: .dryRun
        )
    }

    public func runActDryRunPreview() {
        if isRunning {
            emergencyStop(endLiveSession: false)
        }
        startSession(
            goal: "Preview desktop action safely (Act Dry-Run)",
            useFakeDemo: true,
            forcedMode: .act,
            forcedReview: .dryRun
        )
    }

    public func addWorkflow(
        name: String,
        prompt: String,
        mode: InteractionMode,
        reviewMode: ReviewMode? = nil
    ) {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty, !cleanPrompt.isEmpty else { return }
        config.workflows.append(
            SavedWorkflow(
                name: cleanName,
                prompt: cleanPrompt,
                mode: mode,
                reviewMode: reviewMode
            )
        )
        saveConfig()
        refreshWorkflowSuggestions()
    }

    public func updateWorkflow(
        id: String,
        name: String,
        prompt: String,
        mode: InteractionMode,
        reviewMode: ReviewMode? = nil
    ) {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty, !cleanPrompt.isEmpty,
              let index = config.workflows.firstIndex(where: { $0.id == id }) else {
            return
        }
        config.workflows[index].name = cleanName
        config.workflows[index].prompt = cleanPrompt
        config.workflows[index].mode = mode
        config.workflows[index].reviewMode = reviewMode
        saveConfig()
        refreshWorkflowSuggestions()
    }

    public func deleteWorkflow(id: String) {
        config.workflows.removeAll { $0.id == id }
        saveConfig()
        refreshWorkflowSuggestions()
    }

    public func restoreDefaultWorkflows() {
        config.workflows = SavedWorkflow.defaults
        saveConfig()
        refreshWorkflowSuggestions()
    }

    public func restoreDefaultPrivacyBlackoutBundleIDs() {
        config.privacyBlackoutBundleIDs = defaultPrivacyBlackoutBundleIDs
        saveConfig()
    }

    public func clearStepLogs() {
        stepLogs.removeAll()
    }

    public func startSession(
        goal: String,
        useFakeDemo: Bool = false,
        forcedMode: InteractionMode? = nil,
        forcedReview: ReviewMode? = nil
    ) {
        if config.allowConcurrentLanes && !useFakeDemo && activeLanes.count >= 3 {
            appendLog("Task refused: concurrent lane capacity reached.")
            return
        }
        if let turnTimestamp = lastTurnTimestamp,
           Date().timeIntervalSince(turnTimestamp) > 600,
           pendingQuestion == nil {
            conversationTurns.removeAll()
        }
        lastTurnTimestamp = Date()
        pendingQuestion = nil
        bufferedVoicePreview = ""
        livePartialTranscript = ""
        donePillResetTask?.cancel()
        donePillResetTask = nil
        isShowingDonePill = false
        turnFlushTask?.cancel()
        turnFlushTask = nil
        turnAssembler.reset()

        let priorTurns = Array(conversationTurns.suffix(8))
        appendConversationTurn(ConversationTurn(role: .user, text: goal))

        var runConfig = config
        if let forcedMode { runConfig.interactionMode = forcedMode }
        if let forcedReview { runConfig.reviewMode = forcedReview }

        let driver: DesktopInputDriver = (useFakeDemo || runConfig.reviewMode == .dryRun || runConfig.interactionMode == .guide)
            ? DryRunInputDriver()
            : CoreGraphicsInputDriver(mouseSpeed: runConfig.mouseSpeed)

        // Exact half-delta / full-delta RelativeScrollMemory fast path (0 AI calls, 0 capture).
        if activeLanes.isEmpty && !useFakeDemo && runConfig.fastCommandRoutingEnabled,
           let followUp = relativeScrollMemory.matchFollowUp(goal, now: Date().timeIntervalSince1970),
           case let .scroll(_, dx, dy) = followUp {
            stopGlideScroll()
            let label = dy < 0 ? "Scrolling down…" : (dy > 0 ? "Scrolling up…" : "Scrolling…")
            statusLabel = label
            liveActionVerb = label
            appendLog("Fast scroll follow-up: dx=\(Int(dx)) dy=\(Int(dy))")
            Task {
                try? await driver.scroll(at: nil, deltaX: dx, deltaY: dy)
                await MainActor.run {
                    if self.activeLanes.isEmpty {
                        self.isRunning = false
                        self.liveActionVerb = ""
                        self.statusLabel = self.isLiveVoiceMode ? "Live Voice…" : "Done"
                    }
                }
            }
            return
        }

        let canAddConcurrentLane = runConfig.allowConcurrentLanes
            && !useFakeDemo
            && !activeLanes.isEmpty
            && activeLanes.count < 3

        if !canAddConcurrentLane {
            for (oldID, oldLane) in activeLanes {
                oldLane.task.cancel()
                let s = oldLane.session
                Task {
                    await s.emergencyStop(reason: "Replaced by new command")
                    await ConcurrentTaskArbiter.shared.releaseLane(id: oldID)
                }
            }
            activeLanes.removeAll()
            pausedLaneIDs.removeAll()
            activeTask?.cancel()
            activeLaneCount = 0
        }

        companionClearTask?.cancel()
        stopGlideScroll()
        if !canAddConcurrentLane { resetLanePrompts() }
        activeFallbackNotice = nil
        lastResolvedTargetPoint = nil
        isRunning = true
        isPaused = false
        lastPlannedIsAnnotation = false
        liveActionVerb = canAddConcurrentLane ? "Starting lane \(activeLanes.count + 1)…" : "Starting…"
        statusLabel = liveActionVerb
        appendLog("Goal: \(goal)")

        activeRunMode = runConfig.interactionMode
        activeRunReview = runConfig.reviewMode

        if runConfig.showCompanionPointer {
            buddy.setThinking(verb: runConfig.interactionMode == .guide ? "Guiding…" : "Starting…")
        }

        let planner: VisionPlannerClient = useFakeDemo
            ? DemoScriptedClient()
            : ProviderFactory.makeClient(config: runConfig, keychain: keychainStore)
        let capturer: ScreenCapturing = useFakeDemo
            ? SyntheticScreenCapture()
            : liveScreenStream

        let prePlan = parkedPreplan
        parkedPreplan = nil
        let preFrame = parkedPrefetchedFrame
        parkedPrefetchedFrame = nil
        speculativeTask?.cancel()
        speculativeTask = nil
        partialClauseDetector.reset()

        let laneID = "lane-\(UUID().uuidString.prefix(8))"
        let store = keychainStore
        let escalationConfig = runConfig
        let escalationProvider: (@Sendable () -> (label: String, client: VisionPlannerClient)?)? = runConfig.escalateModelOnStuck
            ? { @Sendable in ProviderFactory.buildEscalatedClient(from: escalationConfig, keychain: store) }
            : nil
        let gazeProvider: (@Sendable () -> PointSpec?)? = runConfig.gazeTrackingEnabled
            ? { @Sendable in GazeTracker.shared.currentFixationGridPoint() }
            : nil
        let session = AgentSession(
            goal: goal,
            config: runConfig,
            planner: planner,
            capturer: capturer,
            inputDriver: driver,
            learningStore: learningStore,
            escalationPlannerProvider: escalationProvider,
            gazeHintProvider: gazeProvider,
            taskArbiter: runConfig.allowConcurrentLanes ? ConcurrentTaskArbiter.shared : nil,
            laneID: runConfig.allowConcurrentLanes ? laneID : nil,
            conversationContext: priorTurns,
            prefetchedFrame: useFakeDemo ? nil : preFrame,
            prefetchedPlan: useFakeDemo ? nil : prePlan
        )
        activeSession = session

        if runConfig.fastCommandRoutingEnabled,
           let matchedFast = FastCommandRouter.match(goal: goal, interactionMode: runConfig.interactionMode),
           case let .scroll(_, dx, dy) = matchedFast {
            relativeScrollMemory.record(deltaX: dx, deltaY: dy, now: Date().timeIntervalSince1970)
        }

        let isInstantFastPath = !useFakeDemo &&
            runConfig.fastCommandRoutingEnabled &&
            FastCommandRouter.match(goal: goal, interactionMode: runConfig.interactionMode) != nil
        let useLiveStream = !useFakeDemo && !isInstantFastPath
        let task = Task { [weak self] in
            guard let self else { return }
            guard !Task.isCancelled else { return }
            if runConfig.allowConcurrentLanes {
                // Defer target-app ownership until AgentSession.dispatch calls waitForAppAvailability
                // so two concurrent lanes targeting the same app never deadlock on admission.
                guard await ConcurrentTaskArbiter.shared.tryAcquireLane(id: laneID) else {
                    guard self.activeLanes[laneID] != nil else { return }
                    self.appendLog("Task refused: concurrent lane capacity reached.")
                    self.activeLanes.removeValue(forKey: laneID)
                    self.pausedLaneIDs.remove(laneID)
                    self.activeLaneCount = self.activeLanes.count
                    self.isRunning = !self.activeLanes.isEmpty
                    self.syncAggregatePausedState()
                    if let remaining = self.activeLanes.values.first {
                        self.activeSession = remaining.session
                        self.activeTask = remaining.task
                    } else {
                        self.activeSession = nil
                        self.activeTask = nil
                    }
                    self.statusLabel = self.isRunning ? "Running…" : "Ready"
                    return
                }
            }
            guard !Task.isCancelled else {
                if runConfig.allowConcurrentLanes { await ConcurrentTaskArbiter.shared.releaseLane(id: laneID) }
                return
            }
            if useLiveStream {
                try? await self.liveScreenStream.start(
                    maxDimension: 1280,
                    blackoutBundleIDs: runConfig.privacyBlackoutBundleIDs,
                    frameRate: 20,
                    incognitoShieldEnabled: runConfig.incognitoShieldEnabled
                )
            }
            let consumer = Task {
                for await event in session.events {
                    await MainActor.run {
                        guard self.activeLanes[laneID]?.session === session else { return }
                        self.handle(event: event, from: session)
                    }
                }
            }
            _ = await session.run(autoDenyConfirmations: false)
            _ = await consumer.value
            if runConfig.allowConcurrentLanes {
                await ConcurrentTaskArbiter.shared.releaseLane(id: laneID)
            }
            let shouldStopStream = await MainActor.run { () -> Bool in
                guard self.activeLanes.removeValue(forKey: laneID) != nil else { return false }
                self.pausedLaneIDs.remove(laneID)
                self.discardPrompts(for: session)
                self.activeLaneCount = self.activeLanes.count
                let stillHasStreamLane = self.activeLanes.values.contains(where: \.useLiveStream)
                if let remaining = self.activeLanes.values.first {
                    self.activeSession = remaining.session
                    self.activeTask = remaining.task
                    self.syncAggregatePausedState()
                } else {
                    self.isRunning = false
                    self.isPaused = false
                    self.showingParallelPrompt = false
                    self.activeSession = nil
                    self.liveActionVerb = ""
                    self.scheduleCompanionClear()
                    if self.isLiveVoiceMode {
                        self.statusLabel = self.pendingQuestion != nil ? "Live Voice · Reply" : "Live Voice…"
                    }
                }
                return useLiveStream && !stillHasStreamLane && self.liveCoordinator == nil
            }
            if shouldStopStream {
                await self.liveScreenStream.stop()
            }
        }
        activeTask = task
        activeLanes[laneID] = (session: session, task: task, useLiveStream: useLiveStream)
        activeLaneCount = activeLanes.count
    }

    public func clearConversation() {
        turnFlushTask?.cancel()
        turnFlushTask = nil
        turnAssembler.reset()
        bufferedVoicePreview = ""
        livePartialTranscript = ""
        pendingQuestion = nil
        lastSpokenText = ""
        liveReplyText = ""
        liveReplyTurnSealed = true
        liveInputTurnSealed = true
        hasPendingLiveReplyTurn = false
        hasPendingLiveInputTurn = false
        lastHeardTranscript = ""
        activeFallbackNotice = nil
        conversationTurns.removeAll()
        lastTurnTimestamp = nil
    }

    // MARK: - Controls

    public static func isConfirmationApprovalArmed(
        appearedAt: ContinuousClock.Instant?,
        now: ContinuousClock.Instant = .now,
        guardMs: Int = 400
    ) -> Bool {
        guard let appearedAt else { return false }
        let elapsed = appearedAt.duration(to: now)
        let elapsedMs = Double(elapsed.components.seconds) * 1000.0
            + Double(elapsed.components.attoseconds) / 1_000_000_000_000_000.0
        return elapsedMs >= Double(max(0, guardMs))
    }

    public func recordExternalFrontmostAppIfNeeded() {
        guard let frontPID = frontmostAppPIDProvider(),
              frontPID != ProcessInfo.processInfo.processIdentifier else {
            return
        }
        lastExternalFrontmostPID = frontPID
    }

    func requestLiveConfirmation(action: DesktopAction, reason: String) async -> Bool {
        finishLiveConfirmation(false)
        guard pendingConfirmation == nil, pendingReview == nil, !Task.isCancelled else { return false }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                presentConfirmation(step: 0, action: action, reason: reason)
                liveConfirmation = (id, continuation)
                if Task.isCancelled { finishLiveConfirmation(false) }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard self?.liveConfirmation?.id == id else { return }
                self?.finishLiveConfirmation(false)
            }
        }
    }

    func finishLiveConfirmation(_ allowed: Bool) {
        guard let pending = liveConfirmation else { return }
        liveConfirmation = nil
        clearPendingConfirmationState()
        pending.continuation.resume(returning: allowed)
        presentNextConfirmation()
    }

    public func presentConfirmation(
        step: Int,
        action: DesktopAction,
        reason: String,
        armDelayMs: Int = 400
    ) {
        finishLiveConfirmation(false)
        if let frontPID = frontmostAppPIDProvider(),
           frontPID != ProcessInfo.processInfo.processIdentifier {
            lastExternalFrontmostPID = frontPID
            preConfirmationFrontmostPID = frontPID
        } else {
            preConfirmationFrontmostPID = lastExternalFrontmostPID
        }
        confirmationArmTask?.cancel()
        confirmationAppearedAt = .now
        isConfirmationAllowArmed = armDelayMs <= 0
        pendingConfirmation = (step, action, reason)
        guard armDelayMs > 0 else { return }
        confirmationArmTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(armDelayMs))
            guard !Task.isCancelled, let self, self.pendingConfirmation != nil else { return }
            self.isConfirmationAllowArmed = true
        }
    }

    private func resetLanePrompts() {
        queuedConfirmations.removeAll()
        reviewClearTask?.cancel()
        reviewOwner = nil
        pendingReview = nil
        clearPendingConfirmationState()
    }

    func discardPrompts(for session: AgentSession) {
        queuedConfirmations.removeAll { $0.session === session }
        if confirmationOwner === session { clearPendingConfirmationState() }
        if reviewOwner === session {
            reviewClearTask?.cancel()
            pendingReview = nil
            reviewOwner = nil
        }
        presentNextConfirmation()
    }

    func presentNextConfirmation() {
        guard pendingConfirmation == nil, pendingReview == nil, !queuedConfirmations.isEmpty else { return }
        let next = queuedConfirmations.removeFirst()
        handle(event: next.event, from: next.session)
    }

    private func clearPendingConfirmationState() {
        confirmationOwner = nil
        let pendingLive = liveConfirmation
        liveConfirmation = nil
        pendingLive?.continuation.resume(returning: false)
        confirmationArmTask?.cancel()
        confirmationArmTask = nil
        confirmationAppearedAt = nil
        isConfirmationAllowArmed = false
        pendingConfirmation = nil
        preConfirmationFrontmostPID = nil
    }

    private func restoreFocusAfterConfirmation() -> Bool {
        onResignHUDFocus?()
        guard let pid = preConfirmationFrontmostPID else { return false }
        preConfirmationFrontmostPID = nil
        return activateAppHandler(pid)
    }

    public func approveConfirmation(sessionWide: Bool, fromUserClick: Bool = true) {
        if pendingConfirmation == nil {
            if pendingReview != nil { approveReview() }
            return
        }
        if fromUserClick {
            guard isConfirmationAllowArmed || Self.isConfirmationApprovalArmed(appearedAt: confirmationAppearedAt) else {
                return
            }
        }
        let restored = restoreFocusAfterConfirmation()
        lanePolicy.grantTakeoverGrace(
            ownerSessionID: confirmationOwner.map(ObjectIdentifier.init),
            live: liveConfirmation != nil || promptOwnerSession == nil,
            now: .now
        )
        if liveConfirmation != nil { finishLiveConfirmation(true); return }
        stopGlideScroll()
        let owner = confirmationOwner
        clearPendingConfirmationState()
        presentNextConfirmation()
        if config.showCompanionPointer {
            buddy.setThinking(verb: "Continuing…")
        }
        guard let session = owner else { return }
        Task {
            if restored {
                try? await Task.sleep(for: .milliseconds(40))
            }
            await session.resolveConfirmation(sessionWide ? .allowSession : .allowOnce)
        }
    }

    public func denyConfirmation() {
        if pendingConfirmation == nil {
            if pendingReview != nil { cancelReview() }
            return
        }
        _ = restoreFocusAfterConfirmation()
        lanePolicy.clearTakeoverGrace()
        if liveConfirmation != nil { finishLiveConfirmation(false); return }
        stopGlideScroll()
        let owner = confirmationOwner
        clearPendingConfirmationState()
        presentNextConfirmation()
        guard let session = owner else { return }
        Task {
            await session.resolveConfirmation(.deny)
        }
    }

    /// Continue past a Skydive `confirm MILLISECONDS X,Y` review pause immediately.
    public func approveReview() {
        guard pendingReview != nil else { return }
        lanePolicy.grantTakeoverGrace(
            ownerSessionID: reviewOwner.map(ObjectIdentifier.init), live: false, now: .now
        )
        reviewClearTask?.cancel()
        reviewClearTask = nil
        let owner = reviewOwner
        reviewOwner = nil
        pendingReview = nil
        presentNextConfirmation()
        guard let session = owner else { return }
        Task { await session.resolveConfirmation(.allowOnce) }
    }

    /// Cancel the current turn while a Skydive review pause is waiting.
    public func cancelReview() {
        guard pendingReview != nil else { return }
        lanePolicy.clearTakeoverGrace()
        reviewClearTask?.cancel()
        reviewClearTask = nil
        let owner = reviewOwner
        reviewOwner = nil
        pendingReview = nil
        presentNextConfirmation()
        guard let session = owner else { return }
        Task { await session.resolveConfirmation(.deny) }
    }

    public func pauseOrResume() {
        setLanesPaused(!isPaused)
    }

    func setLanesPaused(_ paused: Bool, reason: String = "Paused by user") {
        let sessions = activeLanes.values.map(\.session)
        guard !sessions.isEmpty else { return }
        if paused {
            pausedLaneIDs.formUnion(activeLanes.keys)
            cancelSpeculativePreplan()
        } else {
            pausedLaneIDs.removeAll()
        }
        Task {
            await withTaskGroup(of: Void.self) { group in
                for session in sessions {
                    group.addTask {
                        if paused { await session.pause(reason: reason) }
                        else { await session.resume() }
                    }
                }
            }
        }
    }

    /// Stops everything Zeus is doing.
    /// - Parameter endLiveSession: `true` for the kill switch (Esc×2, the stop button, a spoken
    ///   "stop"). `false` when the caller only clears the current run before starting another
    ///   and an open duplex live session should stay connected.
    public func emergencyStop(endLiveSession: Bool = true) {
        // A duplex live session clicks and types from its own queue, outside the task lanes
        // cancelled below, and the model can start the next action by itself. A kill switch
        // has to end that session; local Live Voice only listens, so it keeps running.
        if endLiveSession, liveCoordinator != nil {
            stopLiveVoiceMode()
        }
        lanePolicy.clearTakeoverGrace()
        stopGlideScroll()
        resetLanePrompts()
        showingParallelPrompt = false
        cancelSpeculativePreplan()
        parkedPrefetchedFrame = nil
        let lanesToStop = activeLanes
        activeLanes.removeAll()
        pausedLaneIDs.removeAll()
        activeLaneCount = 0
        for (_, lane) in lanesToStop {
            lane.task.cancel()
        }
        activeTask?.cancel()
        donePillResetTask?.cancel()
        donePillResetTask = nil
        isShowingDonePill = false
        liveActionVerb = ""
        voiceSpeaker.stop()
        fishRealtimeClient?.interruptOutput()
        livePCMPlayer.interruptAndFlush()
        isSpeakingVoice = false
        onSpatialTargetUpdated?(nil)
        Task {
            await liveScreenStream.stop()
        }
        if isLiveVoiceMode {
            buddy.setListening(active: config.showCompanionPointer, level: micLevel)
        } else {
            buddy.hide()
        }
        if lanesToStop.isEmpty {
            guard let session = activeSession else {
                isRunning = false
                isPaused = false
                statusLabel = isLiveVoiceMode ? "Live Voice…" : "Stopped"
                return
            }
            Task {
                await session.emergencyStop(reason: "Stopped by user (Esc×2)")
            }
            return
        }
        activeSession = nil
        isRunning = false
        isPaused = false
        statusLabel = isLiveVoiceMode ? "Live Voice…" : "Stopped"
        Task {
            for (laneID, lane) in lanesToStop {
                await lane.session.emergencyStop(reason: "Stopped by user (Esc×2)")
                await ConcurrentTaskArbiter.shared.releaseLane(id: laneID)
            }
        }
    }

    private var promptOwnerSession: AgentSession? {
        confirmationOwner ?? reviewOwner
    }

    private func unrelatedActiveLaneEntries(
        exemptSessionID: ObjectIdentifier?,
        exemptAllIfNoOwnerAndSingleLane: Bool
    ) -> [(id: String, session: AgentSession)] {
        let unrelated = Set(LanePromptPolicy.unrelatedActiveLaneIDs(
            lanes: activeLanes.map { .init(id: $0.key, sessionID: ObjectIdentifier($0.value.session)) },
            pausedLaneIDs: pausedLaneIDs,
            exemptSessionID: exemptSessionID,
            exemptAllIfNoOwnerAndSingleLane: exemptAllIfNoOwnerAndSingleLane,
            hasLiveConfirmation: liveConfirmation != nil
        ))
        return activeLanes.compactMap { id, lane in
            unrelated.contains(id) ? (id: id, session: lane.session) : nil
        }
    }

    private func isLiveActUnrelated(exemptLive: Bool, promptHasSessionOwner: Bool) -> Bool {
        guard isLiveVoiceMode, liveCoordinator != nil, isLiveCoordinatorActing,
              config.interactionMode == .act, config.reviewMode != .dryRun else {
            return false
        }
        return !exemptLive || promptHasSessionOwner
    }

    private func pauseUnrelatedProducers(
        exemptSessionID: ObjectIdentifier?,
        exemptLive: Bool,
        exemptAllIfNoOwnerAndSingleLane: Bool
    ) {
        if glideScrollTask != nil {
            stopGlideScroll()
            appendLog("Stopped auto-scroll — manual mouse/keyboard takeover")
        }
        if let coordinator = liveCoordinator,
           isLiveActUnrelated(exemptLive: exemptLive, promptHasSessionOwner: exemptSessionID != nil) {
            isLiveCoordinatorActing = false
            Task {
                await coordinator.cancelActiveTools(reason: "Cancelled live action — manual mouse/keyboard takeover")
            }
            appendLog("Cancelled live action — manual mouse/keyboard takeover")
            if !isRunning {
                statusLabel = "Live Voice…"
            }
        }
        let unrelated = unrelatedActiveLaneEntries(
            exemptSessionID: exemptSessionID,
            exemptAllIfNoOwnerAndSingleLane: exemptAllIfNoOwnerAndSingleLane
        )
        guard !unrelated.isEmpty else { return }
        pausedLaneIDs.formUnion(unrelated.map(\.id))
        cancelSpeculativePreplan()
        Task {
            await withTaskGroup(of: Void.self) { group in
                for entry in unrelated {
                    group.addTask {
                        await entry.session.pause(reason: "Paused — manual mouse/keyboard takeover")
                    }
                }
            }
        }
    }

    public func handleHumanTakeover(now: ContinuousClock.Instant = .now) {
        if pendingConfirmation != nil || pendingReview != nil {
            let owner = promptOwnerSession
            pauseUnrelatedProducers(
                exemptSessionID: owner.map(ObjectIdentifier.init),
                exemptLive: liveConfirmation != nil || owner == nil,
                exemptAllIfNoOwnerAndSingleLane: true
            )
            return
        }
        if let owner = lanePolicy.activeGraceOwner(now: now) {
            pauseUnrelatedProducers(
                exemptSessionID: owner.sessionID,
                exemptLive: owner.live,
                exemptAllIfNoOwnerAndSingleLane: false
            )
            return
        }
        if glideScrollTask != nil {
            stopGlideScroll()
            appendLog("Stopped auto-scroll — manual mouse/keyboard takeover")
        }
        if let coordinator = liveCoordinator, isLiveCoordinatorActing,
           Self.shouldActivateTakeoverGuard(
               isRunning: false, isPaused: false, isLiveVoiceMode: isLiveVoiceMode,
               hasLiveCoordinator: true, isLiveCoordinatorActing: true,
               interactionMode: config.interactionMode, reviewMode: config.reviewMode,
               hasPendingPrompt: false
           ) {
            isLiveCoordinatorActing = false
            Task {
                await coordinator.cancelActiveTools(reason: "Cancelled live action — manual mouse/keyboard takeover")
            }
            appendLog("Cancelled live action — manual mouse/keyboard takeover")
            if !isRunning {
                statusLabel = "Live Voice…"
            }
        }
        guard isRunning, !isPaused else { return }
        setLanesPaused(true, reason: "Paused — manual mouse/keyboard takeover")
    }

    static func shouldActivateTakeoverGuard(
        isRunning: Bool,
        isPaused: Bool,
        isLiveVoiceMode: Bool,
        hasLiveCoordinator: Bool,
        isLiveCoordinatorActing: Bool = false,
        isGlideScrolling: Bool = false,
        interactionMode: InteractionMode,
        reviewMode: ReviewMode,
        hasPendingPrompt: Bool = false,
        hasUnrelatedActiveProducers: Bool = false
    ) -> Bool {
        LanePromptPolicy.shouldActivateTakeoverGuard(
            isRunning: isRunning,
            isPaused: isPaused,
            isLiveVoiceMode: isLiveVoiceMode,
            hasLiveCoordinator: hasLiveCoordinator,
            isLiveCoordinatorActing: isLiveCoordinatorActing,
            isGlideScrolling: isGlideScrolling,
            interactionMode: interactionMode,
            reviewMode: reviewMode,
            hasPendingPrompt: hasPendingPrompt,
            hasUnrelatedActiveProducers: hasUnrelatedActiveProducers
        )
    }

    func refreshTakeoverGuardActivation() {
        let hasPrompt = pendingConfirmation != nil || pendingReview != nil
        let owner = promptOwnerSession
        let hasUnrelatedLanes = !unrelatedActiveLaneEntries(
            exemptSessionID: owner.map(ObjectIdentifier.init),
            exemptAllIfNoOwnerAndSingleLane: true
        ).isEmpty
        let hasUnrelatedLive = isLiveActUnrelated(
            exemptLive: liveConfirmation != nil || owner == nil,
            promptHasSessionOwner: owner != nil
        )
        let unrelatedActive = hasPrompt && (glideScrollTask != nil || hasUnrelatedLanes || hasUnrelatedLive)
        let hasActiveUnpausedLane = isRunning && (!isPaused || activeLanes.keys.contains { !pausedLaneIDs.contains($0) })
        onAgentActiveChanged?(Self.shouldActivateTakeoverGuard(
            isRunning: hasActiveUnpausedLane,
            isPaused: !hasActiveUnpausedLane && isPaused,
            isLiveVoiceMode: isLiveVoiceMode,
            hasLiveCoordinator: liveCoordinator != nil,
            isLiveCoordinatorActing: isLiveCoordinatorActing,
            isGlideScrolling: glideScrollTask != nil,
            interactionMode: config.interactionMode,
            reviewMode: config.reviewMode,
            hasPendingPrompt: hasPrompt,
            hasUnrelatedActiveProducers: unrelatedActive
        ))
    }

    public func handleTakeoverGuardDegraded(_ reason: String) {
        appendLog("Warning: \(reason)")
        if !isRunning && !isLiveVoiceMode {
            statusLabel = "Permission Needed"
        }
    }
}
