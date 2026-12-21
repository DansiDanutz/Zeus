import CoreGraphics
import Foundation
import ZeusCore
import ZeusDesktop

extension AgentSession {
    /// Pre-loop local command routing. Returns nil when no fast command matched.
    func runFastCommandPath(
        transcript: inout SessionTranscript,
        autoDenyConfirmations: Bool
    ) async -> Result<String, Error>? {
        if config.fastCommandRoutingEnabled && interactionMode == .act && pendingSteering.isEmpty {
            let fastStart = ContinuousClock.now
            if let fastAction = FastCommandRouter.match(
                goal: goal,
                interactionMode: interactionMode,
                appExists: appExistsProvider
            ) {
            let fastContext: WindowContextSnapshot = Self.requiresLiveWindowContextOnFastPath(fastAction)
                ? contextProvider(ScreenCaptureKitDriver.currentPrimaryGeometry()).windowContext
                : WindowContextSnapshot()
            let fastReport = SafetyGate.reportingAction(fastAction, context: fastContext)
            eventContinuation.yield(.planned(step: 1, action: fastReport, thought: "Fast-path local command routing (0ms VLM overhead)"))
            let safetyStart = ContinuousClock.now
            let risk = SafetyGate.classifyRisk(action: fastAction, context: fastContext, resolvedTargetLabel: nil)
            let verdict = SafetyGate.evaluate(
                action: fastAction,
                context: fastContext,
                interactionMode: interactionMode,
                reviewMode: reviewMode,
                resolvedTargetLabel: nil,
                sessionApprovedElevated: sessionApprovedElevated,
                allowDestructiveInNeverMode: config.allowDestructiveInNeverMode
            )
            let fastSafetyMs = safetyStart.elapsedMilliseconds

            switch verdict {
            case let .block(reason):
                let duration = elapsedMs(since: fastStart)
                await auditLogger.append(sessionID: sessionID, step: 1, action: fastReport.summary, risk: risk, verdict: "blocked", durationMs: duration, note: reason)
                transcript.append(TranscriptStep(step: 1, actionSummary: fastReport.summary, risk: risk.rawValue, verdict: "blocked", frameChanged: false, latencyMs: duration))
                transcript.appendTrace(LatencyTrace(
                    step: 1,
                    firstActionMs: fastStart.elapsedMilliseconds,
                    safetyMs: fastSafetyMs,
                    totalStepMs: fastStart.elapsedMilliseconds,
                    usedFastPath: true,
                    modelUsed: "fast-path"
                ))
                eventContinuation.yield(.stopped(reason: reason))
                return .failure(AgentSessionError.blocked(reason))

            case let .dryRunPreview(reason):
                let duration = elapsedMs(since: fastStart)
                await auditLogger.append(sessionID: sessionID, step: 1, action: fastReport.summary, risk: risk, verdict: "dry_run", durationMs: duration, note: "fast-path: \(reason)")
                transcript.append(TranscriptStep(step: 1, actionSummary: fastReport.summary, risk: risk.rawValue, verdict: "dry_run", frameChanged: false, latencyMs: duration))
                transcript.appendTrace(LatencyTrace(
                    step: 1,
                    firstActionMs: fastStart.elapsedMilliseconds,
                    safetyMs: fastSafetyMs,
                    totalStepMs: fastStart.elapsedMilliseconds,
                    usedFastPath: true,
                    modelUsed: "fast-path"
                ))
                eventContinuation.yield(.dryRunPreview(step: 1, action: fastReport, logicalX: nil, logicalY: nil, reason: reason))
                let summary = "Dry run previewed (fast-path): \(fastReport.summary). No live actions were executed."
                eventContinuation.yield(.stepCompleted(step: 1, summary: "[Dry Run] \(fastReport.summary)", frameChanged: false, durationMs: duration))
                eventContinuation.yield(.completed(summary: summary))
                usedFastPathOnly = true
                return .success(summary)

            case let .confirm(reason):
                eventContinuation.yield(.awaitingConfirmation(step: 1, action: fastReport, reason: reason))
                let choice = await reviewAction(reason, autoDeny: autoDenyConfirmations)
                if case .deny = choice {
                    let duration = elapsedMs(since: fastStart)
                    await auditLogger.append(sessionID: sessionID, step: 1, action: fastReport.summary, risk: risk, verdict: "denied", durationMs: duration, note: "fast-path")
                    transcript.append(TranscriptStep(step: 1, actionSummary: fastReport.summary, risk: risk.rawValue, verdict: "denied", frameChanged: false, latencyMs: duration))
                    transcript.appendTrace(LatencyTrace(
                        step: 1,
                        firstActionMs: fastStart.elapsedMilliseconds,
                        safetyMs: fastSafetyMs,
                        totalStepMs: fastStart.elapsedMilliseconds,
                        usedFastPath: true,
                        modelUsed: "fast-path"
                    ))
                    eventContinuation.yield(.stopped(reason: "Action denied by user."))
                    return .failure(AgentSessionError.stopped("Action denied by user."))
                }
                if case .allowSession = choice {
                    sessionApprovedElevated = true
                }
                fallthrough

            case .allow:
                eventContinuation.yield(.executing(step: 1, action: fastReport))
                do {
                    let dispatchStart = ContinuousClock.now
                    _ = try await executeResolvedAction(
                        action: fastAction,
                        resolution: ResolvedTargets(primaryPoint: nil, secondaryPoint: nil, boxRect: nil, resolvedLabel: nil),
                        step: 1, expected: fastContext, observedHit: nil
                    )
                    let fastDispatchMs = dispatchStart.elapsedMilliseconds
                    let fastFirstActionMs = fastStart.elapsedMilliseconds
                    let duration = elapsedMs(since: fastStart)
                    await auditLogger.append(sessionID: sessionID, step: 1, action: fastReport.summary, risk: risk, verdict: "executed", durationMs: duration, note: "fast-path")
                    transcript.append(TranscriptStep(step: 1, actionSummary: fastReport.summary, risk: risk.rawValue, verdict: "executed", frameChanged: true, latencyMs: duration))
                    transcript.appendTrace(LatencyTrace(
                        step: 1,
                        firstActionMs: fastFirstActionMs,
                        safetyMs: fastSafetyMs,
                        dispatchMs: fastDispatchMs,
                        totalStepMs: max(fastFirstActionMs, fastStart.elapsedMilliseconds),
                        usedFastPath: true,
                        modelUsed: "fast-path"
                    ))
                    completedExplicitly = true
                    usedFastPathOnly = true
                    let summary = "Fast-path: \(fastReport.summary)"
                    eventContinuation.yield(.stepCompleted(step: 1, summary: summary, frameChanged: true, durationMs: duration))
                    eventContinuation.yield(.completed(summary: summary))
                    return .success(summary)
                } catch is CancellationError {
                    return .failure(AgentSessionError.stopped(stopReason ?? "Stopped by user."))
                } catch {
                    let duration = elapsedMs(since: fastStart)
                    transcript.append(TranscriptStep(step: 1, actionSummary: "\(fastReport.summary) [error: \(error.localizedDescription)]", risk: risk.rawValue, verdict: "failed", frameChanged: false, latencyMs: duration))
                    eventContinuation.yield(.failed(error: error.localizedDescription))
                    return .failure(error)
                }
            }
            }
        }
        return nil
    }

    /// Action stage: drains the queued/streamed actions of one planner turn through
    /// resolution, safety review, pre-flight stability checks and dispatch.
    func executeTurnActions(
        observed: StepObservation,
        loop: inout SessionLoopState,
        tick: inout StepTick,
        initialCommandStream: AsyncThrowingStream<PlannerStreamEvent, Error>.Iterator?,
        transcript: inout SessionTranscript,
        autoDenyConfirmations: Bool
    ) async -> StepSignal {
        var commandStream = initialCommandStream
        let step = observed.step
        let stepStart = observed.stepStart
        let frame = observed.frame
        let turnBaselineEpoch = observed.turnBaselineEpoch
        let axSnapshot = observed.axSnapshot
        let frameChangedSincePreviousCapture = observed.frameChangedSincePreviousCapture
        turnLoop: while true {
            let action: DesktopAction
            if tick.actionIndex + 1 < tick.queuedActions.count {
                action = tick.queuedActions[tick.actionIndex + 1]
            } else if var stream = commandStream {
                do {
                    let streamed = try await nextStreamedAction(&stream, meta: &tick.streamMeta)
                    commandStream = stream
                    guard let streamed else { break }
                    action = streamed
                } catch let sessionError as AgentSessionError {
                    if case let .incompleteResponse(reason) = sessionError,
                       reason.lowercased() == "length" || reason.lowercased() == "max_tokens" {
                        history.append("Step \(step): Command stream truncated after \(tick.actionIndex + 1) action(s). Verify the screen before continuing.")
                        break
                    }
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
                        break
                    }
                    return .finish(.failure(AgentSessionError.stopped("Stopped by user.")))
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
                        break
                    }
                    if (error as? URLError)?.code == .cancelled {
                        return .finish(.failure(AgentSessionError.stopped("Stopped by user.")))
                    }
                    // Executed actions cannot be replayed; re-observe on the next step instead.
                    history.append("Step \(step): Command stream interrupted after \(tick.actionIndex + 1) action(s). Verify the screen before continuing.")
                    eventContinuation.yield(.fallbackActivated(
                        from: "\(config.model) (streaming)",
                        to: config.model,
                        reason: error.localizedDescription
                    ))
                    break
                }
            } else {
                break
            }
            tick.actionIndex += 1

            switch action {
            case .holdMouse:
                if tick.strokesInTurn >= 16 {
                    history.append("Step \(step): Completed 16 drawing strokes this turn; observing canvas before continuing.")
                    await inputDriver.releaseAllHeld()
                    tick.isMouseHeldInTurn = false
                    break turnLoop
                }
                tick.strokesInTurn += 1
                tick.movesInCurrentStroke = 0
                tick.isMouseHeldInTurn = true
            case .drag, .drawPath, .drawArc:
                if tick.strokesInTurn >= 16 {
                    history.append("Step \(step): Completed 16 drawing strokes this turn; observing canvas before continuing.")
                    if tick.isMouseHeldInTurn {
                        await inputDriver.releaseAllHeld()
                        tick.isMouseHeldInTurn = false
                    }
                    break turnLoop
                }
                tick.strokesInTurn += 1
            case .move:
                if tick.isMouseHeldInTurn {
                    if tick.movesInCurrentStroke >= 40 {
                        history.append("Step \(step): Reached 40-point stroke limit; releasing mouse and observing canvas.")
                        await inputDriver.releaseAllHeld()
                        tick.isMouseHeldInTurn = false
                        break turnLoop
                    }
                    tick.movesInCurrentStroke += 1
                }
            case .releaseMouse:
                tick.isMouseHeldInTurn = false
                tick.movesInCurrentStroke = 0
            default:
                break
            }

            await waitIfPaused()
            if let reason = stopReason {
                return .finish(.failure(AgentSessionError.stopped(reason)))
            }
            if Task.isCancelled {
                return .finish(.failure(AgentSessionError.stopped(stopReason ?? "Stopped by user.")))
            }
            if interruptionEpoch != tick.planEpoch {
                history.append("Step \(step): User steered or paused before this action — discarded the remaining stale actions and will observe the screen again.")
                break
            }
            // Coordinates streamed after an app switch were chosen on the previous app's screen.
            let hasCommandStream = commandStream != nil
            if hasCommandStream && tick.openedAppInTurn && action.isMutating {
                history.append("Step \(step): Deferred \(action.toolName) until the newly opened window is visible.")
                break
            }
            if tick.actionIndex > 0, tick.sentInputInTurn, action.isMutating, !tick.isMouseHeldInTurn,
               let mutation = await capturer.latestNormalizedDifference(fromEpoch: turnBaselineEpoch),
               mutation.changedTileFraction >= 0.375,
               mutation.delta >= 0.08 {
                let changedTiles = Int((mutation.changedTileFraction * 16.0).rounded())
                history.append("Step \(step): Screen layout mutated mid-batch (\(changedTiles)/16 tiles changed) — stopped remaining queued action(s) to re-observe safely.")
                break turnLoop
            }
            if reviewMode == .dryRun && tick.previewedMutatingInTurn {
                switch action {
                case .wait, .inspect:
                    continue
                default:
                    break
                }
            }
            let actionSteering = tick.actionIndex == 0 ? tick.steeringNow : []
            var safetyContext = axSnapshot.windowContext
            if Self.requiresLiveWindowContextOnFastPath(action) {
                let live = contextProvider(frame.geometry).windowContext
                if live.isSecureTextFieldFocused || live.focusedRole == "AXSecureTextField"
                    || (!live.frontmostBundleID.isEmpty && !safetyContext.isSecureTextFieldFocused
                        && safetyContext.focusedRole != "AXSecureTextField") {
                    safetyContext = live
                }
            }
            let report = SafetyGate.reportingAction(action, context: safetyContext)
            if report != action { tick.containsSecureInput = true }
            eventContinuation.yield(.planned(step: step, action: report, thought: tick.containsSecureInput ? "" : tick.turnThought))

            if case let .done(summary) = action {
                completedExplicitly = true
                let rawEffectiveSummary: String
                if reviewMode == .dryRun && !loop.dryRunPreviewedSummaries.isEmpty {
                    let lower = summary.lowercased()
                    if lower.contains("dry run") || lower.contains("dry-run") {
                        rawEffectiveSummary = summary
                    } else {
                        rawEffectiveSummary = "Dry run previewed: \(loop.dryRunPreviewedSummaries.joined(separator: " → ")). No live actions were executed."
                    }
                } else {
                    rawEffectiveSummary = summary
                }
                let effectiveSummary = SessionTranscript.sanitize(rawEffectiveSummary)
                let traceTotalMs = stepStart.elapsedMilliseconds
                let duration = elapsedMs(since: stepStart)
                await auditLogger.append(
                    sessionID: sessionID,
                    step: step,
                    action: effectiveSummary,
                    risk: .low,
                    verdict: "done",
                    durationMs: duration
                )
                transcript.append(TranscriptStep(
                    step: step,
                    actionSummary: effectiveSummary,
                    risk: RiskLevel.low.rawValue,
                    verdict: "done",
                    frameChanged: frameChangedSincePreviousCapture,
                    latencyMs: duration,
                    steeringDirectives: actionSteering
                ))
                eventContinuation.yield(.completed(summary: effectiveSummary))
                if var stream = commandStream, !tick.streamMeta.completed {
                    await drainStreamMeta(&stream, meta: &tick.streamMeta)
                    commandStream = nil
                }
                recordStepTrace(observed: observed, tick: tick, transcript: &transcript, settledChangeMs: 0, totalStepMs: traceTotalMs)
                return .finish(.success(effectiveSummary))
            }

            if case let .askUser(question) = action {
                let traceTotalMs = stepStart.elapsedMilliseconds
                let duration = elapsedMs(since: stepStart)
                await auditLogger.append(
                    sessionID: sessionID,
                    step: step,
                    action: action.summary,
                    risk: .low,
                    verdict: "ask_user",
                    durationMs: duration
                )
                transcript.append(TranscriptStep(
                    step: step,
                    actionSummary: action.summary,
                    risk: RiskLevel.low.rawValue,
                    verdict: "ask_user",
                    frameChanged: frameChangedSincePreviousCapture,
                    latencyMs: duration,
                    steeringDirectives: actionSteering
                ))
                eventContinuation.yield(.askedUser(question: question))
                if var stream = commandStream, !tick.streamMeta.completed {
                    await drainStreamMeta(&stream, meta: &tick.streamMeta)
                    commandStream = nil
                }
                recordStepTrace(observed: observed, tick: tick, transcript: &transcript, settledChangeMs: 0, totalStepMs: traceTotalMs)
                return .finish(.success(question))
            }

            // Resolve target coordinates/labels before safety evaluation & execution.
            let resolution: ResolvedTargets
            do {
                resolution = try await resolveActionTargets(
                    action: action,
                    frame: frame,
                    axElements: axSnapshot.elements
                )
            } catch {
                transcript.append(TranscriptStep(
                    step: step,
                    actionSummary: "\(report.summary) [error: \(error.localizedDescription)]",
                    risk: RiskLevel.low.rawValue,
                    verdict: "failed",
                    frameChanged: frameChangedSincePreviousCapture,
                    latencyMs: elapsedMs(since: stepStart),
                    steeringDirectives: actionSteering
                ))
                eventContinuation.yield(.failed(error: error.localizedDescription))
                return .finish(.failure(error))
            }

            await waitIfPaused()
            if let reason = stopReason {
                return .finish(.failure(AgentSessionError.stopped(reason)))
            }
            if Task.isCancelled {
                return .finish(.failure(AgentSessionError.stopped(stopReason ?? "Stopped by user.")))
            }
            if interruptionEpoch != tick.planEpoch {
                history.append("Step \(step): User steered or paused while the target was being resolved — discarded the stale action.")
                break
            }

            let logicalX = resolution.primaryPoint.map { Double($0.x) }
            let logicalY = resolution.primaryPoint.map { Double($0.y) }
            if let logicalX, let logicalY {
                eventContinuation.yield(.resolvedTarget(
                    step: step,
                    logicalX: logicalX,
                    logicalY: logicalY,
                    label: resolution.resolvedLabel ?? report.summary
                ))
            }

            // An earlier click in this turn may have moved focus into a password field.
            let safetyStart = ContinuousClock.now
            var observedHit: String?
            var effectiveTargetLabel = resolution.resolvedLabel
            switch action {
            case .click, .doubleClick, .tripleClick, .rightClick:
                if let pt = resolution.primaryPoint {
                    observedHit = closeButtonInspector(pt)
                    if let hit = observedHit,
                       SafetyGate.classifyRisk(action: action, context: safetyContext, resolvedTargetLabel: hit) == .destructive {
                        effectiveTargetLabel = hit
                    }
                }
            default:
                break
            }
            let safeSummary = SessionTranscript.sanitize(report.summary)
            var risk = SafetyGate.classifyRisk(
                action: action,
                context: safetyContext,
                resolvedTargetLabel: effectiveTargetLabel
            )
            var verdict = SafetyGate.evaluate(
                action: action,
                context: safetyContext,
                interactionMode: interactionMode,
                reviewMode: reviewMode,
                resolvedTargetLabel: effectiveTargetLabel,
                sessionApprovedElevated: sessionApprovedElevated,
                allowDestructiveInNeverMode: config.allowDestructiveInNeverMode
            )
            if tick.decision2FlaggedDestructive && action.isMutating {
                risk = .destructive
                if case .allow = verdict,
                   interactionMode != .guide,
                   reviewMode != .dryRun,
                   !(reviewMode == .never && config.allowDestructiveInNeverMode) {
                    verdict = .confirm(reason: "Decision 2 flagged this action as destructive or external: \(safeSummary)")
                }
            }
            tick.stepSafetyMs += safetyStart.elapsedMilliseconds

            switch verdict {
            case let .block(reason):
                let duration = elapsedMs(since: stepStart)
                await auditLogger.append(
                    sessionID: sessionID,
                    step: step,
                    action: safeSummary,
                    risk: risk,
                    verdict: "blocked",
                    durationMs: duration,
                    note: reason
                )
                transcript.append(TranscriptStep(
                    step: step,
                    actionSummary: safeSummary,
                    risk: risk.rawValue,
                    verdict: "blocked",
                    logicalX: logicalX,
                    logicalY: logicalY,
                    frameChanged: frameChangedSincePreviousCapture,
                    latencyMs: duration,
                    steeringDirectives: actionSteering
                ))
                eventContinuation.yield(.stopped(reason: reason))
                return .finish(.failure(AgentSessionError.blocked(reason)))

            case let .dryRunPreview(reason):
                if reviewMode == .dryRun, actionSteering.isEmpty, let prev = loop.lastDryRunAction, prev == action {
                    let summary = "Dry run previewed: \(loop.dryRunPreviewedSummaries.joined(separator: " → ")). No live actions were executed."
                    eventContinuation.yield(.completed(summary: summary))
                    recordStepTrace(observed: observed, tick: tick, transcript: &transcript, settledChangeMs: 0, totalStepMs: stepStart.elapsedMilliseconds)
                    return .finish(.success(summary))
                }
                if interactionMode == .guide && reviewMode != .dryRun {
                    tick.refusedOrBlockedActionsInStep += 1
                } else if reviewMode == .dryRun {
                    tick.executedEffectiveActionInStep = true
                    tick.previewedMutatingInTurn = true
                }
                let duration = elapsedMs(since: stepStart)
                await auditLogger.append(
                    sessionID: sessionID,
                    step: step,
                    action: safeSummary,
                    risk: risk,
                    verdict: "dry_run",
                    durationMs: duration,
                    note: reason
                )
                transcript.append(TranscriptStep(
                    step: step,
                    actionSummary: safeSummary,
                    risk: risk.rawValue,
                    verdict: "dry_run",
                    logicalX: logicalX,
                    logicalY: logicalY,
                    frameChanged: false,
                    latencyMs: duration,
                    steeringDirectives: actionSteering
                ))
                eventContinuation.yield(.dryRunPreview(
                    step: step,
                    action: report,
                    logicalX: logicalX,
                    logicalY: logicalY,
                    reason: reason
                ))
                loop.lastDryRunAction = action
                loop.dryRunPreviewedSummaries.append(safeSummary)
                history.append("Step \(step): [DRY RUN] \(safeSummary)")
                eventContinuation.yield(.stepCompleted(step: step, summary: "[Dry Run] \(safeSummary)", frameChanged: false, durationMs: duration))
                loop.previousFrame = frame
                continue

            case let .confirm(reason):
                eventContinuation.yield(.awaitingConfirmation(
                    step: step,
                    action: report,
                    reason: reason,
                    logicalX: logicalX,
                    logicalY: logicalY
                ))
                let choice = await reviewAction(reason, autoDeny: autoDenyConfirmations)
                switch choice {
                case .deny:
                    let duration = elapsedMs(since: stepStart)
                    await auditLogger.append(
                        sessionID: sessionID,
                        step: step,
                        action: safeSummary,
                        risk: risk,
                        verdict: "denied",
                        durationMs: duration
                    )
                    transcript.append(TranscriptStep(
                        step: step,
                        actionSummary: safeSummary,
                        risk: risk.rawValue,
                        verdict: "denied",
                        logicalX: logicalX,
                        logicalY: logicalY,
                        frameChanged: false,
                        latencyMs: duration,
                        steeringDirectives: actionSteering
                    ))
                    eventContinuation.yield(.stopped(reason: "Action denied by user."))
                    return .finish(.failure(AgentSessionError.stopped("Action denied by user.")))
                case .allowSession:
                    sessionApprovedElevated = true
                case .allowOnce:
                    break
                }

            case .allow:
                break
            }

            await waitIfPaused()
            if let reason = stopReason {
                return .finish(.failure(AgentSessionError.stopped(reason)))
            }
            if Task.isCancelled {
                return .finish(.failure(AgentSessionError.stopped(stopReason ?? "Stopped by user.")))
            }
            if interruptionEpoch != tick.planEpoch {
                history.append("Step \(step): User steered or paused after confirming — discarded the stale action before execution.")
                break
            }

            // Hover-safe pre-flight stability check BEFORE moving pointer.
            if action.isMutating {
                let liveSnapshot = observeAXSnapshot(geometry: frame.geometry)
                if case let .appChanged(fromApp, toApp) = SafetyGate.checkPreFlightStability(
                    expected: axSnapshot.windowContext,
                    current: liveSnapshot.windowContext
                ) {
                    let reason = "Active app switched from \(fromApp) to \(toApp) before acting; paused for safety."
                    await pause(reason: reason)
                    await waitIfPaused()
                    if let stopped = stopReason {
                        return .finish(.failure(AgentSessionError.stopped(stopped)))
                    }
                    if interruptionEpoch != tick.planEpoch {
                        history.append("Step \(step): The active app changed before acting — after resuming, re-observing the screen before planning again.")
                        break
                    }
                }
            }

            eventContinuation.yield(.executing(step: step, action: report))
            var skippedRedundantExecution = false
            var blockedZoomReason: String?
            do {
                if case let .openApp(requestedName) = action,
                   Self.isAppAlreadyFrontmost(requested: requestedName, context: axSnapshot.windowContext) {
                    skippedRedundantExecution = true
                    tick.nonZoomActionExecuted = true
                    let frontName = axSnapshot.windowContext.frontmostAppName.isEmpty
                        ? requestedName
                        : axSnapshot.windowContext.frontmostAppName
                    loop.pendingOverrideHint = PlannerPrompt.alreadyFrontmostHint(appName: frontName)
                    history.append("Step \(step): Skipped open_app(\(requestedName)) because \(frontName) is already frontmost.")
                } else if case let .annotate(_, style, label, _, _, _, _, _, _) = action,
                          let pt = resolution.primaryPoint,
                          Self.isDuplicateAnnotation(style: style, label: label, point: pt, active: loop.activeAnnotations) {
                    skippedRedundantExecution = true
                    tick.nonZoomActionExecuted = true
                    tick.drewAnnotation = true
                    loop.consecutiveAnnotationSteps = max(loop.consecutiveAnnotationSteps, 2)
                    history.append("Step \(step): Annotation \"\(label)\" already visible on screen — call done now.")
                } else if case let .zoomInspect(box, reason) = action {
                    let duplicate = tick.requestedZoom
                    tick.requestedZoom = true
                    if Self.isDegenerateFullScreenZoom(box: box, frame: frame) {
                        skippedRedundantExecution = true
                        tick.blockedZoomInStep = true
                        tick.refusedOrBlockedActionsInStep += 1
                        blockedZoomReason = "full-screen or oversized crop [\(Int(box.xmin)),\(Int(box.ymin)),\(Int(box.xmax)),\(Int(box.ymax))] rejected."
                        history.append("Step \(step): Rejected oversized zoom [\(Int(box.xmin)),\(Int(box.ymin)),\(Int(box.xmax)),\(Int(box.ymax))]. Act directly on the calibrated frame.")
                    } else if loop.consecutiveZoomCount >= 2 || loop.totalZoomCount >= 4 || duplicate {
                        skippedRedundantExecution = true
                        tick.blockedZoomInStep = true
                        tick.refusedOrBlockedActionsInStep += 1
                        blockedZoomReason = "Zoom limit reached (\(loop.totalZoomCount) used)."
                        history.append("Step \(step): Zoom limit reached. Do NOT call zoom_inspect again.")
                    } else {
                        let crop = frame.cgImage.flatMap {
                            CoordinateGridOverlay.cropAndCalibrate(from: $0, box: box, geometry: frame.geometry)
                        }
                        loop.pendingZoomCrop = crop
                        loop.totalZoomCount += 1
                        tick.allowedZoomInStep = true
                        tick.executedEffectiveActionInStep = true
                        history.append("Step \(step): \(reason) — \(crop?.cropSummary ?? "Crop unavailable")")
                    }
                } else {
                    tick.nonZoomActionExecuted = true
                    tick.executedEffectiveActionInStep = true
                    if tick.preOpenAppBaseline == nil {
                        switch action {
                        case .openApp, .openURL:
                            if let beforeCG = frame.cgImage {
                                tick.preOpenAppBaseline = (FrameLumaFingerprint.compute(from: beforeCG), turnBaselineEpoch)
                            } else {
                                tick.preOpenAppBaseline = await capturer.latestLumaFingerprint()
                            }
                        default:
                            break
                        }
                    }
                    let execStart = ContinuousClock.now
                    let emittedAnnotation = try await executeResolvedAction(action: action, resolution: resolution, step: step, expected: safetyContext, observedHit: observedHit)
                    tick.stepDispatchMs += execStart.elapsedMilliseconds
                    if let emittedAnnotation {
                        loop.activeAnnotations.append(emittedAnnotation)
                    }
                    switch action {
                    case .clearAnnotations:
                        loop.activeAnnotations.removeAll()
                    case let .eraseAnnotation(targetID):
                        loop.activeAnnotations.removeAll { $0.annotationID == targetID || $0.id == targetID }
                    case .annotate:
                        tick.drewAnnotation = true
                    case .typeText:
                        tick.typedTextInStep = true
                    default:
                        break
                    }
                }
            } catch is CancellationError {
                if let reason = stopReason {
                    return .finish(.failure(AgentSessionError.stopped(reason)))
                }
                if Task.isCancelled {
                    return .finish(.failure(AgentSessionError.stopped("Stopped by user.")))
                }
                if isPaused || interruptionEpoch != tick.planEpoch {
                    await waitIfPaused()
                    if let reason = stopReason {
                        return .finish(.failure(AgentSessionError.stopped(reason)))
                    }
                    if Task.isCancelled {
                        return .finish(.failure(AgentSessionError.stopped("Stopped by user.")))
                    }
                    switch action {
                    case .click, .doubleClick, .tripleClick, .rightClick, .typeText, .paste:
                        let reason = "Input was interrupted and may have partially completed. Check the target before retrying."
                        eventContinuation.yield(.failed(error: reason))
                        return .finish(.failure(AgentSessionError.stopped(reason)))
                    default: break
                    }
                    history.append("Step \(step): Interrupted in-flight input action on pause/steer — re-observing.")
                    break
                }
                return .finish(.failure(AgentSessionError.stopped(stopReason ?? "Stopped by user.")))
            } catch {
                if Task.isCancelled || (error as? URLError)?.code == .cancelled {
                    return .finish(.failure(AgentSessionError.stopped(stopReason ?? "Stopped by user.")))
                }
                transcript.append(TranscriptStep(
                    step: step,
                    actionSummary: "\(safeSummary) [error: \(error.localizedDescription)]",
                    risk: risk.rawValue,
                    verdict: "failed",
                    logicalX: logicalX,
                    logicalY: logicalY,
                    frameChanged: false,
                    latencyMs: elapsedMs(since: stepStart),
                    steeringDirectives: actionSteering
                ))
                eventContinuation.yield(.failed(error: error.localizedDescription))
                return .finish(.failure(error))
            }

            if action.isMutating && !skippedRedundantExecution {
                await capturer.invalidateCachedFrame()
                let streamEpoch = await capturer.currentFrameEpoch()
                if streamEpoch > tick.postMutatingEpoch {
                    tick.postMutatingEpoch = streamEpoch
                }
            }

            let duration = elapsedMs(since: stepStart)
            let stepVerdict: String = {
                if skippedRedundantExecution {
                    return (blockedZoomReason != nil) ? "rejected" : "skipped"
                }
                return "executed"
            }()
            let transcriptSummary = (skippedRedundantExecution && blockedZoomReason == nil)
                ? "skipped: \(safeSummary)"
                : safeSummary
            await auditLogger.append(
                sessionID: sessionID,
                step: step,
                action: transcriptSummary,
                risk: risk,
                verdict: stepVerdict,
                durationMs: duration
            )
            if let blockedZoomReason {
                loop.pendingOverrideHint = PlannerPrompt.zoomBlockedHint(reason: blockedZoomReason)
            } else if !skippedRedundantExecution {
                let isSensitive = safetyContext.isSecureTextFieldFocused || safetyContext.focusedRole == "AXSecureTextField"
                let cleanLabel = resolution.resolvedLabel?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !isSensitive,
                   !cleanLabel.isEmpty,
                   !safeSummary.localizedCaseInsensitiveContains(cleanLabel) {
                    history.append("Step \(step): \(safeSummary) [\(cleanLabel)]")
                } else {
                    history.append("Step \(step): \(safeSummary)")
                }
            }

            if action.isMutating && !skippedRedundantExecution {
                tick.sentInputInTurn = true
                switch action {
                case .openApp, .openURL:
                    tick.openedAppInTurn = true
                    tick.nonMoveMutatingInStep = true
                case .move:
                    break
                default:
                    tick.nonMoveMutatingInStep = true
                }
                loop.lastExecutedMutatingAction = ExecutedMutatingRecord(
                    action: report,
                    resolvedPoint: resolution.primaryPoint
                )
                if let pt = resolution.primaryPoint,
                   !axSnapshot.windowContext.frontmostBundleID.isEmpty,
                   let label = resolution.resolvedLabel ?? action.primaryTarget?.queryText {
                    let normX = ((Double(pt.x) - frame.geometry.logicalOriginX) / max(1.0, frame.geometry.logicalWidth)) * 1000.0
                    let normY = ((Double(pt.y) - frame.geometry.logicalOriginY) / max(1.0, frame.geometry.logicalHeight)) * 1000.0
                    let strategy: String
                    switch action.primaryTarget {
                    case .elementID: strategy = "element_id"
                    case .query: strategy = "query"
                    default: strategy = "point"
                    }
                    loop.pendingAnchor = (
                        bundleID: axSnapshot.windowContext.frontmostBundleID,
                        label: label,
                        normX: normX,
                        normY: normY,
                        strategy: strategy
                    )
                }
            }

            let changed = frameChangedSincePreviousCapture
            transcript.append(TranscriptStep(
                step: step,
                actionSummary: transcriptSummary,
                risk: risk.rawValue,
                verdict: stepVerdict,
                logicalX: logicalX,
                logicalY: logicalY,
                frameChanged: changed,
                latencyMs: duration,
                steeringDirectives: actionSteering
            ))
            eventContinuation.yield(.stepCompleted(
                step: step,
                summary: transcriptSummary,
                frameChanged: changed,
                durationMs: duration
            ))
        }

        if tick.isContextualFastPath, !tick.planInvalidated,
           let localStep = transcript.steps.last, localStep.step == step,
           ["executed", "dry_run"].contains(localStep.verdict) {
            completedExplicitly = true
            recordStepTrace(observed: observed, tick: tick, transcript: &transcript, settledChangeMs: 0, totalStepMs: stepStart.elapsedMilliseconds, usedFastPathOverride: true)
            let summary = loop.dryRunPreviewedSummaries.isEmpty
                ? "Fast-path: \(localStep.actionSummary)"
                : "Dry run previewed (fast-path): \(loop.dryRunPreviewedSummaries.joined(separator: " → ")). No live actions were executed."
            eventContinuation.yield(.completed(summary: summary))
            return .finish(.success(summary))
        }
        return .proceed
    }

    static func requiresLiveWindowContextOnFastPath(_ action: DesktopAction) -> Bool {
        switch action {
        case .typeText, .paste:
            return true
        case let .hotkey(keys):
            let lowered = Set(keys.map { $0.lowercased() })
            let hasCmd = lowered.contains("cmd") || lowered.contains("command")
            return SafetyGate.isTerminalSubmission(keys) || (hasCmd && (lowered.contains("backspace") || lowered.contains("delete")))
        default:
            return false
        }
    }

    struct ResolvedTargets {
        let primaryPoint: CGPoint?
        let secondaryPoint: CGPoint?
        let boxRect: ResolvedRect?
        let resolvedLabel: String?
        var points: [[Double]]? = nil
    }

    func resolveActionTargets(
        action: DesktopAction,
        frame: CapturedFrame,
        axElements: [UIElementSummary]
    ) async throws -> ResolvedTargets {
        switch action {
        case let .click(target, _, _),
             let .doubleClick(target),
             let .tripleClick(target),
             let .rightClick(target),
             let .move(target):
            let res = try await resolveSingleTarget(target, frame: frame, axElements: axElements)
            return ResolvedTargets(primaryPoint: res.point, secondaryPoint: nil, boxRect: res.rect, resolvedLabel: res.label)

        case let .annotate(target, _, _, _, toTarget, _, _, points, _):
            let res = try await resolveSingleTarget(target, frame: frame, axElements: axElements)
            var end: CGPoint?
            if let toTarget {
                end = try await resolveSingleTarget(toTarget, frame: frame, axElements: axElements).point
            }
            let path = try points?.map { spec in
                let point = try CoordinateNormalizer.resolve(point: spec, geometry: frame.geometry)
                return [point.logicalX, point.logicalY]
            }
            return ResolvedTargets(primaryPoint: res.point, secondaryPoint: end, boxRect: res.rect,
                                   resolvedLabel: res.label, points: path)

        case let .drag(from, to):
            let resFrom = try await resolveSingleTarget(from, frame: frame, axElements: axElements)
            let resTo = try await resolveSingleTarget(to, frame: frame, axElements: axElements)
            return ResolvedTargets(primaryPoint: resFrom.point, secondaryPoint: resTo.point, boxRect: nil, resolvedLabel: resFrom.label)

        case let .drawPath(points):
            let resolved = try points.map { spec in
                let pt = try CoordinateNormalizer.resolve(point: spec, geometry: frame.geometry)
                return [pt.logicalX, pt.logicalY]
            }
            let firstPt = resolved.first.map { CGPoint(x: $0[0], y: $0[1]) }
            return ResolvedTargets(primaryPoint: firstPt, secondaryPoint: nil, boxRect: nil, resolvedLabel: nil, points: resolved)

        case let .drawArc(center, radius, startDeg, endDeg):
            let cPt = try CoordinateNormalizer.resolve(point: center, geometry: frame.geometry)
            let minDim = min(frame.geometry.logicalWidth, frame.geometry.logicalHeight)
            let rPt = max(2.0, (radius / 1000.0) * minDim)
            let rawSpan = endDeg - startDeg
            let isFullCircle = abs(rawSpan) >= 359.5
            let effectiveSpan = isFullCircle ? (rawSpan >= 0 ? 364.0 : -364.0) : rawSpan
            let steps = isFullCircle
                ? max(20, min(36, Int((rPt * 0.45).rounded())))
                : max(12, min(32, Int((abs(effectiveSpan) / 8.0).rounded())))
            let minX = frame.geometry.logicalOriginX + 1.0
            let maxX = frame.geometry.logicalOriginX + max(2.0, frame.geometry.logicalWidth - 1.0)
            let minY = frame.geometry.logicalOriginY + 1.0
            let maxY = frame.geometry.logicalOriginY + max(2.0, frame.geometry.logicalHeight - 1.0)
            var sampled: [[Double]] = []
            sampled.reserveCapacity(steps + 1)
            for i in 0...steps {
                let t = Double(i) / Double(steps)
                let deg = startDeg + effectiveSpan * t
                let rad = deg * .pi / 180.0
                let x = min(maxX, max(minX, cPt.logicalX + rPt * cos(rad)))
                let y = min(maxY, max(minY, cPt.logicalY + rPt * sin(rad)))
                sampled.append([x, y])
            }
            let firstPt = sampled.first.map { CGPoint(x: $0[0], y: $0[1]) }
            return ResolvedTargets(primaryPoint: firstPt, secondaryPoint: nil, boxRect: nil, resolvedLabel: nil, points: sampled)

        case let .confirmPause(target, _):
            if let target {
                let res = try await resolveSingleTarget(target, frame: frame, axElements: axElements)
                return ResolvedTargets(primaryPoint: res.point, secondaryPoint: nil, boxRect: res.rect, resolvedLabel: res.label)
            }
            return ResolvedTargets(primaryPoint: nil, secondaryPoint: nil, boxRect: nil, resolvedLabel: nil)

        case let .scroll(target, _, _):
            if let target {
                let res = try await resolveSingleTarget(target, frame: frame, axElements: axElements)
                return ResolvedTargets(primaryPoint: res.point, secondaryPoint: nil, boxRect: res.rect, resolvedLabel: res.label)
            }
            return ResolvedTargets(primaryPoint: nil, secondaryPoint: nil, boxRect: nil, resolvedLabel: nil)

        default:
            return ResolvedTargets(primaryPoint: nil, secondaryPoint: nil, boxRect: nil, resolvedLabel: nil)
        }
    }

    func resolveSingleTarget(
        _ target: ActionTarget,
        frame: CapturedFrame,
        axElements: [UIElementSummary]
    ) async throws -> (point: CGPoint, rect: ResolvedRect?, label: String?) {
        switch target {
        case let .point(spec):
            let resolved = try CoordinateNormalizer.resolve(point: spec, geometry: frame.geometry)
            let nearestLabel = nearestElementLabel(x: resolved.logicalX, y: resolved.logicalY, in: axElements)
            return (CGPoint(x: resolved.logicalX, y: resolved.logicalY), nil, nearestLabel)

        case let .box(box):
            let rect = try CoordinateNormalizer.resolveBoxRect(box, geometry: frame.geometry)
            let nearestLabel = nearestElementLabel(x: rect.centerLogicalX, y: rect.centerLogicalY, in: axElements)
            return (CGPoint(x: rect.centerLogicalX, y: rect.centerLogicalY), rect, nearestLabel)

        case let .elementID(id):
            guard let el = AccessibilityInspector.resolveElementID(id, in: axElements) else {
                throw AgentSessionError.targetNotFound("Accessibility element #\(id) not found on screen.")
            }
            return (CGPoint(x: el.logicalCenterX, y: el.logicalCenterY), nil, el.bestLabel)

        case let .query(query):
            if let semanticAX = SemanticTargetResolver.resolveAX(query: query, in: axElements) {
                return (semanticAX.logicalPoint, nil, semanticAX.label)
            }
            if let el = AccessibilityInspector.resolveSemanticQuery(query, in: axElements) {
                return (CGPoint(x: el.logicalCenterX, y: el.logicalCenterY), nil, el.bestLabel)
            }
            if let cgImage = frame.cgImage {
                let ocrItems = try await ocrProvider(cgImage, frame.geometry)
                if let semanticOCR = SemanticTargetResolver.resolveOCR(query: query, in: ocrItems) {
                    return (semanticOCR.logicalPoint, nil, semanticOCR.label)
                }
                if let hit = VisionOCREngine.findBestMatch(query: query, in: ocrItems) {
                    return (CGPoint(x: hit.logicalCenterX, y: hit.logicalCenterY), nil, hit.text)
                }
                if let injected = localGrounderProvider,
                   let groundedPoint = await injected(query, cgImage, frame.geometry) {
                    return (groundedPoint, nil, query)
                }
                if localGrounderProvider == nil && config.enableLocalROIGrounder,
                   let grounded = await LocalROIGrounder.ground(
                       query: query,
                       in: cgImage,
                       geometry: frame.geometry,
                       model: config.localGrounderModel,
                       skipIfCold: true
                   ) {
                    return (grounded.logicalPoint, nil, query)
                }
            }
            throw AgentSessionError.targetNotFound("Could not find UI element or visible text matching \"\(query)\".")
        }
    }

    func nearestElementLabel(x: Double, y: Double, in elements: [UIElementSummary]) -> String? {
        elements.bestLabel(at: CGPoint(x: x, y: y))
    }

    static func isAppAlreadyFrontmost(requested: String, context: WindowContextSnapshot) -> Bool {
        let needle = requested.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return false }
        let frontName = context.frontmostAppName.lowercased()
        let frontBundle = context.frontmostBundleID.lowercased()
        if !frontName.isEmpty && (frontName == needle || frontName.contains(needle) || needle.contains(frontName)) {
            return true
        }
        if !frontBundle.isEmpty && (frontBundle == needle || frontBundle.contains(needle)) {
            return true
        }
        return false
    }

    static func isDuplicateAnnotation(
        style: AnnotationStyle,
        label: String,
        point: CGPoint,
        active: [ScreenAnnotation]
    ) -> Bool {
        let cleanLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
        return active.contains { existing in
            existing.style == style &&
                existing.label.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(cleanLabel) == .orderedSame &&
                hypot(existing.logicalX - Double(point.x), existing.logicalY - Double(point.y)) < 24.0
        }
    }

    @discardableResult
    func executeResolvedAction(
        action: DesktopAction, resolution: ResolvedTargets, step: Int,
        expected: WindowContextSnapshot, observedHit: String?
    ) async throws -> ScreenAnnotation? {
        let epoch = interruptionEpoch
        func runLockedInput(_ operation: @escaping @Sendable () async throws -> Void) async throws {
            guard epoch == interruptionEpoch, !isPaused, stopReason == nil else { throw CancellationError() }
            let checkLock = screenLockChecker
            let hitTest = closeButtonInspector
            let readContext = contextProvider
            let point = resolution.primaryPoint
            let dispatch: @Sendable () async throws -> Void = {
                try Task.checkCancellation()
                guard !checkLock() else {
                    throw AgentSessionError.stopped("macOS screen is locked — pausing desktop control.")
                }
                if Self.requiresLiveWindowContextOnFastPath(action) {
                    let current = readContext(ScreenCaptureKitDriver.currentPrimaryGeometry()).windowContext
                    guard SafetyGate.targetIsStable(action: action, expected: expected, current: current) else {
                        throw AgentSessionError.blocked("Focus changed before input.")
                    }
                }
                switch action {
                case .click, .doubleClick, .tripleClick, .rightClick:
                    guard point.flatMap(hitTest) == observedHit else {
                        throw AgentSessionError.blocked("Click target changed before input.")
                    }
                default: break
                }
                try Task.checkCancellation()
                try await operation()
            }
            let task = Task { [taskArbiter, laneID] in
                if let taskArbiter, let laneID {
                    try await taskArbiter.withInputLock(laneID: laneID, operation: dispatch)
                } else {
                    try await dispatch()
                }
            }
            activeInput = task
            defer { activeInput = nil }
            try await withTaskCancellationHandler {
                try await task.value
            } onCancel: { task.cancel() }
        }
        let driver = inputDriver
        switch action {
        case let .click(_, button, clicks):
            guard let pt = resolution.primaryPoint else { return nil }
            let tryBackgroundPress = config.reviewMode != .dryRun && config.preferBackgroundAXClicks && button == .left && clicks == 1
            let bgPress = backgroundPressProvider
            let resolvedLabel = resolution.resolvedLabel
            try await runLockedInput {
                if tryBackgroundPress && bgPress(pt, resolvedLabel) {
                    return
                }
                try await driver.click(at: pt, button: button, clicks: clicks)
            }
        case .doubleClick:
            guard let pt = resolution.primaryPoint else { return nil }
            try await runLockedInput {
                try await driver.click(at: pt, button: .left, clicks: 2)
            }
        case .tripleClick:
            guard let pt = resolution.primaryPoint else { return nil }
            try await runLockedInput {
                try await driver.click(at: pt, button: .left, clicks: 3)
            }
        case .rightClick:
            guard let pt = resolution.primaryPoint else { return nil }
            try await runLockedInput {
                try await driver.click(at: pt, button: .right, clicks: 1)
            }
        case .move:
            guard let pt = resolution.primaryPoint else { return nil }
            try await runLockedInput {
                try await driver.move(to: pt)
            }
        case .drag:
            guard let fromPt = resolution.primaryPoint, let toPt = resolution.secondaryPoint else { return nil }
            try await runLockedInput {
                try await driver.drag(from: fromPt, to: toPt)
            }
        case .drawPath, .drawArc:
            guard let pts = resolution.points, pts.count >= 2 else { return nil }
            let cgPoints = pts.map { CGPoint(x: $0[0], y: $0[1]) }
            try await runLockedInput {
                try await driver.drawPath(cgPoints)
            }
        case let .typeText(text, submit):
            if targetingNotificationCenter {
                throw AgentSessionError.stopped("Close Notification Center first with Escape before typing.")
            }
            let tryBackgroundType = config.reviewMode != .dryRun && config.preferBackgroundAXClicks && !submit
            let bgType = backgroundTypeProvider
            try await runLockedInput {
                if tryBackgroundType && bgType(text, submit) {
                    return
                }
                try await driver.typeText(text, submit: submit)
            }
        case let .hotkey(keys):
            if targetingNotificationCenter {
                let lowered = keys.map { $0.lowercased() }
                if lowered == ["escape"] || lowered == ["esc"] {
                    targetingNotificationCenter = false
                } else {
                    throw AgentSessionError.stopped("Close Notification Center first with Escape before sending shortcuts.")
                }
            }
            try await runLockedInput {
                try await driver.hotkey(keys)
            }
        case let .scroll(_, dx, dy):
            let pt = resolution.primaryPoint
            try await runLockedInput {
                try await driver.scroll(at: pt, deltaX: dx, deltaY: dy)
            }
        case let .openApp(name):
            if let taskArbiter, let laneID {
                try await taskArbiter.waitForAppAvailability(laneID: laneID, targetApp: name)
            }
            try Task.checkCancellation()
            if let reason = stopReason {
                throw AgentSessionError.stopped(reason)
            }
            try await runLockedInput {
                try await driver.openApp(name)
            }
        case let .openURL(url):
            try await runLockedInput {
                try await driver.openURL(url)
            }
        case let .spotlight(query):
            try await runLockedInput {
                try await driver.spotlight(query)
            }
        case let .paste(text):
            try await runLockedInput {
                try await driver.pasteText(text)
            }
        case .releaseAll:
            try await runLockedInput {
                await driver.releaseAllHeld()
            }
        case let .confirmPause(_, milliseconds):
            let pt = resolution.primaryPoint
            eventContinuation.yield(.confirmReview(
                step: step,
                logicalX: pt.map { Double($0.x) },
                logicalY: pt.map { Double($0.y) },
                milliseconds: milliseconds
            ))
            let choice = await awaitConfirmationOrTimeout(milliseconds: milliseconds)
            if case .deny = choice {
                throw AgentSessionError.stopped("Review cancelled by user.")
            }
        case .hangup:
            eventContinuation.yield(.hangupRequested)
        case let .glideScroll(direction, speed):
            eventContinuation.yield(.glideScrollRequested(direction: direction, speed: speed))
        case .openNotificationCenter:
            if config.reviewMode != .dryRun {
                if openNotificationCenterProvider() {
                    targetingNotificationCenter = true
                }
            }
        case let .ink(command):
            eventContinuation.yield(.inkCommand(command))
            if case let .sleep(milliseconds) = command {
                try await Task.sleep(for: .milliseconds(milliseconds))
            }
        case let .holdMouse(button):
            try await runLockedInput {
                try await driver.holdMouse(button: button)
            }
        case let .releaseMouse(button):
            try await runLockedInput {
                try await driver.releaseMouse(button: button)
            }
        case let .wait(seconds):
            try await Task.sleep(for: .milliseconds(Int(seconds * 1000)))
        case .inspect:
            needsVisionImage = true
        case .zoomInspect:
            needsVisionImage = true
        case let .say(text):
            eventContinuation.yield(.spoke(text))
        case let .annotate(_, style, label, duration, _, colorHex, stepNumber, _, options):
            guard let pt = resolution.primaryPoint else { return nil }
            let annotation = ScreenAnnotation(
                style: style,
                logicalX: pt.x,
                logicalY: pt.y,
                endLogicalX: resolution.secondaryPoint.map { Double($0.x) },
                endLogicalY: resolution.secondaryPoint.map { Double($0.y) },
                points: resolution.points,
                stepNumber: stepNumber,
                width: resolution.boxRect?.logicalWidth ?? 160,
                height: resolution.boxRect?.logicalHeight ?? 52,
                label: label,
                colorHex: colorHex ?? "#F5B82E",
                ttlSeconds: duration.map { min(max($0, 3.0), 45.0) } ?? 20.0,
                annotationID: options?.annotationID,
                keep: options?.keep ?? false,
                iconName: options?.iconName,
                lineWidth: options?.lineWidth,
                straight: options?.straight ?? false
            )
            eventContinuation.yield(.annotated(annotation))
            return annotation
        case let .eraseAnnotation(targetID):
            eventContinuation.yield(.annotationErased(id: targetID))
        case .clearAnnotations:
            eventContinuation.yield(.annotationsCleared)
        case .done, .askUser:
            break
        }
        return nil
    }
}

/// Per-step planning and execution state.
struct StepTick: Sendable {
    let steeringNow: [String]
    let planEpoch: UInt64
    let stepUsedZoomCrop: Bool
    var requestBuildMs: Double
    var stepModelUsed: String
    var planInvalidated = false
    var correctionFeedback: String?
    var parsedTurn: ParsedPlannerTurn?
    var queuedActions: [DesktopAction] = []
    var turnThought = ""
    var firstAttempt = 0
    var isContextualFastPath = false
    var usedDecision2FastJudge = false
    var decision2FlaggedDestructive = false
    var encodedFrameData: Data?
    var encodedFrameMime = ""
    var sentUserTextForTurn: String?
    var nonStreamingAssistantText: String?
    var stepOCRItems: [OCRTextItem]?
    var firstActionMs: Double?
    var stepTTFTMs: Double?
    var stepUsage: TokenUsage?
    var stepSafetyMs: Double = 0
    var stepDispatchMs: Double = 0
    var streamMeta = AgentSession.StreamMeta()
    var drewAnnotation = false
    var typedTextInStep = false
    var requestedZoom = false
    var allowedZoomInStep = false
    var blockedZoomInStep = false
    var nonZoomActionExecuted = false
    var executedEffectiveActionInStep = false
    var refusedOrBlockedActionsInStep = 0
    var actionIndex = -1
    var openedAppInTurn = false
    var preOpenAppBaseline: (luma: [UInt8], epoch: UInt64)?
    var sentInputInTurn = false
    var containsSecureInput = false
    var nonMoveMutatingInStep = false
    var postMutatingEpoch: UInt64 = 0
    var strokesInTurn = 0
    var movesInCurrentStroke = 0
    var isMouseHeldInTurn = false
    var previewedMutatingInTurn = false
}

/// How a stage tells the run loop to proceed.
enum StepSignal: Sendable {
    case proceed
    case nextStep
    case finish(Result<String, Error>)
}

/// Outcome of the planning stage, carrying any live command stream iterator outside `StepTick`.
enum PlanOutcome {
    case proceed(commandStream: AsyncThrowingStream<PlannerStreamEvent, Error>.Iterator?)
    case nextStep
    case finish(Result<String, Error>)
}
