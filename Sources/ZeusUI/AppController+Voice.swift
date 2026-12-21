import AppKit
import CoreGraphics
import Foundation
import ZeusBrain
import ZeusCore
import ZeusDesktop
import ZeusVoice
import AVFoundation

extension AppController {
    // MARK: - Lane 2 Decoupled Sound Cues & Live Speech Hooks

    public func playCueKind(_ kind: String) {
        guard config.playSoundCues else { return }
        playCueHandler?(kind)
    }

    public static func shouldSpeculativelyLaunchApp(_ appName: String, config: ZeusConfig) -> Bool {
        guard !appName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }
        if case .allow = SafetyGate.evaluate(
            action: .openApp(name: appName),
            context: WindowContextSnapshot(),
            interactionMode: config.interactionMode,
            reviewMode: config.reviewMode,
            allowDestructiveInNeverMode: config.allowDestructiveInNeverMode
        ) {
            return true
        }
        return false
    }

    public func handleLivePartialTranscript(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        livePartialTranscript = trimmed
        if !trimmed.isEmpty {
            turnFlushTask?.cancel()
            turnFlushTask = nil
            if isSpeakingVoice {
                interruptSpeaking()
            }
            if isShowingDonePill {
                isShowingDonePill = false
                donePillResetTask?.cancel()
            }
            statusLabel = "Listening…"
            if isRunning,
               case .emergencyStop = VoiceIntentRouter.classify(
                   trimmed,
                   isRunning: true,
                   isPaused: isPaused,
                   hasPendingConfirmation: pendingConfirmation != nil || pendingReview != nil
               ) {
                resetTurnAssembly()
                emergencyStop()
                return
            }
            if let parked = parkedPreplan,
               !SpeculativeTranscriptGuard.isFinalCompatible(speculative: parked.normalizedClause, final: trimmed) {
                cancelSpeculativePreplan(resetDetector: false)
            }
            if !isRunning && !isPaused && config.useStreamingCommands && (config.provider != .deepseek || config.deepSeekFastMode),
               let stableClause = partialClauseDetector.ingest(partial: trimmed),
               FastCommandRouter.match(goal: stableClause, interactionMode: config.interactionMode) == nil {
                launchSpeculativePreplan(for: stableClause)
            }
            if !isRunning && !isPaused && config.fastCommandRoutingEnabled && earlyLaunchedAppInUtterance == nil,
               let earlyApp = FastCommandRouter.extractEarlyAppLaunch(fromPartialTranscript: trimmed),
               Self.shouldSpeculativelyLaunchApp(earlyApp, config: config) {
                earlyLaunchedAppInUtterance = earlyApp
                Task.detached(priority: .userInitiated) {
                    try? await CoreGraphicsInputDriver().openApp(earlyApp)
                }
            }
        }
    }

    private func launchSpeculativePreplan(for clause: String) {
        speculativeTask?.cancel()
        let epochSnapshot = voiceInterruptionEpoch
        let runConfig = config
        let stream = liveScreenStream
        let planner = ProviderFactory.makeClient(config: runConfig, keychain: keychainStore)
        speculativeTask = Task { [weak self] in
            if (await stream.status()).isRunning == false {
                try? await stream.start(
                    maxDimension: 1280,
                    blackoutBundleIDs: runConfig.privacyBlackoutBundleIDs,
                    frameRate: 20,
                    incognitoShieldEnabled: runConfig.incognitoShieldEnabled
                )
            }
            guard !Task.isCancelled else { return }
            let preplan = await AgentSession.prepareSpeculativePlan(
                partialTranscript: clause,
                config: runConfig,
                planner: planner,
                capturer: stream,
                interruptionEpoch: 0
            )
            await MainActor.run { [weak self] in
                guard let self,
                      !Task.isCancelled,
                      !self.isRunning,
                      self.voiceInterruptionEpoch == epochSnapshot else {
                    return
                }
                self.parkedPreplan = preplan
            }
        }
    }

    func cancelSpeculativePreplan(resetDetector: Bool = true) {
        voiceInterruptionEpoch &+= 1
        speculativeTask?.cancel()
        speculativeTask = nil
        parkedPreplan = nil
        if resetDetector {
            partialClauseDetector.reset()
        }
    }

    public func handleLiveAudioLevel(_ level: Float) {
        let clamped = min(1.0, max(0.0, level))
        // Gentle attack / release smoothing for real-time ridge rendering.
        let smoothed = clamped > micLevel
            ? (micLevel * 0.25 + clamped * 0.75)
            : (micLevel * 0.65 + clamped * 0.35)
        micLevel = smoothed
        if micLevelSamples.count >= 28 {
            micLevelSamples.removeFirst()
        }
        micLevelSamples.append(smoothed)

        if config.showCompanionPointer && (isListeningVoice || isLiveVoiceMode) && !isRunning {
            buddy.setListening(active: true, level: smoothed)
        }
    }

    public func handleLiveUtterance(_ text: String) {
        livePartialTranscript = ""
        earlyLaunchedAppInUtterance = nil
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        processVoiceTranscript(trimmed)
    }

    public func pauseVoiceForSystemEvent(reason: String) {
        guard isLiveVoiceMode || isListeningVoice else { return }
        stopGlideScroll()
        stopLiveVoiceMode()
        statusLabel = "Paused"
        appendLog("🎙 \(reason)")
    }

    public func startGlideScroll(direction: String, speed: String) {
        let lowerSpeed = speed.lowercased()
        guard lowerSpeed != "stop" else { stopGlideScroll(); return }
        let stepDeltaY: Double = {
            let mag: Double = switch lowerSpeed {
            case "fast": 160
            case "medium": 85
            default: 40
            }
            return direction.lowercased() == "up" ? mag : -mag
        }()
        appendLog("Auto-scroll \(direction) (\(lowerSpeed)) — Esc or \"stop scrolling\" to stop")
        let driver = CoreGraphicsInputDriver(mouseSpeed: config.mouseSpeed)
        beginGlideScroll {
            try? await driver.scroll(at: nil, deltaX: 0, deltaY: stepDeltaY)
        }
    }

    func beginGlideScroll(step: @escaping @MainActor () async -> Void) {
        stopGlideScroll()
        glideScrollTask = Task { [weak self] in
            let deadline = ContinuousClock.now.advanced(by: Self.glideScrollMaximumDuration)
            while !Task.isCancelled && ContinuousClock.now < deadline {
                await step()
                try? await Task.sleep(for: .milliseconds(160))
            }
            // Replacement and stop always cancel the previous owner on this actor.
            guard !Task.isCancelled else { return }
            self?.glideScrollTask = nil
            self?.appendLog("Auto-scroll stopped after the 2-minute safety limit")
        }
    }

    public func stopGlideScroll() {
        glideScrollTask?.cancel()
        glideScrollTask = nil
    }

    public func testCurrentVoice() async {
        isTestingVoice = true
        lastVoiceTestMessage = nil
        defer { isTestingVoice = false }
        let sample = "Zeus voice is active. Speak anytime and I will guide or act on your Mac."
        let fishKey = keychainStore.resolveFishAudioAPIKey().apiKey
        let result = await voiceSpeaker.previewSpeak(sample, config: config, fishAPIKey: fishKey)
        if let err = result.error, !err.isEmpty {
            lastVoiceTestMessage = "Error (\(result.engineLabel)): \(err)"
        } else {
            lastVoiceTestMessage = "✓ \(result.engineLabel) · \(result.latencyMs)ms"
            lastSpokenText = sample
        }
        refreshNeuralVoiceStatus()
    }

    public func refreshAudioInputs() {
        availableAudioInputs = AudioDeviceDiscovery.inputDevices()
    }

    public func interruptSpeaking() {
        voiceSpeaker.stop()
        fishRealtimeClient?.interruptOutput()
        livePCMPlayer.interruptAndFlush()
        isSpeakingVoice = false
    }

    /// Silent-Act default: only warms up local MLX TTS if the user explicitly enabled speak-back.
    public func warmupVoiceOnLaunch() {
        guard config.voiceSpeakBackEnabled else { return }
        voiceSpeaker.warmup(config: config)
    }

    public func flushBufferedVoiceCommand() {
        turnFlushTask?.cancel()
        turnFlushTask = nil
        bufferedVoicePreview = ""
        guard let merged = turnAssembler.flush() else { return }
        appendLog("🗣 \"\(merged)\"")
        submitOrSteer(text: merged)
    }

    public func shutdownVoice() {
        if isLiveVoiceMode {
            stopLiveVoiceMode()
        } else if isListeningVoice {
            _ = audioRecorder.stopRecording()
            isListeningVoice = false
            resetMicMeters()
            buddy.setListening(active: false)
        }
        audioRecorder.stopPCMStream()
        livePCMContinuation?.finish()
        livePCMContinuation = nil
        liveSocketTask?.cancel()
        liveSocketTask = nil
        finishLiveConfirmation(false)
        let coord = liveCoordinator
        liveCoordinator = nil
        if let coord {
            Task {
                await coord.stop()
                if self.activeLanes.isEmpty && self.liveCoordinator == nil { await self.liveScreenStream.stop() }
            }
        }
        fishRealtimeClient?.disconnect()
        fishRealtimeClient = nil
        livePCMPlayer.stop()
        liveSpeechRecognizer.stop()
        voiceSpeaker.stop()
        isSpeakingVoice = false
        let speaker = voiceSpeaker
        Task { @MainActor in
            await speaker.shutdown()
            await VoiceTranscriber.shutdownServer()
        }
        VoiceTranscriber.shutdownServerSync()
    }

    // MARK: - Skydive Live Voice ("I Talk, Zeus Acts")

    public func toggleVoiceRecording() {
        if config.voiceLiveAutoEndpoint {
            if isLiveVoiceMode {
                stopLiveVoiceMode()
            } else {
                startLiveVoiceMode()
            }
        } else {
            if isLiveVoiceMode {
                stopLiveVoiceMode()
            } else if isListeningVoice {
                stopVoiceAndSubmit()
            } else {
                startVoiceRecording()
            }
        }
    }

    public func startLiveVoiceMode(preferredTalkBackend: (any LiveMultimodalBackend)? = nil) {
        guard !isLiveVoiceMode else { return }
        if isListeningVoice {
            _ = audioRecorder.stopRecording()
            isListeningVoice = false
        }

        donePillResetTask?.cancel()
        donePillResetTask = nil
        isShowingDonePill = false
        livePartialTranscript = ""
        let modeGeneration = voiceSession.beginMode(isFishTalkModeActive ? .fishDuplexTalk : .localVAD)
        isLiveVoiceMode = true
        isListeningVoice = true
        statusLabel = "Live Voice…"
        appendLog("🎙 Live Voice Active — speak anytime (Ctrl+Space to mute)")
        playCueKind("listen_start")

        if config.showCompanionPointer && !isRunning {
            buddy.setListening(active: true, level: 0)
        }

        // Silent Act by default: only warm up TTS if user explicitly enabled speak-back.
        if config.voiceSpeakBackEnabled {
            voiceSpeaker.warmup(config: config)
        }
        Task {
            await VoiceTranscriber.warmupServer()
            if config.preferParakeetSTT && ParakeetTranscriber.isInstalled() {
                await ParakeetTranscriber.shared.prewakeGPU()
            }
        }
        startOtherMicMonitor()

        if let preferredTalkBackend {
            startLiveMultimodalSocket(
                backend: preferredTalkBackend,
                forceAudioPlayback: true,
                disableDesktopControl: true
            )
            statusLabel = "Talk · Fish Audio"
            appendLog("🗣 Talk mode (Fish Duplex · Live 3). Say \"act mode\" to return to desktop control.")
            return
        }

        if config.useLiveMultimodalSocket, let liveBackend = makeLiveMultimodalBackend() {
            startLiveMultimodalSocket(backend: liveBackend)
            return
        }

        if config.useLiveOnDeviceSpeech, let externalStart = startExternalLiveSpeechHandler {
            externalLiveSpeechActive = true
            voiceSession.refineMode(.externalLiveSpeech)
            Task { [weak self] in
                guard let self else { return }
                do {
                    try await externalStart()
                } catch {
                    await MainActor.run {
                        guard self.isLiveVoiceMode, self.voiceSession.modeGeneration == modeGeneration else { return }
                        self.externalLiveSpeechActive = false
                        self.appendLog("Live on-device speech unavailable (\(error.localizedDescription)) — falling back to local VAD.")
                        self.startLocalContinuousVAD()
                    }
                }
            }
            return
        }

        guard Self.voiceEngineAllowed(for: config.provider, engine: config.voiceEngine) else {
            startLocalContinuousVAD()
            return
        }
        if config.voiceEngine == .fishLive3Agent {
            let cred = keychainStore.resolveFishAudioAPIKey()
            if cred.isPresent, let apiKey = cred.apiKey {
                startFishLive3AgentVoice(apiKey: apiKey)
                return
            } else {
                appendLog("Fish Audio API key missing — falling back to local Live VAD.")
            }
        }

        if config.voiceEngine == .fishRealtimeCloud && config.voiceSpeakBackEnabled {
            let cred = keychainStore.resolveFishAudioAPIKey()
            if cred.isPresent, let apiKey = cred.apiKey {
                startFishRealtimeVoice(apiKey: apiKey)
                return
            } else {
                appendLog("Fish Audio API key missing — falling back to local Live VAD.")
            }
        }

        startLocalContinuousVAD()
    }

    private func startOtherMicMonitor() {
        otherMicMonitorTask?.cancel()
        otherMicMonitorTask = nil
        guard config.autoYieldMicToOtherApps else { return }
        let initialActive = OtherMicMonitor.activeExternalRecordingBundleIDs()
        otherMicMonitorTask = Task { [weak self] in
            var tracker = ExternalMicYieldTracker(initialActive: initialActive)
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { break }
                if let externalApp = tracker.poll(
                    currentActive: OtherMicMonitor.activeExternalRecordingBundleIDs()
                ) {
                    await MainActor.run {
                        self?.pauseVoiceForSystemEvent(reason: "Yielded mic to \(externalApp)")
                    }
                    break
                }
            }
        }
    }

    public func stopLiveVoiceMode() {
        voiceSession.stopAll()
        isFishTalkModeActive = false
        turnFlushTask?.cancel()
        turnFlushTask = nil
        turnAssembler.reset()
        cancelSpeculativePreplan()
        parkedPrefetchedFrame = nil
        bufferedVoicePreview = ""
        livePartialTranscript = ""

        stopGlideScroll()
        otherMicMonitorTask?.cancel()
        otherMicMonitorTask = nil
        earlyLaunchedAppInUtterance = nil
        if externalLiveSpeechActive {
            stopExternalLiveSpeechHandler?()
            externalLiveSpeechActive = false
        }
        audioRecorder.stopContinuousVAD()
        audioRecorder.stopPCMStream()
        if let abortedRecordingURL = audioRecorder.stopRecording() {
            try? FileManager.default.removeItem(at: abortedRecordingURL)
        }
        let coord = liveCoordinator
        // Takes effect now; `coord.stop()` below only runs once its task is scheduled.
        coord?.requestStop()
        liveCoordinator = nil
        isLiveCoordinatorActing = false
        livePCMContinuation?.finish()
        livePCMContinuation = nil
        liveSocketTask?.cancel()
        liveSocketTask = nil
        finishLiveConfirmation(false)
        if let coord {
            Task {
                await coord.stop()
                if self.activeLanes.isEmpty && self.liveCoordinator == nil {
                    await self.liveScreenStream.stop()
                }
            }
        }
        fishRealtimeClient?.disconnect()
        fishRealtimeClient = nil
        livePCMPlayer.stop()
        isLiveVoiceMode = false
        isListeningVoice = false
        resetMicMeters()
        playCueKind("listen_stop")

        if !isRunning {
            statusLabel = "Ready"
            buddy.setListening(active: false)
        }
        appendLog("🎙 Live Voice muted")
    }

    static func resolveLiveMultimodalProvider(config: ZeusConfig, hasGeminiKey: Bool, hasOpenAIKey: Bool) -> ProviderKind? {
        if config.provider.isLocalOnly || config.provider == .demo { return nil }
        switch config.provider {
        case .gemini: return hasGeminiKey ? .gemini : nil
        case .openai: return hasOpenAIKey ? .openai : nil
        default: return hasGeminiKey ? .gemini : (hasOpenAIKey ? .openai : nil)
        }
    }

    private func makeLiveMultimodalBackend() -> (any LiveMultimodalBackend)? {
        let geminiKey = keychainStore.resolveCredential(for: .gemini, allowInteractiveUI: false).apiKey
        let openAIKey = keychainStore.resolveCredential(for: .openai, allowInteractiveUI: false).apiKey

        let chosen = Self.resolveLiveMultimodalProvider(
            config: config, hasGeminiKey: geminiKey != nil, hasOpenAIKey: openAIKey != nil
        )
        guard let chosen else { return nil }
        if chosen == .gemini, let key = geminiKey {
            let model = config.provider == .gemini
                ? GeminiLiveMultimodalClient.resolvedLiveModel(for: config.model)
                : "gemini-4-live"
            return try? GeminiLiveMultimodalClient(apiKey: key, model: model)
        } else if let key = openAIKey {
            let model = (config.provider == .openai && config.model.contains("realtime")) ? config.model : "gpt-realtime-2.1"
            return try? OpenAIRealtimeMultimodalClient(apiKey: key, model: model)
        }
        return nil
    }

    private func makeFishTalkBrain(
        provider: ProviderKind,
        baseURL: String,
        apiKey: String,
        model: String
    ) -> (any FishTalkBrain)? {
        guard provider != .anthropic && provider != .demo else {
            appendLog("Talk mode needs a DeepSeek/OpenAI-compatible reasoning provider.")
            return nil
        }
        if provider.requiresAPIKey && apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            appendLog("Talk mode needs an API key for \(provider.displayName).")
            return nil
        }
        do {
            return try OpenAICompatibleTalkBrain(
                baseURL: baseURL,
                apiKey: apiKey,
                model: model,
                provider: provider
            )
        } catch {
            appendLog("Talk brain unavailable: \(error.localizedDescription)")
            return nil
        }
    }

    /// Explicit Talk-mode entry. Fish Live 3 owns the audio conversation and DeepSeek/OpenAI-compatible
    /// chat reasons over text; this path has no screen capture or desktop tools.
    public func startFishTalkMode() {
        guard !isRunning else {
            appendLog("Finish the current Act task before starting Talk mode.")
            return
        }
        let provider = config.provider
        guard provider != .anthropic && provider != .demo else {
            appendLog("Talk mode needs a DeepSeek/OpenAI-compatible reasoning provider.")
            return
        }
        let baseURL = config.resolvedBaseURL()
        let model = config.model
        let voiceID = config.fishAudioVoiceID
        let startGen = voiceSession.beginTalkStart()
        let store = keychainStore
        Task { @MainActor [weak self] in
            async let fishLookup = store.resolveFishAudioAPIKeyBounded()
            async let brainLookup = store.resolveCredentialBounded(for: provider)
            let (fish, credential) = await (fishLookup, brainLookup)
            guard let self, self.voiceSession.talkStartGeneration == startGen, !self.isRunning else { return }
            guard fish.isPresent, let key = fish.apiKey else {
                self.appendLog("Talk mode needs a Fish Audio API key for the Duplex API.")
                self.speakUpdate("Fish Audio is not connected.")
                return
            }
            guard let brain = self.makeFishTalkBrain(
                provider: provider,
                baseURL: baseURL,
                apiKey: credential.apiKey ?? "",
                model: model
            ) else { return }
            let backend: FishDuplexTalkBackend
            do {
                backend = try FishDuplexTalkBackend(
                    apiKey: key,
                    brain: brain,
                    voiceReferenceID: voiceID
                )
            } catch {
                self.appendLog("Talk mode unavailable: \(error.localizedDescription)")
                return
            }

            if self.isLiveVoiceMode { self.stopLiveVoiceMode() }
            self.setFishTalkActive(true)
            self.startLiveVoiceMode(preferredTalkBackend: backend)
            if self.isLiveVoiceMode { self.statusLabel = "Talk · Fish Audio" }
            else { self.setFishTalkActive(false) }
        }
    }

    public func toggleFishTalkMode() {
        if isFishTalkModeActive { stopLiveVoiceMode() }
        else { startFishTalkMode() }
    }

    func setFishTalkModeActiveForTesting(_ active: Bool) {
        setFishTalkActive(active)
    }

    private func setFishTalkActive(_ active: Bool) {
        voiceSession.setTalkActive(active)
        isFishTalkModeActive = active
    }

    func leaveFishTalkModeForActVoice() {
        guard isFishTalkModeActive else { return }
        stopLiveVoiceMode()
        let targetGen = voiceSession.modeGeneration
        config.interactionMode = .act
        saveConfig()
        statusLabel = "Switching to Act…"
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard let self, self.voiceSession.modeGeneration == targetGen, !self.isLiveVoiceMode else { return }
            self.startLiveVoiceMode()
        }
    }

    func ownsLiveSocket(_ coordinator: LiveMultimodalCoordinator) -> Bool {
        isLiveVoiceMode && liveCoordinator === coordinator
    }

    // Only the current socket may tear down shared recording or select the fallback.
    func handleSocketFailure(_ coordinator: LiveMultimodalCoordinator, reason: String) {
        guard ownsLiveSocket(coordinator) else { return }
        let failureAction = voiceSession.handleSocketFailure()
        if failureAction == .stopTalk {
            appendLog("Talk mode disconnected (\(reason)) — stopped without falling back to desktop control.")
            stopLiveVoiceMode()
            if !isRunning { statusLabel = "Talk Unavailable" }
            return
        }
        liveCoordinator = nil
        isLiveCoordinatorActing = false
        coordinator.requestStop()
        audioRecorder.stopPCMStream()
        livePCMContinuation?.finish()
        livePCMContinuation = nil
        liveSocketTask?.cancel()
        liveSocketTask = nil
        Task {
            await coordinator.stop()
            if activeLanes.isEmpty && liveCoordinator == nil { await liveScreenStream.stop() }
        }
        appendLog("Live multimodal socket unavailable (\(reason)) — falling back to local VAD.")
        if !isRunning { statusLabel = "Live Voice · Local" }
        startLocalContinuousVAD()
    }

    private func startLiveMultimodalSocket(
        backend: any LiveMultimodalBackend,
        forceAudioPlayback: Bool = false,
        disableDesktopControl: Bool = false
    ) {
        let socketGen = voiceSession.beginSocket()
        voiceSession.refineMode(.liveMultimodalAct(backendName: backend.backendName))
        let usesDryRun = disableDesktopControl || backend.maxVideoFPS <= 0
            || config.reviewMode == .dryRun || config.interactionMode == .guide
        let driver: DesktopInputDriver = usesDryRun
            ? DryRunInputDriver()
            : CoreGraphicsInputDriver(mouseSpeed: config.mouseSpeed)
        var coordinatorConfig = config
        if forceAudioPlayback { coordinatorConfig.voiceSpeakBackEnabled = true }
        let player = self.livePCMPlayer
        let coordinator = LiveMultimodalCoordinator(
            backend: backend,
            capturer: liveScreenStream,
            inputDriver: driver,
            config: coordinatorConfig,
            onTranscript: { [weak self] text in
                Task { @MainActor [weak self] in
                    self?.receiveLiveInputTranscript(text)
                }
            },
            onCaption: { [weak self] text in
                Task { @MainActor [weak self] in
                    self?.receiveLiveCaptionChunk(text)
                }
            },
            onBanner: { [weak self] text in
                Task { @MainActor [weak self] in
                    self?.receiveLiveBanner(text)
                }
            },
            onAnnotate: { [weak self] annotation in
                Task { @MainActor [weak self] in
                    self?.addAnnotation(annotation)
                }
            },
            onClearAnnotations: { [weak self] in
                Task { @MainActor [weak self] in
                    self?.clearAnnotations()
                }
            },
            onInkCommand: { [weak self] command in
                Task { @MainActor [weak self] in
                    self?.applyInk(command)
                }
            },
            onActionLog: { [weak self] message in
                Task { @MainActor [weak self] in
                    self?.appendLog(message)
                }
            },
            onAudioChunk: { data, sampleRate in
                player.enqueue(pcm16Data: data, sampleRate: sampleRate)
            },
            onBargeIn: { [weak self] in
                player.interruptAndFlush()
                Task { @MainActor [weak self] in
                    self?.stopGlideScroll()
                }
            },
            taskArbiter: ConcurrentTaskArbiter.shared,
            auditLogger: AuditLogger(),
            onConfirmationRequest: { [weak self] action, reason in
                guard let self else { return false }
                return await self.requestLiveConfirmation(action: action, reason: reason)
            },
            onHangup: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, self.voiceSession.socketGeneration == socketGen, self.liveCoordinator != nil else { return }
                    self.stopLiveVoiceMode()
                }
            },
            onGlideScroll: { [weak self] direction, magnitude in
                let speedLabel: String = magnitude >= 120 ? "fast" : (magnitude >= 60 ? "medium" : (magnitude > 0 ? "slow" : "stop"))
                Task { @MainActor [weak self] in
                    self?.startGlideScroll(direction: direction, speed: speedLabel)
                }
            },
            onTurnComplete: { [weak self] in
                Task { @MainActor [weak self] in
                    self?.finishLiveReplyTurn()
                }
            },
            onDisconnect: { [weak self] reason in
                Task { @MainActor [weak self] in
                    guard let self, self.voiceSession.socketGeneration == socketGen,
                          let current = self.liveCoordinator else { return }
                    self.handleSocketFailure(current, reason: reason)
                }
            },
            onActingStateChanged: { [weak self] acting in
                Task { @MainActor [weak self] in
                    guard let self, self.voiceSession.socketGeneration == socketGen,
                          self.liveCoordinator != nil else { return }
                    self.isLiveCoordinatorActing = acting
                }
            }
        )
        livePCMContinuation?.finish()
        livePCMContinuation = nil
        liveSocketTask?.cancel()
        liveSocketTask = nil
        isLiveCoordinatorActing = false
        liveCoordinator = coordinator
        statusLabel = "Live Socket…"
        let deviceUID = config.voiceInputDeviceUID
        let hardwareAEC = VoiceSessionStateMachine.effectiveHardwareAECEnabled(
            config: config, forceAudioPlayback: forceAudioPlayback
        )

        let socketTask = Task { [weak self] in
            guard let self else { return }
            var pcmCont: AsyncStream<Data>.Continuation?
            let pcmStream = AsyncStream<Data>(bufferingPolicy: .bufferingNewest(32)) { cont in
                pcmCont = cont
            }
            let capturedCont = pcmCont
            await MainActor.run {
                if self.liveCoordinator === coordinator {
                    self.livePCMContinuation = capturedCont
                }
            }
            let pumpTask = Task {
                for await chunk in pcmStream {
                    if Task.isCancelled { break }
                    await coordinator.pushAudioPCM16(chunk, sampleRate: backend.audioSampleRate)
                }
            }
            defer {
                capturedCont?.finish()
                pumpTask.cancel()
            }

            do {
                if backend.maxVideoFPS > 0 {
                    try? await self.liveScreenStream.start(
                        maxDimension: 960, blackoutBundleIDs: self.config.privacyBlackoutBundleIDs,
                        frameRate: 15, incognitoShieldEnabled: self.config.incognitoShieldEnabled
                    )
                }
                guard self.ownsLiveSocket(coordinator) else { throw CancellationError() }
                try await coordinator.start()
                guard self.ownsLiveSocket(coordinator) else { throw CancellationError() }
                try await self.audioRecorder.startPCMStream(
                    sampleRate: backend.audioSampleRate,
                    inputDeviceUID: deviceUID,
                    enableHardwareAEC: hardwareAEC,
                    onLevel: { [weak self] level in
                        Task { @MainActor [weak self] in
                            self?.handleLiveAudioLevel(level)
                        }
                    },
                    onRecoveryError: { [weak self] message in
                        Task { @MainActor [weak self] in
                            guard let self, self.ownsLiveSocket(coordinator) else { return }
                            self.statusLabel = "Microphone Error"
                            self.appendLog(message)
                        }
                    },
                    onPCMChunk: { chunk in
                        capturedCont?.yield(chunk)
                    }
                )
                guard self.ownsLiveSocket(coordinator) else { throw CancellationError() }
                self.statusLabel = self.isFishTalkModeActive ? "Talk · Fish Audio" : "Live \(backend.backendName)"
                _ = await pumpTask.value
                await MainActor.run {
                    if self.liveCoordinator === coordinator {
                        self.livePCMContinuation = nil
                        self.liveSocketTask = nil
                    }
                }
                if self.activeLanes.isEmpty && (self.liveCoordinator == nil || self.liveCoordinator === coordinator) {
                    await self.liveScreenStream.stop()
                }
            } catch {
                capturedCont?.finish()
                pumpTask.cancel()
                if self.ownsLiveSocket(coordinator) {
                    self.handleSocketFailure(coordinator, reason: error.localizedDescription)
                } else {
                    await coordinator.stop()
                    if self.activeLanes.isEmpty && self.liveCoordinator == nil { await self.liveScreenStream.stop() }
                }
            }
        }
        liveSocketTask = socketTask
    }

    private func startFishLive3AgentVoice(apiKey: String) {
        let agentClient = FishAgentClient()
        let generation = voiceSession.modeGeneration
        let savedAgentID = config.fishAgentID.trimmingCharacters(in: .whitespacesAndNewlines)
        let voiceID = config.fishAudioVoiceID.trimmingCharacters(in: .whitespacesAndNewlines)
        let speakBack = config.voiceSpeakBackEnabled
        let systemPrompt = "You are Zeus, a fast macOS desktop assistant. Listen silently, call client tools for actions, and never invent tool outcomes."

        Task { [weak self] in
            guard let self else { return }
            do {
                let resolvedAgentID: String
                if !savedAgentID.isEmpty,
                   let check = try? await agentClient.verifyAgent(apiKey: apiKey, agentID: savedAgentID),
                   check.isValid() {
                    resolvedAgentID = savedAgentID
                } else {
                    resolvedAgentID = try await agentClient.setupPrivateAgent(
                        apiKey: apiKey,
                        voiceID: voiceID.isEmpty ? "clara" : voiceID,
                        systemPrompt: systemPrompt
                    )
                    await MainActor.run {
                        guard self.isLiveVoiceMode, self.voiceSession.modeGeneration == generation else { return }
                        self.config.fishAgentID = resolvedAgentID
                        self.saveConfig()
                    }
                }
                guard self.isLiveVoiceMode, self.voiceSession.modeGeneration == generation else { return }
                let session = try await agentClient.createSession(
                    apiKey: apiKey,
                    agentID: resolvedAgentID,
                    voiceID: voiceID,
                    systemPrompt: systemPrompt
                )
                let host = URL(string: session.livekitURL)?.host ?? "pinned-host"
                await MainActor.run {
                    guard self.isLiveVoiceMode, self.voiceSession.modeGeneration == generation else { return }
                    self.appendLog("Fish Private Agent verified (\(resolvedAgentID) · pinned \(host)) — streaming via Fish Realtime WebSocket.")
                    self.startFishRealtimeVoice(
                        apiKey: apiKey,
                        createResponse: speakBack,
                        voiceIDOverride: session.voiceID
                    )
                }
            } catch {
                await MainActor.run {
                    guard self.isLiveVoiceMode, self.voiceSession.modeGeneration == generation else { return }
                    self.appendLog("Fish Live 3 unavailable (\(error.localizedDescription)) — switching to local Live VAD.")
                    self.startLocalContinuousVAD()
                }
            }
        }
    }

    private func startFishRealtimeVoice(
        apiKey: String,
        createResponse: Bool = true,
        voiceIDOverride: String? = nil
    ) {
        let client = FishRealtimeClient()
        let recorder = self.audioRecorder
        client.onUserTranscript = { [weak self] transcript in
            Task { @MainActor [weak self] in
                self?.handleLiveUtterance(transcript)
            }
        }
        client.onAssistantText = { [weak self] text in
            Task { @MainActor [weak self] in
                let clean = VoiceSpeaker.sanitizeForSpeech(text, maxChars: 200)
                if !clean.isEmpty {
                    self?.lastSpokenText = clean
                }
            }
        }
        client.onSpeakingChanged = { [weak self] speaking in
            recorder.setSpeakerActive(speaking)
            Task { @MainActor [weak self] in
                self?.isSpeakingVoice = speaking
            }
        }
        client.onLevel = { [weak self] level in
            Task { @MainActor [weak self] in
                self?.handleLiveAudioLevel(level)
            }
        }
        client.onError = { [weak self] message in
            Task { @MainActor [weak self] in
                self?.appendLog("Fish Realtime: \(message)")
            }
        }
        fishRealtimeClient = client

        let voiceID = (voiceIDOverride ?? config.fishAudioVoiceID).trimmingCharacters(in: .whitespacesAndNewlines)
        let instructions = "You are Zeus, a concise macOS desktop assistant. Acknowledge commands briefly and clearly."

        Task { [weak self] in
            guard let self else { return }
            do {
                try await client.connect(
                    apiKey: apiKey,
                    instructions: instructions,
                    voiceReferenceID: voiceID.isEmpty ? nil : voiceID,
                    createResponse: createResponse
                )
            } catch {
                await MainActor.run {
                    guard self.isLiveVoiceMode else { return }
                    self.fishRealtimeClient?.disconnect()
                    self.fishRealtimeClient = nil
                    self.appendLog("Fish Realtime unavailable (\(error.localizedDescription)) — switching to local Live VAD.")
                    self.startLocalContinuousVAD()
                }
            }
        }
    }

    func startLocalContinuousVAD() {
        voiceSession.refineMode(.localVAD)
        let generation = voiceSession.socketGeneration
        Task { [weak self] in
            guard let self, self.isLiveVoiceMode, self.liveCoordinator == nil else { return }
            guard self.voiceSession.socketGeneration == generation else { return }
            do {
                try await self.audioRecorder.startContinuousVAD(
                    config: VADConfig.forSpeedProfile(
                        self.config.speedProfile,
                        adaptiveNoiseFloor: self.config.adaptiveNoiseFloorVAD
                    ),
                    inputDeviceUID: self.config.voiceInputDeviceUID,
                    enableHardwareAEC: Self.effectiveHardwareAECEnabled(config: self.config),
                    onLevel: { [weak self] level in
                        Task { @MainActor [weak self] in
                            guard let self, self.voiceSession.socketGeneration == generation else { return }
                            self.handleLiveAudioLevel(level)
                        }
                    },
                    onSpeechStart: { [weak self] bargeIn in
                        Task { @MainActor [weak self] in
                            guard let self, self.voiceSession.socketGeneration == generation else { return }
                            self.turnFlushTask?.cancel()
                            self.turnFlushTask = nil
                            self.voiceSpeaker.stop()
                            self.fishRealtimeClient?.interruptOutput()
                            self.livePCMPlayer.interruptAndFlush()
                            self.isSpeakingVoice = false
                            self.statusLabel = bargeIn ? "Listening (Barge-In)…" : "Listening…"
                        }
                    },
                    onUtteranceReady: { [weak self] url in
                        Task { [weak self] in
                            defer { try? FileManager.default.removeItem(at: url) }
                            guard let self, await self.voiceSession.socketGeneration == generation else { return }
                            let (stream, blackout) = await MainActor.run {
                                self.statusLabel = "Transcribing…"
                                return (self.liveScreenStream, self.config.privacyBlackoutBundleIDs)
                            }
                            do {
                                async let parallelFrame: CapturedFrame? = try? await stream.capture(
                                    maxDimension: 1280,
                                    blackoutBundleIDs: blackout
                                )
                                let preferParakeet = await MainActor.run { self.config.preferParakeetSTT }
                                async let transcriptText = VoiceTranscriber.transcribe(audioFileURL: url, preferParakeet: preferParakeet)
                                let (text, preFrame) = try await (transcriptText, parallelFrame)
                                await MainActor.run {
                                    guard self.voiceSession.socketGeneration == generation else { return }
                                    if preFrame != nil {
                                        self.parkedPrefetchedFrame = preFrame
                                    }
                                    self.handleLiveUtterance(text)
                                }
                            } catch {
                                await MainActor.run {
                                    guard self.voiceSession.socketGeneration == generation else { return }
                                    self.appendLog("Transcription error: \(error.localizedDescription)")
                                    if self.isLiveVoiceMode && !self.isRunning {
                                        self.statusLabel = "Live Voice…"
                                    }
                                }
                            }
                        }
                    }
                )
            } catch {
                await MainActor.run {
                    guard self.voiceSession.socketGeneration == generation else { return }
                    self.isLiveVoiceMode = false
                    self.isListeningVoice = false
                    self.resetMicMeters()
                    self.buddy.setListening(active: false)
                    self.statusLabel = "Mic Error"
                    self.appendLog("Mic error: \(error.localizedDescription)")
                }
            }
        }
    }

    public func startVoiceRecording() {
        guard !isListeningVoice else { return }
        voiceSpeaker.stop()
        donePillResetTask?.cancel()
        donePillResetTask = nil
        isShowingDonePill = false
        livePartialTranscript = ""
        isListeningVoice = true
        statusLabel = "Listening…"
        playCueKind("listen_start")
        Task {
            await VoiceTranscriber.warmupServer()
            if config.preferParakeetSTT && ParakeetTranscriber.isInstalled() {
                await ParakeetTranscriber.shared.prewakeGPU()
            }
        }
        startOtherMicMonitor()
        if config.showCompanionPointer && !isRunning {
            buddy.setListening(active: true, level: 0)
        }
        // Reserved here, on the main actor, so a key-up that is handled before the task below
        // gets to run still cancels this start.
        let reservation = audioRecorder.reserveRecording()
        Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await self.audioRecorder.startRecording(
                    reservation: reservation,
                    inputDeviceUID: self.config.voiceInputDeviceUID
                ) { [weak self] level in
                    Task { @MainActor in
                        self?.handleLiveAudioLevel(level)
                    }
                }
            } catch is CancellationError {
                // The key was released before the microphone opened; `stopVoiceAndSubmit` reset the UI.
            } catch {
                await MainActor.run {
                    self.isListeningVoice = false
                    self.resetMicMeters()
                    self.buddy.setListening(active: false)
                    self.statusLabel = "Mic Error"
                    self.appendLog("Mic error: \(error.localizedDescription)")
                }
            }
        }
    }

    public func stopVoiceAndSubmit() {
        guard isListeningVoice else { return }
        isListeningVoice = false
        livePartialTranscript = ""
        resetMicMeters()
        playCueKind("listen_stop")
        if !isRunning {
            buddy.setListening(active: false)
        }
        guard let url = audioRecorder.stopRecording() else {
            // Released before the microphone opened: nothing was recorded.
            if !isRunning { statusLabel = "Ready" }
            return
        }
        statusLabel = "Transcribing…"
        let stream = liveScreenStream
        let blackout = config.privacyBlackoutBundleIDs
        let preferParakeet = config.preferParakeetSTT

        Task { [weak self] in
            defer { try? FileManager.default.removeItem(at: url) }
            do {
                async let parallelFrame: CapturedFrame? = try? await stream.capture(
                    maxDimension: 1280,
                    blackoutBundleIDs: blackout
                )
                async let transcriptText = VoiceTranscriber.transcribe(audioFileURL: url, preferParakeet: preferParakeet)
                let (text, preFrame) = try await (transcriptText, parallelFrame)
                await MainActor.run {
                    guard let self else { return }
                    if preFrame != nil {
                        self.parkedPrefetchedFrame = preFrame
                    }
                    if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        self.statusLabel = "No speech detected"
                    } else {
                        self.handleLiveUtterance(text)
                    }
                }
            } catch {
                await MainActor.run {
                    self?.statusLabel = "Voice failed"
                    self?.appendLog("Transcription error: \(error.localizedDescription)")
                }
            }
        }
    }

    private func resetMicMeters() {
        micLevel = 0.0
        micLevelSamples = Array(repeating: 0.0, count: 28)
    }

    public func processVoiceTranscriptForTesting(_ rawText: String) {
        processVoiceTranscript(rawText)
    }

    private func processVoiceTranscript(_ rawText: String) {
        decisionUtteranceEpoch &+= 1
        let utteranceEpoch = decisionUtteranceEpoch
        let intent = VoiceIntentRouter.classify(
            rawText,
            isRunning: isRunning,
            isPaused: isPaused,
            hasPendingConfirmation: pendingConfirmation != nil || pendingReview != nil
        )
        if config.decisionModelEnabled, case let .command(text) = intent {
            let hasPending = pendingConfirmation != nil || pendingReview != nil
            let rules = SpeechDecisionModel.evaluate(
                text,
                isRunning: isRunning,
                hasPendingConfirmation: hasPending,
                threshold: config.decisionModelThreshold
            )
            let isAmbiguous = !rules.isDone
                && rules.addressedConfidence > 0.25
                && rules.addressedConfidence < 0.80
            let isLocalOrDemo = config.provider.isLocalOnly || config.provider == .demo
            let googleKey = isLocalOrDemo ? nil : keychainStore.resolveCredential(for: .gemini, allowInteractiveUI: false).apiKey
            let injectedDecision2 = decision2SpeechClassifier
            let canUseDecision2 = !isLocalOrDemo
                && config.decision2Enabled
                && config.decision2ForVoiceIntent
                && (injectedDecision2 != nil || (googleKey?.isEmpty == false))
            if isAmbiguous && (canUseDecision2 || config.decisionModelUseOllama) {
                let threshold = config.decisionModelThreshold
                let running = isRunning
                let dailyBudgetUSD = config.decision2DailyBudgetUSD
                let useOllama = config.decisionModelUseOllama
                let ollamaModel = config.decisionModelOllamaModel
                let classifierSession = decisionClassifierSession
                Task { [weak self] in
                    var resolved: SpeechDecision?
                    if canUseDecision2 {
                        if let injectedDecision2 {
                            resolved = await injectedDecision2(text, running, hasPending, threshold)
                        } else if let googleKey, !googleKey.isEmpty {
                            let judge = GeminiDecision2Client(apiKey: googleKey, dailyBudgetUSD: dailyBudgetUSD)
                            if let verdict = try? await judge.classifySpeech(
                                transcript: text,
                                isRunning: running,
                                hasPendingConfirmation: hasPending
                            ) {
                                resolved = verdict.toSpeechDecision(
                                    transcript: text,
                                    isRunning: running,
                                    threshold: threshold
                                )
                            }
                            let spent = await Decision2DailyBudget.shared.currentSpentUSD()
                            await MainActor.run { [weak self] in
                                self?.decision2SpentTodayUSD = spent
                            }
                        }
                    }
                    if resolved == nil && useOllama {
                        let classifier = OllamaLogprobClassifier(
                            model: ollamaModel,
                            session: classifierSession
                        )
                        resolved = await classifier.classify(
                            text,
                            isRunning: running,
                            hasPendingConfirmation: hasPending,
                            threshold: threshold
                        )
                    }
                    let finalDecision = resolved ?? rules
                    guard let self, self.decisionUtteranceEpoch == utteranceEpoch else { return }
                    if !self.handleDecisionModel(finalDecision) {
                        self.handleVoiceIntent(intent)
                    }
                }
                return
            }
            if handleDecisionModel(rules) { return }
        }
        handleVoiceIntent(intent)
    }

    /// Returns true when the decision model already resolved the utterance.
    private func handleDecisionModel(_ decision: SpeechDecision) -> Bool {
        if decision.isDone && isRunning {
            resetTurnAssembly()
            if let session = activeSession {
                Task { await session.steer("The user says the goal is complete — finish up and call done now.") }
            }
            speakUpdate("Finishing.")
            return true
        }
        if decision.kind == .background && isLiveVoiceMode && !isRunning && !isPaused {
            statusLabel = "Listening…"
            return true
        }
        if decision.isRisky && isRunning {
            appendLog("Decision model: risky instruction (\(decision.matchedRiskTerms.joined(separator: ", ")))")
        }
        return false
    }

    private func handleVoiceIntent(_ intent: VoiceIntent) {
        switch intent {
        case .ignore:
            if isLiveVoiceMode {
                if !isRunning {
                    statusLabel = "Live Voice…"
                }
            } else if !isRunning {
                statusLabel = "Ready"
            }

        case .emergencyStop:
            resetTurnAssembly()
            emergencyStop()
            speakUpdate("Stopped.")

        case .pause:
            resetTurnAssembly()
            if isRunning && !isPaused { setLanesPaused(true, reason: "Paused by voice") }
            speakUpdate("Paused.")

        case .resume:
            resetTurnAssembly()
            if isRunning && isPaused { setLanesPaused(false) }
            speakUpdate("Resumed.")

        case .approveOnce:
            resetTurnAssembly()
            approveConfirmation(sessionWide: false, fromUserClick: false)
            speakUpdate("Allowed.")

        case .approveSession:
            resetTurnAssembly()
            approveConfirmation(sessionWide: true, fromUserClick: false)
            speakUpdate("Allowed for session.")

        case .denyConfirmation:
            resetTurnAssembly()
            denyConfirmation()
            speakUpdate("Denied.")

        case let .switchMode(mode):
            resetTurnAssembly()
            config.interactionMode = mode
            saveConfig()
            if let session = activeSession, isRunning {
                Task {
                    await session.steer("Switch interaction mode to \(mode.displayName)")
                }
            }
            appendLog("Mode → \(mode.displayName)")
            speakUpdate("Switched to \(mode.displayName) mode.")
            if isLiveVoiceMode && !isRunning {
                statusLabel = "Live Voice…"
            }

        case .startTalk:
            resetTurnAssembly()
            startFishTalkMode()

        case let .command(clean):
            lastHeardTranscript = clean
            if isRunning {
                resetTurnAssembly()
                appendLog("🗣 \"\(clean)\"")
                submitOrSteer(text: clean)
                return
            }
            switch turnAssembler.ingest(
                clean,
                isRunning: isRunning,
                isPaused: isPaused,
                hasPendingConfirmation: pendingConfirmation != nil || pendingReview != nil
            ) {
            case let .dispatch(fullCommand):
                turnFlushTask?.cancel()
                turnFlushTask = nil
                bufferedVoicePreview = ""
                appendLog("🗣 \"\(fullCommand)\"")
                submitOrSteer(text: fullCommand)
            case let .hold(buffered, waitSeconds):
                bufferedVoicePreview = buffered
                statusLabel = "Finishing thought…"
                turnFlushTask?.cancel()
                let delayMs = max(350, Int((waitSeconds * 1000.0).rounded()))
                turnFlushTask = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(delayMs))
                    guard !Task.isCancelled else { return }
                    await MainActor.run {
                        self?.flushBufferedVoiceCommand()
                    }
                }
            }
        }
    }

    private func resetTurnAssembly() {
        turnFlushTask?.cancel()
        turnFlushTask = nil
        turnAssembler.reset()
        cancelSpeculativePreplan()
        parkedPrefetchedFrame = nil
        bufferedVoicePreview = ""
    }

    func appendConversationTurn(_ turn: ConversationTurn) {
        conversationTurns.append(turn)
        if conversationTurns.count > 12 {
            conversationTurns.removeFirst(conversationTurns.count - 12)
        }
    }

    /// Silent Act by default: ONLY speaks audio when `config.voiceSpeakBackEnabled == true`.
    func speakUpdate(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let sanitized = VoiceSpeaker.sanitizeForSpeech(trimmed, maxChars: 200)
        if !sanitized.isEmpty {
            lastSpokenText = sanitized
            if !config.voiceSpeakBackEnabled {
                liveReplyText = sanitized
                liveReplyTurnSealed = true
                hasPendingLiveReplyTurn = false
            }
        }
        guard config.voiceSpeakBackEnabled else { return }

        guard Self.voiceEngineAllowed(for: config.provider, engine: config.voiceEngine) else {
            appendLog("Cloud voice disabled because the selected model provider is local-only; captions remain active.")
            return
        }

        if let realtime = fishRealtimeClient,
           config.voiceEngine == .fishRealtimeCloud || config.voiceEngine == .fishLive3Agent {
            Task {
                await realtime.sendAssistantPrompt(trimmed)
            }
            return
        }

        let fishKey = keychainStore.resolveFishAudioAPIKey().apiKey
        voiceSpeaker.speak(trimmed, config: config, fishAPIKey: fishKey)
    }

    static func voiceEngineAllowed(for provider: ProviderKind, engine: VoiceEngineKind) -> Bool {
        guard provider.isLocalOnly else { return true }
        return switch engine {
        case .fishRealtimeCloud, .fishLive3Agent, .fishStudioCloud: false
        default: true
        }
    }

    public func runVoiceE2ESelfTest() async -> String {
        config.provider = .demo
        config.interactionMode = .act
        config.reviewMode = .dryRun
        config.playSoundCues = true
        config.voiceSpeakBackEnabled = false
        config.showCompanionPointer = true

        guard let modeWAV = Self.speechFixtureURL(name: "mode"),
              let cmdWAV = Self.speechFixtureURL(name: "cmd") else {
            return "{\"ok\":false,\"error\":\"Set ZEUS_SPEECH_FIXTURE to a WAV file or a directory containing mode.wav and cmd.wav\"}"
        }

        await VoiceTranscriber.warmupServer()

        var whisperModeHeard = ""
        var whisperModeMs = 0.0
        var whisperCmdHeard = ""
        var whisperCmdMs = 0.0
        var whisperError: String?

        do {
            let t0 = ContinuousClock.now
            whisperModeHeard = try await VoiceTranscriber.transcribe(audioFileURL: modeWAV)
            whisperModeMs = (Double(t0.duration(to: .now).components.seconds) * 1000.0)
                + (Double(t0.duration(to: .now).components.attoseconds) / 1_000_000_000_000_000.0)
            let t1 = ContinuousClock.now
            whisperCmdHeard = try await VoiceTranscriber.transcribe(audioFileURL: cmdWAV)
            whisperCmdMs = (Double(t1.duration(to: .now).components.seconds) * 1000.0)
                + (Double(t1.duration(to: .now).components.attoseconds) / 1_000_000_000_000_000.0)
        } catch {
            whisperError = error.localizedDescription
        }

        let appleSpeech = await LiveSpeechRecognizer.transcribeAudioFileOnDevice(
            url: cmdWAV,
            onPartial: { [weak self] partial in
                self?.handleLivePartialTranscript(partial)
            }
        )

        handleLivePartialTranscript("preview the target")
        let partialCheckOK = (livePartialTranscript == "preview the target") && (statusLabel == "Listening…")
        livePartialTranscript = ""

        if !whisperModeHeard.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            handleLiveUtterance(whisperModeHeard)
        }
        let modeSwitchOK = (config.interactionMode == .guide)

        let appleClean = appleSpeech.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        let speechBackendUsed = appleClean.isEmpty ? "whisper-server-primed" : "apple-on-device"
        let chosenCmdText = appleClean.isEmpty ? whisperCmdHeard : appleClean

        if !chosenCmdText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            handleLiveUtterance(chosenCmdText)
        }

        let waitDeadline = Date().addingTimeInterval(6.0)
        while Date() < waitDeadline {
            if let flushTask = turnFlushTask {
                _ = await flushTask.value
            }
            if let runningTask = activeTask {
                _ = await runningTask.value
                break
            }
            if !isRunning && bufferedVoicePreview.isEmpty {
                if activeTask == nil && !conversationTurns.isEmpty {
                    break
                }
            }
            try? await Task.sleep(for: .milliseconds(25))
        }

        let sessionCompletedOK = !isRunning && conversationTurns.count >= 1 && !stepLogs.isEmpty
        let visualOutputOK = !annotations.isEmpty || reticleHighlight != nil

        playCueKind("done")
        shutdownVoice()
        VoiceTranscriber.shutdownServerSync()

        let whisperModeOK = whisperModeHeard.localizedCaseInsensitiveContains("guide")
        let whisperCmdOK = whisperCmdHeard.localizedCaseInsensitiveContains("target")
            || whisperCmdHeard.localizedCaseInsensitiveContains("preview")
            || !appleClean.isEmpty
        let allOK = whisperModeOK && whisperCmdOK && partialCheckOK && modeSwitchOK && sessionCompletedOK && visualOutputOK

        var payload: [String: Any] = [
            "ok": allOK,
            "whisperModeMs": (whisperModeMs * 10.0).rounded() / 10.0,
            "whisperCmdMs": (whisperCmdMs * 10.0).rounded() / 10.0,
            "whisperModeHeard": whisperModeHeard,
            "whisperCmdHeard": whisperCmdHeard,
            "appleSpeechAuthorized": appleSpeech.authorized,
            "appleSpeechStatus": appleSpeech.authorizationStatus,
            "appleSpeechHeard": appleSpeech.transcript,
            "appleSpeechPartials": appleSpeech.partialsCount,
            "appleSpeechError": appleSpeech.error ?? "",
            "speechBackendUsed": speechBackendUsed,
            "partialCheckOK": partialCheckOK,
            "modeSwitchOK": modeSwitchOK,
            "sessionCompletedOK": sessionCompletedOK,
            "visualOutputOK": visualOutputOK,
            "annotationsCount": annotations.count,
            "conversationTurns": conversationTurns.count,
            "stepLogsCount": stepLogs.count,
        ]
        if let whisperError {
            payload["whisperError"] = whisperError
        }
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]),
              let str = String(data: data, encoding: .utf8) else {
            return "{\"ok\":\(allOK)}"
        }
        return str
    }

    nonisolated static func speechFixtureURL(
        name: String,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL? {
        guard let raw = environment["ZEUS_SPEECH_FIXTURE"], !raw.isEmpty else { return nil }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: raw, isDirectory: &isDirectory) else { return nil }
        if isDirectory.boolValue {
            let candidate = URL(fileURLWithPath: raw, isDirectory: true).appendingPathComponent("\(name).wav")
            return FileManager.default.fileExists(atPath: candidate.path) ? candidate : nil
        }
        return URL(fileURLWithPath: raw)
    }
}
