import AppKit
import CoreGraphics
import Foundation
import ZeusBrain
import ZeusCore
import ZeusDesktop
import ZeusVoice

public struct ReticleHighlight: Identifiable, Sendable {
    public let id = UUID()
    public let logicalX: Double
    public let logicalY: Double
    public let label: String
    public let isDryRun: Bool
    public let mode: InteractionMode
    public let createdAt = Date()

    public init(
        logicalX: Double,
        logicalY: Double,
        label: String,
        isDryRun: Bool,
        mode: InteractionMode = .act
    ) {
        self.logicalX = logicalX
        self.logicalY = logicalY
        self.label = label
        self.isDryRun = isDryRun
        self.mode = mode
    }
}

@MainActor
public final class AppController: ObservableObject {
    @Published public var config: ZeusConfig
    @Published public var permissions: PermissionStatus
    @Published public var ollamaReachable: Bool = false
    @Published public var ollamaModels: [OllamaModelInfo] = []
    @Published public var freeLLMReachable: Bool = false
    @Published public var freeLLMModels: [String] = []
    @Published public var whisperStatus: WhisperStatus
    @Published public var neuralVoiceStatus: NeuralVoiceStatus
    @Published public var readiness: ReadinessReport?

    @Published public var inputText: String = ""
    @Published public var statusLabel: String = "Ready"
    @Published public var isRunning: Bool = false {
        didSet { onAgentActiveChanged?(isRunning && !isPaused) }
    }
    @Published public var isPaused: Bool = false {
        didSet { onAgentActiveChanged?(isRunning && !isPaused) }
    }
    @Published public var isListeningVoice: Bool = false
    @Published public var isLiveVoiceMode: Bool = false
    @Published public var isSpeakingVoice: Bool = false
    @Published public var lastSpokenText: String = ""
    @Published public var micLevel: Float = 0.0
    @Published public var stepLogs: [String] = []
    @Published public var isActivityExpanded: Bool = false
    @Published public var pendingConfirmation: (step: Int, action: DesktopAction, reason: String)?
    @Published public var reticleHighlight: ReticleHighlight?
    @Published public var annotations: [ScreenAnnotation] = []
    @Published public var setOfMarksElements: [UIElementSummary] = []
    @Published public var companionPoint: CGPoint?
    @Published public var activeFallbackNotice: String?
    @Published public var conversationTurns: [ConversationTurn] = []
    @Published public var pendingQuestion: String?
    @Published public var bufferedVoicePreview: String = ""
    @Published public var lastHeardTranscript: String = ""

    @Published public var lastPingMessage: String?
    @Published public var isPinging: Bool = false
    @Published public var isTestingVoice: Bool = false
    @Published public var lastVoiceTestMessage: String?

    public var onAgentActiveChanged: ((Bool) -> Void)?
    public var onDrawingVisibilityChanged: ((Bool) -> Void)?

    public let configStore: ConfigStore
    public let keychainStore: KeychainStore
    public let learningStore: SelfLearningStore
    private let audioRecorder = AudioRecorder()
    private let voiceSpeaker = VoiceSpeaker()
    private let liveScreenStream = LiveScreenStream(ringCapacity: 4)
    private var fishRealtimeClient: FishRealtimeClient?

    private var activeSession: AgentSession?
    private var activeTask: Task<Void, Never>?
    private var reticleClearTask: Task<Void, Never>?
    private var companionClearTask: Task<Void, Never>?
    private var fallbackClearTask: Task<Void, Never>?
    private var turnFlushTask: Task<Void, Never>?
    private var turnAssembler = VoiceTurnAssembler()
    private var lastTurnTimestamp: Date?
    private var annotationExpirationTasks: [String: Task<Void, Never>] = [:]
    private var activeRunMode: InteractionMode = .act
    private var activeRunReview: ReviewMode = .safe
    private var lastPlannedIsAnnotation: Bool = false

    public init(
        configStore: ConfigStore = ConfigStore(),
        keychainStore: KeychainStore = KeychainStore(),
        learningStore: SelfLearningStore = SelfLearningStore()
    ) {
        self.configStore = configStore
        self.keychainStore = keychainStore
        self.learningStore = learningStore
        self.config = configStore.load()
        self.permissions = PermissionInspector.currentStatus()
        self.whisperStatus = VoiceTranscriber.inspectStatus()
        self.neuralVoiceStatus = LocalMLXVoiceBackend.inspectStatus(
            fishCloudKeyPresent: keychainStore.resolveFishAudioAPIKey().isPresent
        )
        self.readiness = nil

        let recorder = self.audioRecorder
        self.voiceSpeaker.onSpeakingStateChanged = { [weak self] speaking in
            recorder.setSpeakerActive(speaking)
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isSpeakingVoice = speaking
            }
        }
        self.voiceSpeaker.onSpeechUnavailable = { [weak self] reason in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isSpeakingVoice = false
                if self.lastSpokenText.isEmpty {
                    self.lastSpokenText = "Voice unavailable — captions active."
                }
                self.appendLog("Voice unavailable (captions active): \(reason)")
            }
        }
    }

    public func refreshReadiness() async {
        permissions = PermissionInspector.currentStatus()
        whisperStatus = VoiceTranscriber.inspectStatus()
        neuralVoiceStatus = LocalMLXVoiceBackend.inspectStatus(
            fishCloudKeyPresent: keychainStore.resolveFishAudioAPIKey().isPresent
        )

        async let ollamaDiscovery = OllamaDiscovery.discover()
        async let freeLLMDiscovery = FreeLLMAPIDiscovery.discover(
            baseURL: ProviderKind.freellmapi.defaultBaseURL,
            apiKey: keychainStore.resolveCredential(for: .freellmapi).apiKey
        )
        let (ollama, freeLLM) = await (ollamaDiscovery, freeLLMDiscovery)
        ollamaReachable = ollama.reachable
        ollamaModels = ollama.models
        freeLLMReachable = freeLLM.reachable
        freeLLMModels = freeLLM.models

        let cred = keychainStore.resolveCredential(for: config.provider)
        var problems: [String] = []
        if permissions.screenRecording != .granted {
            problems.append("Grant \(permissions.screenRecordingSettingsLabel)")
        }
        if permissions.accessibility != .granted {
            problems.append("Grant \(permissions.accessibilitySettingsLabel)")
        }
        if config.provider.requiresAPIKey && !cred.isPresent {
            problems.append("Add your \(config.provider.displayName) API key")
        }
        if config.provider == .ollama && !ollama.reachable {
            problems.append("Start Ollama locally on port 11434")
        }
        if config.provider == .freellmapi && !freeLLM.reachable {
            problems.append("Start FreeLLMAPI locally on port 31415")
        }

        let report = ReadinessReport(
            generatedAtISO8601: ISO8601DateFormatter().string(from: Date()),
            provider: config.provider,
            model: config.model,
            credentialPresent: cred.isPresent,
            credentialSource: cred.source,
            interactionMode: config.interactionMode,
            reviewMode: config.reviewMode,
            privacyBlackoutCount: config.privacyBlackoutBundleIDs.count,
            permissions: permissions,
            ollamaReachable: ollama.reachable,
            ollamaModels: ollama.models,
            whisper: whisperStatus,
            problems: problems,
            ready: problems.isEmpty
        )
        readiness = report
        try? ReadinessStore.write(report)
    }

    public func refreshNeuralVoiceStatus() {
        neuralVoiceStatus = LocalMLXVoiceBackend.inspectStatus(
            fishCloudKeyPresent: keychainStore.resolveFishAudioAPIKey().isPresent
        )
    }

    public func saveConfig() {
        try? configStore.save(config)
        onDrawingVisibilityChanged?(config.letModelSeeDrawings)
        if !config.showCompanionPointer {
            companionClearTask?.cancel()
            companionPoint = nil
        }
    }

    public func selectProvider(_ provider: ProviderKind) {
        config.provider = provider
        if provider == .ollama, let firstVision = ollamaModels.first(where: \.supportsVision) {
            config.model = firstVision.name
        } else {
            config.model = provider.defaultModel
        }
        saveConfig()
    }

    public func testProviderPing() async {
        isPinging = true
        lastPingMessage = nil
        defer { isPinging = false }
        do {
            let client = ProviderFactory.makeClient(config: config, keychain: keychainStore)
            let ping = try await client.ping()
            lastPingMessage = ping.message
        } catch {
            lastPingMessage = "Error: \(error.localizedDescription)"
        }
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

    public func interruptSpeaking() {
        voiceSpeaker.stop()
        fishRealtimeClient?.interruptOutput()
        isSpeakingVoice = false
    }

    public func warmupVoiceOnLaunch() {
        voiceSpeaker.warmup(config: config)
    }

    public func clearConversation() {
        turnFlushTask?.cancel()
        turnFlushTask = nil
        turnAssembler.reset()
        bufferedVoicePreview = ""
        pendingQuestion = nil
        lastSpokenText = ""
        lastHeardTranscript = ""
        activeFallbackNotice = nil
        conversationTurns.removeAll()
        lastTurnTimestamp = nil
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
            micLevel = 0
        }
        fishRealtimeClient?.disconnect()
        fishRealtimeClient = nil
        voiceSpeaker.stop()
        isSpeakingVoice = false
        let speaker = voiceSpeaker
        Task { @MainActor in
            await speaker.shutdown()
        }
    }

    // MARK: - Fallback Chain Helpers

    public func toggleFallback(id: String) {
        guard let idx = config.fallbackChain.firstIndex(where: { $0.id == id }) else { return }
        config.fallbackChain[idx].enabled.toggle()
        saveConfig()
    }

    public func moveFallback(from sourceIndex: Int, to destinationIndex: Int) {
        guard sourceIndex != destinationIndex,
              config.fallbackChain.indices.contains(sourceIndex),
              config.fallbackChain.indices.contains(destinationIndex) else {
            return
        }
        let item = config.fallbackChain.remove(at: sourceIndex)
        config.fallbackChain.insert(item, at: destinationIndex)
        saveConfig()
    }

    public func addFallback(provider: ProviderKind, model: String) {
        let cleanModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanModel.isEmpty else { return }
        if config.fallbackChain.contains(where: { $0.provider == provider && $0.model == cleanModel }) {
            return
        }
        config.fallbackChain.append(
            ModelFallbackTarget(provider: provider, model: cleanModel, enabled: true)
        )
        saveConfig()
    }

    public func removeFallback(id: String) {
        config.fallbackChain.removeAll { $0.id == id }
        saveConfig()
    }

    public func restoreDefaultFallbacks() {
        config.fallbackChain = ModelFallbackTarget.defaults
        saveConfig()
    }

    // MARK: - Sessions & Workflows

    public func submitOrSteer(text overrideText: String? = nil) {
        let prompt = (overrideText ?? inputText).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return }
        if overrideText == nil {
            inputText = ""
        }

        if let session = activeSession, isRunning {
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
            emergencyStop()
        }
        startSession(goal: workflow.prompt, useFakeDemo: config.provider == .demo)
    }

    public func runSafeDemoPreview() {
        runGuideAnnotationPreview()
    }

    public func runGuideAnnotationPreview() {
        if isRunning {
            emergencyStop()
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
            emergencyStop()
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
    }

    public func deleteWorkflow(id: String) {
        config.workflows.removeAll { $0.id == id }
        saveConfig()
    }

    public func restoreDefaultWorkflows() {
        config.workflows = SavedWorkflow.defaults
        saveConfig()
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
        if let turnTimestamp = lastTurnTimestamp,
           Date().timeIntervalSince(turnTimestamp) > 600,
           pendingQuestion == nil {
            conversationTurns.removeAll()
        }
        lastTurnTimestamp = Date()
        pendingQuestion = nil
        bufferedVoicePreview = ""
        turnFlushTask?.cancel()
        turnFlushTask = nil
        turnAssembler.reset()

        let priorTurns = Array(conversationTurns.suffix(8))
        appendConversationTurn(ConversationTurn(role: .user, text: goal))

        activeTask?.cancel()
        companionClearTask?.cancel()
        pendingConfirmation = nil
        activeFallbackNotice = nil
        isRunning = true
        isPaused = false
        lastPlannedIsAnnotation = false
        statusLabel = "Starting…"
        appendLog("Goal: \(goal)")

        var runConfig = config
        if let forcedMode { runConfig.interactionMode = forcedMode }
        if let forcedReview { runConfig.reviewMode = forcedReview }
        activeRunMode = runConfig.interactionMode
        activeRunReview = runConfig.reviewMode

        let planner: VisionPlannerClient = useFakeDemo
            ? DemoScriptedClient()
            : ProviderFactory.makeClient(config: runConfig, keychain: keychainStore)
        let capturer: ScreenCapturing = useFakeDemo
            ? SyntheticScreenCapture()
            : liveScreenStream
        let driver: DesktopInputDriver = (useFakeDemo || runConfig.reviewMode == .dryRun || runConfig.interactionMode == .guide)
            ? DryRunInputDriver()
            : CoreGraphicsInputDriver()

        let session = AgentSession(
            goal: goal,
            config: runConfig,
            planner: planner,
            capturer: capturer,
            inputDriver: driver,
            learningStore: learningStore,
            conversationContext: priorTurns
        )
        activeSession = session

        let useLiveStream = !useFakeDemo
        activeTask = Task { [weak self] in
            guard let self else { return }
            if useLiveStream {
                try? await self.liveScreenStream.start(
                    maxDimension: 1920,
                    blackoutBundleIDs: runConfig.privacyBlackoutBundleIDs,
                    frameRate: 20
                )
            }
            let consumer = Task {
                for await event in session.events {
                    await MainActor.run {
                        self.handle(event: event)
                    }
                }
            }
            _ = await session.run(autoDenyConfirmations: false)
            _ = await consumer.value
            if useLiveStream {
                await self.liveScreenStream.stop()
            }
            await MainActor.run {
                self.isRunning = false
                self.isPaused = false
                self.pendingConfirmation = nil
                self.activeSession = nil
                self.scheduleCompanionClear()
                if self.isLiveVoiceMode {
                    self.statusLabel = self.pendingQuestion != nil ? "Live Voice · Reply" : "Live Voice…"
                }
            }
        }
    }

    // MARK: - Skydive Live Voice ("Talk to Zeus to Act")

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

    public func startLiveVoiceMode() {
        guard !isLiveVoiceMode else { return }
        if isListeningVoice {
            _ = audioRecorder.stopRecording()
            isListeningVoice = false
        }

        isLiveVoiceMode = true
        isListeningVoice = true
        statusLabel = "Live Voice…"
        appendLog("🎙 Live Voice Active — speak anytime (Ctrl+Space to mute)")
        voiceSpeaker.warmup(config: config)

        if config.voiceEngine == .fishRealtimeCloud {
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

    public func stopLiveVoiceMode() {
        turnFlushTask?.cancel()
        turnFlushTask = nil
        turnAssembler.reset()
        bufferedVoicePreview = ""
        audioRecorder.stopContinuousVAD()
        fishRealtimeClient?.disconnect()
        fishRealtimeClient = nil
        isLiveVoiceMode = false
        isListeningVoice = false
        micLevel = 0
        if !isRunning {
            statusLabel = "Ready"
        }
        appendLog("🎙 Live Voice muted")
    }

    private func startFishRealtimeVoice(apiKey: String) {
        let client = FishRealtimeClient()
        let recorder = self.audioRecorder
        client.onUserTranscript = { [weak self] transcript in
            Task { @MainActor [weak self] in
                self?.processVoiceTranscript(transcript)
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
                self?.micLevel = level
            }
        }
        client.onError = { [weak self] message in
            Task { @MainActor [weak self] in
                self?.appendLog("Fish Realtime: \(message)")
            }
        }
        fishRealtimeClient = client

        let voiceID = config.fishAudioVoiceID.trimmingCharacters(in: .whitespacesAndNewlines)
        let instructions = "You are Zeus, a concise macOS desktop assistant. Acknowledge commands briefly and clearly."

        Task { [weak self] in
            guard let self else { return }
            do {
                try await client.connect(
                    apiKey: apiKey,
                    instructions: instructions,
                    voiceReferenceID: voiceID.isEmpty ? nil : voiceID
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

    private func startLocalContinuousVAD() {
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.audioRecorder.startContinuousVAD(
                    config: VADConfig(),
                    onLevel: { [weak self] level in
                        Task { @MainActor [weak self] in
                            self?.micLevel = level
                        }
                    },
                    onSpeechStart: { [weak self] bargeIn in
                        Task { @MainActor [weak self] in
                            guard let self else { return }
                            self.turnFlushTask?.cancel()
                            self.turnFlushTask = nil
                            self.voiceSpeaker.stop()
                            self.fishRealtimeClient?.interruptOutput()
                            self.isSpeakingVoice = false
                            self.statusLabel = bargeIn ? "Listening (Barge-In)…" : "Listening…"
                        }
                    },
                    onUtteranceReady: { [weak self] url in
                        Task { [weak self] in
                            defer { try? FileManager.default.removeItem(at: url) }
                            await MainActor.run {
                                self?.statusLabel = "Transcribing…"
                            }
                            do {
                                let text = try await VoiceTranscriber.transcribe(audioFileURL: url)
                                await MainActor.run {
                                    self?.processVoiceTranscript(text)
                                }
                            } catch {
                                await MainActor.run {
                                    guard let self else { return }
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
                    self.isLiveVoiceMode = false
                    self.isListeningVoice = false
                    self.micLevel = 0
                    self.statusLabel = "Mic Error"
                    self.appendLog("Mic error: \(error.localizedDescription)")
                }
            }
        }
    }

    public func startVoiceRecording() {
        guard !isListeningVoice else { return }
        voiceSpeaker.stop()
        isListeningVoice = true
        statusLabel = "Listening…"
        Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await self.audioRecorder.startRecording { [weak self] level in
                    Task { @MainActor in
                        self?.micLevel = level
                    }
                }
            } catch {
                await MainActor.run {
                    self.isListeningVoice = false
                    self.statusLabel = "Mic Error"
                    self.appendLog("Mic error: \(error.localizedDescription)")
                }
            }
        }
    }

    public func stopVoiceAndSubmit() {
        guard isListeningVoice else { return }
        isListeningVoice = false
        micLevel = 0
        guard let url = audioRecorder.stopRecording() else { return }
        statusLabel = "Transcribing…"

        Task { [weak self] in
            defer { try? FileManager.default.removeItem(at: url) }
            do {
                let text = try await VoiceTranscriber.transcribe(audioFileURL: url)
                await MainActor.run {
                    guard let self else { return }
                    if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        self.statusLabel = "No speech detected"
                    } else {
                        self.processVoiceTranscript(text)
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

    private func processVoiceTranscript(_ rawText: String) {
        let intent = VoiceIntentRouter.classify(
            rawText,
            isRunning: isRunning,
            isPaused: isPaused,
            hasPendingConfirmation: pendingConfirmation != nil
        )
        handleVoiceIntent(intent)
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
            if let session = activeSession, isRunning, !isPaused {
                Task {
                    await session.pause(reason: "Paused by voice")
                }
            }
            speakUpdate("Paused.")

        case .resume:
            resetTurnAssembly()
            if let session = activeSession, isRunning, isPaused {
                Task {
                    await session.resume()
                }
            }
            speakUpdate("Resumed.")

        case .approveOnce:
            resetTurnAssembly()
            approveConfirmation(sessionWide: false)
            speakUpdate("Allowed.")

        case .approveSession:
            resetTurnAssembly()
            approveConfirmation(sessionWide: true)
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
                hasPendingConfirmation: pendingConfirmation != nil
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
        bufferedVoicePreview = ""
    }

    private func appendConversationTurn(_ turn: ConversationTurn) {
        conversationTurns.append(turn)
        if conversationTurns.count > 12 {
            conversationTurns.removeFirst(conversationTurns.count - 12)
        }
    }

    private func speakUpdate(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let sanitized = VoiceSpeaker.sanitizeForSpeech(trimmed, maxChars: 200)
        if !sanitized.isEmpty {
            lastSpokenText = sanitized
        }
        guard config.voiceSpeakBackEnabled || isLiveVoiceMode else { return }

        if let realtime = fishRealtimeClient, config.voiceEngine == .fishRealtimeCloud {
            Task {
                await realtime.sendAssistantPrompt(trimmed)
            }
            return
        }

        let fishKey = keychainStore.resolveFishAudioAPIKey().apiKey
        voiceSpeaker.speak(trimmed, config: config, fishAPIKey: fishKey)
    }

    // MARK: - Controls

    public func approveConfirmation(sessionWide: Bool) {
        pendingConfirmation = nil
        guard let session = activeSession else { return }
        Task {
            await session.resolveConfirmation(sessionWide ? .allowSession : .allowOnce)
        }
    }

    public func denyConfirmation() {
        pendingConfirmation = nil
        guard let session = activeSession else { return }
        Task {
            await session.resolveConfirmation(.deny)
        }
    }

    public func pauseOrResume() {
        guard let session = activeSession else { return }
        Task {
            if isPaused {
                await session.resume()
            } else {
                await session.pause(reason: "Paused by user")
            }
        }
    }

    public func emergencyStop() {
        pendingConfirmation = nil
        voiceSpeaker.stop()
        fishRealtimeClient?.interruptOutput()
        isSpeakingVoice = false
        Task {
            await liveScreenStream.stop()
        }
        guard let session = activeSession else {
            isRunning = false
            isPaused = false
            statusLabel = isLiveVoiceMode ? "Live Voice…" : "Stopped"
            return
        }
        Task {
            await session.emergencyStop(reason: "Stopped by user (Esc×2)")
        }
    }

    public func handleHumanTakeover() {
        guard isRunning, !isPaused, let session = activeSession else { return }
        Task {
            await session.pause(reason: "Paused — manual mouse/keyboard takeover")
        }
    }

    public func clearAnnotations() {
        for task in annotationExpirationTasks.values {
            task.cancel()
        }
        annotationExpirationTasks.removeAll()
        annotations.removeAll()
        reticleClearTask?.cancel()
        reticleClearTask = nil
        reticleHighlight = nil
        companionClearTask?.cancel()
        companionClearTask = nil
        companionPoint = nil
    }

    public func removeAnnotation(id: String) {
        annotationExpirationTasks[id]?.cancel()
        annotationExpirationTasks.removeValue(forKey: id)
        annotations.removeAll { $0.id == id }
    }

    public func smokeSummaryJSON() async -> String {
        await refreshReadiness()
        let obj: [String: Any] = [
            "ok": true,
            "version": zeusVersion,
            "provider": config.provider.rawValue,
            "model": config.model,
            "interactionMode": config.interactionMode.rawValue,
            "privacyBlackoutCount": config.privacyBlackoutBundleIDs.count,
            "ollamaReachable": ollamaReachable,
            "ollamaVisionModels": ollamaModels.filter(\.supportsVision).map(\.name),
            "freeLLMReachable": freeLLMReachable,
            "whisperReady": whisperStatus.isReady,
            "neuralVoiceReady": neuralVoiceStatus.isLocalNeuralReady,
            "voiceEngine": config.voiceEngine.rawValue,
            "kokoroCached": neuralVoiceStatus.kokoroCached,
            "fishS2Cached": neuralVoiceStatus.fishS2Cached,
            "showVLMCoordinateGrid": config.showVLMCoordinateGrid,
            "deepSeekFastMode": config.deepSeekFastMode,
            "autoFallbackEnabled": config.autoFallbackEnabled,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]),
              let str = String(data: data, encoding: .utf8) else {
            return "{\"ok\":true}"
        }
        return str
    }

    // MARK: - Private Event Handling

    private func handle(event: SessionEvent) {
        switch event {
        case let .started(_, _, mode):
            activeRunMode = mode
            statusLabel = mode == .guide ? "Guiding" : "Running"

        case let .observing(step, _):
            statusLabel = "Observing #\(step)"

        case let .setOfMarksUpdated(elements):
            if config.showSetOfMarksOverlay {
                setOfMarksElements = elements
            } else {
                setOfMarksElements = []
            }

        case let .planned(step, action, _):
            lastPlannedIsAnnotation = (action.toolName == "annotate")
            statusLabel = "Step #\(step): \(action.toolName)"

        case let .resolvedTarget(_, lx, ly, label):
            if config.showCompanionPointer {
                companionClearTask?.cancel()
                companionPoint = CGPoint(x: lx, y: ly)
            }
            guard !lastPlannedIsAnnotation else { break }
            let isDry = (activeRunReview == .dryRun) || (activeRunMode == .guide)
            showReticle(x: lx, y: ly, label: label, isDryRun: isDry, mode: activeRunMode)

        case let .annotated(annotation):
            addAnnotation(annotation)
            appendLog("Highlight: \(annotation.label)")

        case .annotationsCleared:
            for task in annotationExpirationTasks.values {
                task.cancel()
            }
            annotationExpirationTasks.removeAll()
            annotations.removeAll()

        case let .steered(directive):
            if directive.localizedCaseInsensitiveContains("Mode -> Guide")
                || directive.localizedCaseInsensitiveContains("interaction mode to Guide") {
                activeRunMode = .guide
            } else if directive.localizedCaseInsensitiveContains("Mode -> Act")
                || directive.localizedCaseInsensitiveContains("interaction mode to Act") {
                activeRunMode = .act
            }
            appendLog("Steered: \(directive)")

        case let .awaitingConfirmation(step, action, reason):
            statusLabel = "Approval Needed"
            pendingConfirmation = (step, action, reason)
            speakUpdate("Approval needed to \(action.summary). Say yes to allow, or no to deny.")

        case let .dryRunPreview(_, action, lx, ly, _):
            statusLabel = "Dry Run"
            if let lx, let ly {
                if config.showCompanionPointer {
                    companionClearTask?.cancel()
                    companionPoint = CGPoint(x: lx, y: ly)
                }
                showReticle(x: lx, y: ly, label: action.summary, isDryRun: true, mode: activeRunMode)
            }
            appendLog("Dry Run: \(action.summary)")

        case let .executing(_, action):
            statusLabel = "Acting: \(action.toolName)"

        case let .stepCompleted(step, summary, _, durationMs):
            appendLog("#\(step) (\(durationMs)ms): \(summary)")

        case let .paused(reason):
            isPaused = true
            statusLabel = "Paused"
            appendLog("Paused: \(reason)")
            if !reason.localizedCaseInsensitiveContains("manual mouse") {
                speakUpdate(reason)
            }

        case .resumed:
            isPaused = false
            statusLabel = "Running"
            appendLog("Resumed")

        case let .stopped(reason):
            isRunning = false
            isPaused = false
            statusLabel = isLiveVoiceMode ? "Live Voice…" : "Stopped"
            appendLog("Stopped: \(reason)")
            scheduleCompanionClear()

        case let .learned(summary):
            appendLog("🧠 \(summary)")

        case let .spoke(utterance):
            appendLog("🔊 \(utterance)")
            speakUpdate(utterance)

        case let .askedUser(question):
            isRunning = false
            isPaused = false
            pendingQuestion = question
            statusLabel = isLiveVoiceMode ? "Live Voice · Reply" : "Waiting for reply"
            appendConversationTurn(ConversationTurn(role: .assistant, text: question, isQuestion: true))
            appendLog("? \(question)")
            speakUpdate(question)
            scheduleCompanionClear()

        case let .fallbackActivated(from, to, reason):
            let notice = "\(from) → \(to) (\(reason))"
            activeFallbackNotice = notice
            appendLog("↻ Fallback: \(notice)")
            fallbackClearTask?.cancel()
            fallbackClearTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(7000))
                guard !Task.isCancelled else { return }
                self?.activeFallbackNotice = nil
            }

        case let .completed(summary):
            isRunning = false
            isPaused = false
            statusLabel = isLiveVoiceMode ? "Live Voice…" : "Done"
            appendConversationTurn(ConversationTurn(role: .assistant, text: summary, isQuestion: false))
            appendLog("✓ \(summary)")
            speakUpdate(summary)
            scheduleCompanionClear()

        case let .failed(error):
            isRunning = false
            isPaused = false
            statusLabel = "Error"
            appendConversationTurn(ConversationTurn(role: .assistant, text: "Error: \(error)", isQuestion: false))
            appendLog("✗ \(error)")
            scheduleCompanionClear()
        }
    }

    private func scheduleCompanionClear() {
        companionClearTask?.cancel()
        guard companionPoint != nil else { return }
        companionClearTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(2200))
            guard !Task.isCancelled else { return }
            self?.companionPoint = nil
        }
    }

    private func addAnnotation(_ annotation: ScreenAnnotation) {
        annotationExpirationTasks[annotation.id]?.cancel()
        annotations.removeAll { $0.id == annotation.id }
        annotations.append(annotation)
        if annotations.count > 12 {
            let overflow = annotations.count - 12
            for evicted in annotations.prefix(overflow) {
                annotationExpirationTasks[evicted.id]?.cancel()
                annotationExpirationTasks.removeValue(forKey: evicted.id)
            }
            annotations.removeFirst(overflow)
        }
        guard annotation.ttlSeconds > 0 else { return }
        let id = annotation.id
        let delayMs = max(250, Int((annotation.ttlSeconds * 1000.0).rounded()))
        annotationExpirationTasks[id] = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(delayMs))
            guard !Task.isCancelled else { return }
            self?.removeAnnotation(id: id)
        }
    }

    private func showReticle(
        x: Double,
        y: Double,
        label: String,
        isDryRun: Bool,
        mode: InteractionMode = .act
    ) {
        reticleHighlight = ReticleHighlight(
            logicalX: x,
            logicalY: y,
            label: label,
            isDryRun: isDryRun,
            mode: mode
        )
        reticleClearTask?.cancel()
        let clearDelayMs = isDryRun ? 2400 : 1600
        reticleClearTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(clearDelayMs))
            guard !Task.isCancelled else { return }
            self?.reticleHighlight = nil
        }
    }

    private func appendLog(_ text: String) {
        stepLogs.append(text)
        if stepLogs.count > 40 {
            stepLogs.removeFirst(stepLogs.count - 40)
        }
    }
}
