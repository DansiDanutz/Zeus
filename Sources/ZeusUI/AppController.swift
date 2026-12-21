import AppKit
import CoreGraphics
import Foundation
import ZeusBrain
import ZeusCore
import ZeusDesktop
import ZeusVoice

import AVFoundation

public struct ZeroKeyBackendSuggestion: Sendable, Equatable {
    public let provider: ProviderKind
    public let model: String
    public let displayLabel: String

    public init(provider: ProviderKind, model: String, displayLabel: String) {
        self.provider = provider
        self.model = model
        self.displayLabel = displayLabel
    }
}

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
    @Published public var config: ZeusConfig {
        didSet { refreshTakeoverGuardActivation() }
    }
    @Published public var permissions: PermissionStatus
    @Published public var ollamaReachable: Bool = false
    @Published public var ollamaModels: [OllamaModelInfo] = []
    @Published public var freeLLMReachable: Bool = false
    @Published public var freeLLMModels: [String] = []
    @Published public var lmStudioReachable: Bool = false
    @Published public var lmStudioModels: [String] = []
    @Published public var whisperStatus: WhisperStatus
    @Published public var neuralVoiceStatus: NeuralVoiceStatus
    @Published public var readiness: ReadinessReport?

    @Published public var inputText: String = ""
    @Published public var statusLabel: String = "Ready"
    @Published public var isRunning: Bool = false {
        didSet { refreshTakeoverGuardActivation() }
    }
    @Published public var isPaused: Bool = false {
        didSet { refreshTakeoverGuardActivation() }
    }
    @Published public var isListeningVoice: Bool = false
    @Published public var isLiveVoiceMode: Bool = false {
        didSet {
            voiceSession.syncLiveVoice(isLiveVoiceMode)
            refreshTakeoverGuardActivation()
        }
    }
    /// True only while the Fish Live 3 Duplex conversation backend is active.
    /// Talk mode is audio-only conversation; it captures no screens and exposes no desktop tools.
    /// Write through `setFishTalkActive(_:)` so `voiceSession` stays in step.
    @Published public private(set) var isFishTalkModeActive: Bool = false
    /// Voice mode and the generations that invalidate stale voice callbacks.
    private var voiceSession = VoiceSessionStateMachine()
    @Published public var isSpeakingVoice: Bool = false
    @Published public var lastSpokenText: String = ""
    @Published public var liveReplyText: String = ""
    private var liveReplyTurnSealed: Bool = true
    private var liveInputTurnSealed: Bool = true
    private var hasPendingLiveReplyTurn: Bool = false
    private var hasPendingLiveInputTurn: Bool = false
    @Published public var micLevel: Float = 0.0
    @Published public var micLevelSamples: [Float] = Array(repeating: 0.0, count: 28)
    @Published public var livePartialTranscript: String = ""
    @Published public var liveActionVerb: String = ""
    @Published public var isShowingDonePill: Bool = false
    @Published public var donePillMessage: String = "Done"
    @Published public var isPillHovered: Bool = false
    @Published public var isInputFocused: Bool = false
    @Published public var isHistoryDrawerOpen: Bool = false
    @Published public var stepLogs: [String] = []
    @Published public var isActivityExpanded: Bool = false
    private var liveConfirmation: (id: UUID, continuation: CheckedContinuation<Bool, Never>)? {
        didSet { refreshTakeoverGuardActivation() }
    }
    @Published public var pendingConfirmation: (step: Int, action: DesktopAction, reason: String)? {
        didSet { refreshTakeoverGuardActivation() }
    }
    @Published public var pendingReview: (step: Int, milliseconds: Int, deadline: Date)? {
        didSet { refreshTakeoverGuardActivation() }
    }
    @Published public var reticleHighlight: ReticleHighlight?
    @Published public var annotations: [ScreenAnnotation] = []
    @Published public var inkCanvas = InkCanvasState()
    @Published public var isHistoryConsoleOpen: Bool = false {
        didSet { historyConsoleController.update(\.isOpen, to: isHistoryConsoleOpen) }
    }
    @Published public var historyConsoleSessions: [HistorySessionSummary] = [] {
        didSet { historyConsoleController.update(\.sessions, to: historyConsoleSessions) }
    }
    @Published public var historyConsoleQuery: String = "" {
        didSet { historyConsoleController.setQuery(historyConsoleQuery) }
    }
    @Published public var historyConsoleSelectedID: String? {
        didSet { historyConsoleController.update(\.selectedID, to: historyConsoleSelectedID) }
    }
    @Published public var historyConsoleTranscript: SessionTranscript? {
        didSet { historyConsoleController.update(\.transcript, to: historyConsoleTranscript) }
    }
    @Published public var historyConsoleReplayIndex: Int? {
        didSet { historyConsoleController.update(\.replayIndex, to: historyConsoleReplayIndex) }
    }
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
    @Published public var lastAnswerCardText: String?
    @Published public var availableAudioInputs: [AudioInputDevice] = []
    @Published public var dexterStatusMessage: String?
    @Published public var isTestingDexter: Bool = false
    @Published public var updateStatus: UpdateCheckStatus = .idle
    @Published public var lastUpdateErrorMessage: String?
    @Published public var isConfirmationAllowArmed: Bool = false
    @Published public var helperAgentStatus: HelperAgentStatus = HelperAgentStatus(
        serviceState: .notFound,
        reachable: false
    )
    @Published public var helperHotkeysActive: Bool = false
    private var helperStatusGeneration: UInt64 = 0
    @Published public var remoteDesktopInfo: RemoteDesktopConnectionInfo?
    @Published public var remoteDesktopStatus: RemoteDesktopServer.Status?
    @Published public var remoteDesktopError: String?
    @Published public var configSaveError: String?
    @Published public var movieExportMessage: String? {
        didSet { historyConsoleController.update(\.movieExportMessage, to: movieExportMessage) }
    }
    @Published public var decision2SpentTodayUSD: Double = 0.0
    @Published public var decision2KeyPresent: Bool = false
    @Published public var fishVoiceLibrary: FishVoiceLibrary? = nil
    @Published public var isLoadingFishVoices: Bool = false
    @Published public var isSettingUpFishAgent: Bool = false
    @Published public var fishAgentStatusMessage: String? = nil
    @Published public var pendingWorkflowSuggestions: [WorkflowSuggestion] = []
    @Published public var readyFallbackSuggestion: ZeroKeyBackendSuggestion? = nil
    @Published public var activeLaneCount: Int = 0
    @Published public var gazeCalibrationSummary: String = GazeTracker.shared.calibrationSummary

    private var activeLanes: [String: (session: AgentSession, task: Task<Void, Never>, useLiveStream: Bool)] = [:] {
        didSet { refreshTakeoverGuardActivation() }
    }
    private var lanePolicy = LanePromptPolicy()
    private var pausedLaneIDs: Set<String> {
        get { lanePolicy.pausedLaneIDs }
        set {
            lanePolicy.pausedLaneIDs = newValue
            refreshTakeoverGuardActivation()
        }
    }
    private var relativeScrollMemory = RelativeScrollMemory()
    private(set) var glideScrollTask: Task<Void, Never>? {
        didSet { refreshTakeoverGuardActivation() }
    }
    static let glideScrollMaximumDuration: Duration = .seconds(120)
    private var earlyLaunchedAppInUtterance: String?
    private var otherMicMonitorTask: Task<Void, Never>?
    private var gazeCalibrationWindowController: GazeCalibrationWindowController?

    /// 60fps flying lightning-drop companion model (0% idle CPU when hidden/done).
    public let buddy = ZeusBuddyModel()

    public var onAgentActiveChanged: ((Bool) -> Void)?
    public var onDrawingVisibilityChanged: ((Bool) -> Void)?
    public var onSnapHUDToCenter: (() -> Void)?
    public var onResignHUDFocus: (() -> Void)?
    public var onSpatialTargetUpdated: ((CGPoint?) -> Void)?
    public var onRequestOpenHistoryConsole: (() -> Void)?

    /// Decoupled Lane 2 integration hooks (LiveSpeechRecognizer & ZeusSoundCues).
    public var startExternalLiveSpeechHandler: (() async throws -> Void)?
    public var stopExternalLiveSpeechHandler: (() -> Void)?
    public var playCueHandler: ((String) -> Void)?
    public var decision2SpeechClassifier: (@Sendable (_ transcript: String, _ isRunning: Bool, _ hasPendingConfirmation: Bool, _ threshold: Double) async -> SpeechDecision?)?
    public var frontmostAppPIDProvider: () -> pid_t? = {
        NSWorkspace.shared.frontmostApplication?.processIdentifier
    }
    public var activateAppHandler: (pid_t) -> Bool = { pid in
        guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else {
            return false
        }
        return app.activate(options: [])
    }
    public var openApplicationForRelaunchHandler: ((URL, @escaping @Sendable (Error?) -> Void) -> Void)?

    public let configStore: ConfigStore
    public let keychainStore: KeychainStore
    public let learningStore: SelfLearningStore
    private let updater: ZeusUpdater
    private let historyConsoleController: HistoryConsoleController
    private var overlayIPCReceiver: OverlayIPCReceiver?
    private let audioRecorder = AudioRecorder()
    private let voiceSpeaker = VoiceSpeaker()
    private let livePCMPlayer = StreamingPCMPlayer()
    private let liveSpeechRecognizer = LiveSpeechRecognizer()
    private let soundCues = ZeusSoundCues()
    private let liveScreenStream = LiveScreenStream(ringCapacity: 16)
    private var fishRealtimeClient: FishRealtimeClient?
    private var liveCoordinator: LiveMultimodalCoordinator? {
        didSet { refreshTakeoverGuardActivation() }
    }
    private var isLiveCoordinatorActing: Bool = false {
        didSet { refreshTakeoverGuardActivation() }
    }
    private var liveMultimodalBackendReady: Bool = false
    private var liveMultimodalBackendName: String = ""

    var hasLiveCoordinatorForTesting: Bool { liveCoordinator != nil }
    var isLiveCoordinatorActingForTesting: Bool { isLiveCoordinatorActing }

    /// Test seam: attaches a duplex coordinator without opening a socket or the microphone.
    func installLiveCoordinatorForTesting(_ coordinator: LiveMultimodalCoordinator) {
        liveCoordinator = coordinator
    }

    func setLiveCoordinatorActingForTesting(_ acting: Bool) {
        isLiveCoordinatorActing = acting
    }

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

    private func syncAggregatePausedState() {
        isPaused = LanePromptPolicy.aggregateIsPaused(activeLaneIDs: activeLanes.keys, pausedLaneIDs: pausedLaneIDs)
    }

    /// See `VoiceSessionStateMachine.effectiveHardwareAECEnabled(config:forceAudioPlayback:)`.
    public static func effectiveHardwareAECEnabled(config: ZeusConfig) -> Bool {
        VoiceSessionStateMachine.effectiveHardwareAECEnabled(config: config)
    }
    private var livePCMContinuation: AsyncStream<Data>.Continuation?
    private var liveSocketTask: Task<Void, Never>?
    private var remoteDesktopSession: RemoteDesktopSession?
    private var remoteDesktopConfigSignature: String?
    private var remoteDesktopGeneration: UInt64 = 0
    private var decisionUtteranceEpoch: UInt64 = 0
    private lazy var decisionClassifierSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 1.5
        configuration.timeoutIntervalForResource = 2.5
        return URLSession(configuration: configuration)
    }()

    private(set) var confirmationOwner: AgentSession? {
        didSet { refreshTakeoverGuardActivation() }
    }
    private var reviewOwner: AgentSession? {
        didSet { refreshTakeoverGuardActivation() }
    }
    private var queuedConfirmations: [(session: AgentSession, event: SessionEvent)] = []
    private var activeSession: AgentSession?
    private var activeTask: Task<Void, Never>?
    private var reticleClearTask: Task<Void, Never>?
    private var companionClearTask: Task<Void, Never>?
    private var fallbackClearTask: Task<Void, Never>?
    private var turnFlushTask: Task<Void, Never>?
    private var donePillResetTask: Task<Void, Never>?
    private var hoverExitTask: Task<Void, Never>?
    private var turnAssembler = VoiceTurnAssembler()
    private var partialClauseDetector = StablePartialClauseDetector()
    private var speculativeTask: Task<Void, Never>?
    private var parkedPreplan: SpeculativePreplan?
    private var parkedPrefetchedFrame: CapturedFrame?
    private var voiceInterruptionEpoch: UInt64 = 0
    private var lastTurnTimestamp: Date?
    private var lastResolvedTargetPoint: CGPoint?
    private var annotationExpirationTasks: [String: Task<Void, Never>] = [:]
    private var activeRunMode: InteractionMode = .act
    private var activeRunReview: ReviewMode = .safe
    private var lastPlannedIsAnnotation: Bool = false
    private var externalLiveSpeechActive: Bool = false
    private var warmedLocalGrounderModel: String?
    private var updateOperationEpoch: UInt64 = 0
    private var isInstallingUpdate: Bool = false
    private var companionOwnershipToken: UInt64 = 0
    private var confirmationAppearedAt: ContinuousClock.Instant?
    private var confirmationArmTask: Task<Void, Never>?
    private var reviewClearTask: Task<Void, Never>?
    private var preConfirmationFrontmostPID: pid_t?
    private var lastExternalFrontmostPID: pid_t?

    public init(
        configStore: ConfigStore = ConfigStore(),
        keychainStore: KeychainStore = KeychainStore(),
        learningStore: SelfLearningStore = SelfLearningStore(),
        updater: ZeusUpdater = ZeusUpdater(),
        historyStore: HistoryStore = HistoryStore()
    ) {
        self.configStore = configStore
        self.keychainStore = keychainStore
        self.learningStore = learningStore
        self.updater = updater
        let historyModel = HistoryConsoleModel(store: historyStore)
        let sqliteHistory = HistoryIndex(transcriptDirectory: historyStore.directory, backend: .sqlite)
        self.historyConsoleController = HistoryConsoleController(
            sessionsDirectory: { historyStore.directory },
            moviesDirectory: {
                FileManager.default.homeDirectoryForCurrentUser
                    .appendingPathComponent("Movies/Zeus", isDirectory: true)
            },
            sessions: { backend, query, limit in
                guard backend == .sqlite else { return historyModel.sessions(query: query, limit: limit) }
                let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? sqliteHistory.recent(limit: limit) : sqliteHistory.search(trimmed, limit: limit)
            },
            transcript: historyStore.transcript(sessionID:),
            reindex: { directory in
                try HistoryIndex(transcriptDirectory: directory, backend: .sqlite).reindex(force: true)
            },
            exportMovie: { try await SessionMovieExporter.export($0) }
        )
        self.config = configStore.load()
        self.permissions = PermissionInspector.currentStatus()
        self.whisperStatus = VoiceTranscriber.inspectStatus()
        self.neuralVoiceStatus = LocalMLXVoiceBackend.inspectStatus(
            fishCloudKeyPresent: keychainStore.resolveFishAudioAPIKey(allowInteractiveUI: false).isPresent
        )
        self.readiness = nil
        self.availableAudioInputs = AudioDeviceDiscovery.inputDevices()
        historyConsoleController.configuration = { [weak self] in self?.config ?? ZeusConfig() }
        historyConsoleController.onStateChange = { [weak self] state in
            self?.mirrorHistoryConsoleState(state)
        }

        let recorder = self.audioRecorder
        self.livePCMPlayer.setOnSpeakingChanged { [weak self] speaking in
            recorder.setSpeakerActive(speaking)
            Task { @MainActor [weak self] in
                self?.isSpeakingVoice = speaking
            }
        }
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

        // Wire Lane 2 LiveSpeechRecognizer + ZeusSoundCues into Lane 3 hooks.
        self.liveSpeechRecognizer.onLevel = { [weak self] level in
            self?.handleLiveAudioLevel(level)
        }
        self.liveSpeechRecognizer.onPartialTranscript = { [weak self] text in
            self?.handleLivePartialTranscript(text)
        }
        self.liveSpeechRecognizer.onFinalUtterance = { [weak self] text in
            self?.handleLiveUtterance(text)
        }
        self.liveSpeechRecognizer.onFallbackRequired = { [weak self] reason in
            guard let self, self.isLiveVoiceMode else { return }
            self.externalLiveSpeechActive = false
            self.appendLog("Live on-device speech unavailable (\(reason)) — falling back to local VAD.")
            self.startLocalContinuousVAD()
        }
        self.startExternalLiveSpeechHandler = { [weak self] in
            guard let self else { return }
            await self.liveSpeechRecognizer.start(
                inputDeviceUID: self.config.voiceInputDeviceUID,
                enableHardwareAEC: Self.effectiveHardwareAECEnabled(config: self.config)
            )
        }
        self.stopExternalLiveSpeechHandler = { [weak self] in
            self?.liveSpeechRecognizer.stop()
        }
        self.playCueHandler = { [weak self] kind in
            guard let self else { return }
            switch kind {
            case "listen_start": self.soundCues.play(.listenStart)
            case "listen_stop": self.soundCues.play(.listenEnd)
            case "action_click", "done": self.soundCues.play(.actionLanded)
            case "confirm": self.soundCues.play(.confirmNeeded)
            case "error": self.soundCues.play(.error)
            default: break
            }
        }

        let warmBaseURL = self.config.resolvedBaseURL()
        Task {
            await WarmHTTPTransport.prewarm(baseURL: warmBaseURL)
        }
        if self.config.preferParakeetSTT && ParakeetTranscriber.isInstalled() {
            Task(priority: .utility) {
                _ = await ParakeetTranscriber.shared.warmUp()
            }
        }
    }

    // MARK: - Skydive Pill Layout & Interaction State

    public var hasExpandedSheet: Bool {
        pendingQuestion != nil
            || pendingConfirmation != nil
            || !liveReplyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || isHistoryDrawerOpen
    }

    /// Accumulates verbatim streaming speech/caption deltas across a single turn without
    /// corrupting subword token boundaries or legitimate repeated tokens.
    public static func mergeStreamingText(current: String, incoming: String, turnSealed: Bool) -> String {
        guard !incoming.isEmpty else { return current }
        if turnSealed || current.isEmpty {
            let trimmedLeading = String(incoming.drop(while: { $0.isWhitespace || $0.isNewline }))
            guard !trimmedLeading.isEmpty else { return current }
            return String(trimmedLeading.prefix(1_200))
        }
        return String((current + incoming).prefix(1_200))
    }

    public func receiveLiveInputTranscript(_ chunk: String) {
        if liveInputTurnSealed && chunk.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return
        }
        if isFishTalkModeActive {
            let normalized = chunk.lowercased()
                .components(separatedBy: CharacterSet.alphanumerics.inverted)
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            if ["act mode", "switch to act", "switch to act mode", "turn on act mode"].contains(normalized) {
                leaveFishTalkModeForActVoice()
                return
            }
            if ["exit talk mode", "end talk mode", "leave talk mode", "stop talking"].contains(normalized) {
                stopLiveVoiceMode()
                return
            }
        }
        let merged = Self.mergeStreamingText(
            current: livePartialTranscript,
            incoming: chunk,
            turnSealed: liveInputTurnSealed
        )
        guard !merged.isEmpty else { return }
        liveInputTurnSealed = false
        hasPendingLiveInputTurn = true
        liveReplyTurnSealed = true
        livePartialTranscript = merged
        lastHeardTranscript = merged.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func receiveLiveCaptionChunk(_ chunk: String) {
        if liveReplyTurnSealed && chunk.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return
        }
        let merged = Self.mergeStreamingText(
            current: liveReplyText,
            incoming: chunk,
            turnSealed: liveReplyTurnSealed
        )
        guard !merged.isEmpty else { return }
        liveReplyTurnSealed = false
        hasPendingLiveReplyTurn = true
        liveInputTurnSealed = true
        liveReplyText = merged
        lastSpokenText = merged
    }

    /// Displays a complete `say(text)` banner without deduplicating streaming caption deltas.
    public func receiveLiveBanner(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let banner = String(trimmed.prefix(1_200))
        let updated: String
        if liveReplyTurnSealed || liveReplyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            updated = banner
        } else if liveReplyText.trimmingCharacters(in: .whitespacesAndNewlines) == banner || liveReplyText.hasSuffix(banner) {
            updated = liveReplyText
        } else {
            let sep = (liveReplyText.last?.isWhitespace == true) ? "" : "\n"
            updated = String((liveReplyText + sep + banner).prefix(1_200))
        }
        liveReplyTurnSealed = false
        hasPendingLiveReplyTurn = true
        liveInputTurnSealed = true
        liveReplyText = updated
        lastSpokenText = updated
    }

    public func finishLiveReplyTurn() {
        let hadPendingReply = hasPendingLiveReplyTurn
        let hadPendingInput = hasPendingLiveInputTurn
        liveReplyTurnSealed = true
        liveInputTurnSealed = true
        hasPendingLiveReplyTurn = false
        guard hadPendingReply else { return }
        let sealedText = liveReplyText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sealedText.isEmpty else { return }
        appendLog("🗣 \"\(sealedText)\"")
        if hadPendingInput {
            hasPendingLiveInputTurn = false
            let heard = lastHeardTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
            if !heard.isEmpty {
                appendConversationTurn(ConversationTurn(role: .user, text: heard))
            }
        }
        appendConversationTurn(ConversationTurn(role: .assistant, text: sealedText))
    }

    public func dismissLiveReply() {
        liveReplyText = ""
        liveReplyTurnSealed = true
        hasPendingLiveReplyTurn = false
    }

    public var isPillExpandedIdle: Bool {
        isPillHovered
            || isInputFocused
            || hasExpandedSheet
            || !inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var preferredPillWidth: CGFloat {
        if hasExpandedSheet {
            return 410
        }
        if isListeningVoice || isLiveVoiceMode {
            return 404
        }
        if isRunning {
            return (isPillHovered || isInputFocused) ? 410 : 384
        }
        if isShowingDonePill {
            return 276
        }
        return isPillExpandedIdle ? 410 : 276
    }

    public func setPillHovered(_ hovering: Bool) {
        hoverExitTask?.cancel()
        hoverExitTask = nil
        if hovering {
            if !isPillHovered {
                isPillHovered = true
            }
        } else {
            hoverExitTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(220))
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    self?.isPillHovered = false
                }
            }
        }
    }

    public func setPillFocused(_ focused: Bool) {
        if isInputFocused != focused {
            isInputFocused = focused
        }
    }

    public func toggleHistoryDrawer() {
        isHistoryDrawerOpen.toggle()
    }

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

    private func cancelSpeculativePreplan(resetDetector: Bool = true) {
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

    public func setGazeTrackingEnabled(_ enabled: Bool) {
        config.gazeTrackingEnabled = enabled
        saveConfig()
        if enabled {
            Task {
                let ok = await GazeTracker.shared.start()
                await MainActor.run {
                    self.gazeCalibrationSummary = GazeTracker.shared.calibrationSummary
                    if !ok {
                        self.config.gazeTrackingEnabled = false
                        self.saveConfig()
                        self.appendLog("Camera permission unavailable — eye-tracking gaze hint disabled.")
                    }
                }
            }
        } else {
            GazeTracker.shared.stop()
            gazeCalibrationSummary = GazeTracker.shared.calibrationSummary
        }
    }

    public func openGazeCalibration() {
        Task { [weak self] in
            if !GazeTracker.shared.isRunning {
                let ok = await GazeTracker.shared.start()
                guard ok else {
                    await MainActor.run {
                        self?.appendLog("Camera permission unavailable — grant Camera access to calibrate eye-tracking.")
                    }
                    return
                }
            }
            await MainActor.run {
                guard let self else { return }
                self.config.gazeTrackingEnabled = true
                self.saveConfig()
                let wc = GazeCalibrationWindowController { [weak self] summary in
                    Task { @MainActor [weak self] in
                        self?.gazeCalibrationSummary = summary
                        self?.gazeCalibrationWindowController = nil
                        self?.appendLog("👁 Gaze calibration updated: \(summary)")
                    }
                }
                self.gazeCalibrationWindowController = wc
                wc.show()
            }
        }
    }

    public func resetGazeCalibration() {
        GazeTracker.shared.resetCalibration()
        gazeCalibrationSummary = GazeTracker.shared.calibrationSummary
        appendLog("👁 Gaze calibration cleared.")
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

    // MARK: - Readiness & Config

    public func refreshReadiness(allowKeychain: Bool = true) async {
        permissions = PermissionInspector.currentStatus()
        whisperStatus = VoiceTranscriber.inspectStatus()
        let store = keychainStore
        let currentConfig = config
        let currentProvider = currentConfig.provider
        async let fishCredTask = store.resolveFishAudioAPIKeyBounded(allowKeychain: allowKeychain)
        async let freeLLMCredTask = store.resolveCredentialBounded(for: .freellmapi, allowKeychain: allowKeychain)
        async let credTask = store.resolveCredentialBounded(for: currentProvider, allowKeychain: allowKeychain)
        async let geminiCredTask = store.resolveCredentialBounded(for: .gemini, allowKeychain: allowKeychain)
        async let openAICredTask = store.resolveCredentialBounded(for: .openai, allowKeychain: allowKeychain)
        let (fishCred, freeLLMCred, cred, fetchedGeminiCred, fetchedOpenAICred) = await (
            fishCredTask, freeLLMCredTask, credTask, geminiCredTask, openAICredTask
        )
        let geminiCred = currentProvider == .gemini ? cred : fetchedGeminiCred
        let openAICred = currentProvider == .openai ? cred : fetchedOpenAICred
        decision2KeyPresent = geminiCred.isPresent
        let fishKeyPresent = fishCred.isPresent
        let freeLLMKey = freeLLMCred.apiKey
        neuralVoiceStatus = LocalMLXVoiceBackend.inspectStatus(fishCloudKeyPresent: fishKeyPresent)
        if let chosenLive = Self.resolveLiveMultimodalProvider(
            config: currentConfig,
            hasGeminiKey: geminiCred.apiKey != nil,
            hasOpenAIKey: openAICred.apiKey != nil
        ) {
            liveMultimodalBackendReady = true
            liveMultimodalBackendName = chosenLive == .gemini ? "Gemini Live" : "OpenAI Realtime"
        } else {
            liveMultimodalBackendReady = false
            liveMultimodalBackendName = ""
        }

        async let ollamaDiscovery = OllamaDiscovery.discover()
        async let lmStudioDiscovery = LMStudioDiscovery.discover()
        async let freeLLMDiscovery = FreeLLMAPIDiscovery.discover(
            baseURL: ProviderKind.freellmapi.defaultBaseURL,
            apiKey: freeLLMKey
        )
        let helperGen = nextHelperStatusGeneration()
        async let helperStatusTask = Task.detached(priority: .utility) {
            HelperAgentManager.status()
        }.value
        let (ollama, lmStudio, freeLLM, helperStatus) = await (ollamaDiscovery, lmStudioDiscovery, freeLLMDiscovery, helperStatusTask)
        ollamaReachable = ollama.reachable
        ollamaModels = ollama.models
        lmStudioReachable = lmStudio.reachable
        lmStudioModels = lmStudio.models
        freeLLMReachable = freeLLM.reachable
        freeLLMModels = freeLLM.models
        applyHelperAgentStatus(helperStatus, generation: helperGen)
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

        if config.provider.requiresAPIKey && !cred.isPresent {
            async let claudeReady = ClaudeCodeCLIClient.isAuthenticatedReady()
            async let codexReady = ChatGPTCodexCLIClient.isAuthenticatedReady()
            let (isClaudeReady, isCodexReady) = await (claudeReady, codexReady)
            readyFallbackSuggestion = Self.selectZeroKeyBackend(
                freeLLMReachable: freeLLM.reachable,
                freeLLMModels: freeLLM.models,
                claudeCLIReady: isClaudeReady,
                codexCLIReady: isCodexReady,
                ollamaReachable: ollama.reachable,
                ollamaModels: ollama.models
            )
        } else {
            readyFallbackSuggestion = nil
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
            ready: problems.isEmpty,
            readyFallbackBackend: readyFallbackSuggestion?.displayLabel
        )
        readiness = report
        try? ReadinessStore.write(report)
        decision2SpentTodayUSD = await Decision2DailyBudget.shared.currentSpentUSD()
        refreshWorkflowSuggestions()
        if ollama.reachable {
            prewarmLocalGrounderIfEnabled()
        }
    }

    public static func selectZeroKeyBackend(
        freeLLMReachable: Bool,
        freeLLMModels: [String],
        claudeCLIReady: Bool,
        codexCLIReady: Bool,
        ollamaReachable: Bool,
        ollamaModels: [OllamaModelInfo]
    ) -> ZeroKeyBackendSuggestion? {
        if freeLLMReachable && !freeLLMModels.isEmpty {
            let preferred = freeLLMModels.contains("auto:free-first") ? "auto:free-first" : freeLLMModels[0]
            return ZeroKeyBackendSuggestion(provider: .freellmapi, model: preferred, displayLabel: "FreeLLMAPI")
        }
        if claudeCLIReady {
            return ZeroKeyBackendSuggestion(
                provider: .claudeCodeCLI,
                model: ProviderKind.claudeCodeCLI.defaultModel,
                displayLabel: "Claude Code CLI"
            )
        }
        if codexCLIReady {
            return ZeroKeyBackendSuggestion(
                provider: .chatgptCLI,
                model: ProviderKind.chatgptCLI.defaultModel,
                displayLabel: "Codex CLI"
            )
        }
        if ollamaReachable, let visionModel = ollamaModels.first(where: \.supportsVision) {
            return ZeroKeyBackendSuggestion(
                provider: .ollama,
                model: visionModel.name,
                displayLabel: "Ollama (\(visionModel.name))"
            )
        }
        return nil
    }

    public func switchToReadyFallbackBackend() {
        guard let suggestion = readyFallbackSuggestion else { return }
        config.provider = suggestion.provider
        config.model = suggestion.model
        config.customBaseURL = ""
        saveConfig()
        appendLog("Switched to ready zero-key backend: \(suggestion.displayLabel) (\(suggestion.model))")
        Task { [weak self] in
            await self?.refreshReadiness()
        }
    }

    public func refreshDecision2Status(allowKeychain: Bool = true) async {
        decision2SpentTodayUSD = await Decision2DailyBudget.shared.currentSpentUSD()
        decision2KeyPresent = await keychainStore.resolveCredentialBounded(
            for: .gemini,
            allowKeychain: allowKeychain
        ).isPresent
    }

    public func refreshWorkflowSuggestions() {
        pendingWorkflowSuggestions = learningStore.pendingWorkflowSuggestions(
            existingWorkflows: config.workflows
        )
    }

    public func promoteWorkflowSuggestion(_ suggestion: WorkflowSuggestion) {
        addWorkflow(
            name: suggestion.name,
            prompt: suggestion.goalPattern,
            mode: config.interactionMode,
            reviewMode: nil
        )
        appendLog("Promoted repeated playbook to Saved Workflow: \(suggestion.name)")
    }

    public func setupFishLive3Agent() async {
        guard let apiKey = keychainStore.resolveFishAudioAPIKey().apiKey, !apiKey.isEmpty else {
            fishAgentStatusMessage = "Error: Save a Fish Audio API key first."
            return
        }
        isSettingUpFishAgent = true
        defer { isSettingUpFishAgent = false }
        let voiceID = config.fishAudioVoiceID.trimmingCharacters(in: .whitespacesAndNewlines)
        let systemPrompt = "You are Zeus, a fast macOS desktop assistant. Listen silently, call client tools for actions, and never invent tool outcomes."
        do {
            let agentID = try await FishAgentClient().setupPrivateAgent(
                apiKey: apiKey,
                voiceID: voiceID.isEmpty ? "clara" : voiceID,
                systemPrompt: systemPrompt
            )
            config.fishAgentID = agentID
            saveConfig()
            fishAgentStatusMessage = "Private Live 3 agent ready (\(agentID))."
            appendLog("Fish Live 3 private agent configured: \(agentID)")
        } catch {
            fishAgentStatusMessage = "Error: \(error.localizedDescription)"
        }
    }

    public func refreshFishVoiceLibrary() async {
        guard let apiKey = keychainStore.resolveFishAudioAPIKey().apiKey, !apiKey.isEmpty else {
            fishAgentStatusMessage = "Error: Save a Fish Audio API key first."
            return
        }
        isLoadingFishVoices = true
        defer { isLoadingFishVoices = false }
        do {
            let lib = try await FishAgentClient().fetchVoiceLibrary(apiKey: apiKey)
            fishVoiceLibrary = lib
            fishAgentStatusMessage = "Loaded \(lib.mine.count) cloned + \(lib.stock.count) official Fish voices."
        } catch {
            fishAgentStatusMessage = "Error: \(error.localizedDescription)"
        }
    }

    public func refreshNeuralVoiceStatus() {
        neuralVoiceStatus = LocalMLXVoiceBackend.inspectStatus(
            fishCloudKeyPresent: keychainStore.resolveFishAudioAPIKey(allowInteractiveUI: false).isPresent
        )
    }

    public func saveConfig() {
        do {
            try configStore.save(config)
            configSaveError = nil
        } catch {
            configSaveError = "Settings could not be saved: \(error.localizedDescription)"
            appendLog(configSaveError ?? "Settings could not be saved")
        }
        onDrawingVisibilityChanged?(config.letModelSeeDrawings)
        if !config.showCompanionPointer {
            companionClearTask?.cancel()
            companionPoint = nil
            buddy.hide()
        }
        prewarmLocalGrounderIfEnabled()
        syncRemoteDesktopWithConfig()
    }

    // MARK: - Remote Desktop (Skydive RemoteScreen parity)

    /// Starts or stops the embedded Remote Desktop server to follow `config.remoteDesktop`.
    public func syncRemoteDesktopWithConfig() {
        let remote = config.remoteDesktop.effective
        guard remote.enabled else {
            stopRemoteDesktop()
            return
        }
        let signature = [
            "\(remote.port)", "\(remote.remoteScale)", "\(remote.fps)", remote.codec.rawValue,
            "\(remote.requirePairing)", "\(remote.allowRemoteInput)", "\(remote.allowLAN)",
            config.reviewMode.rawValue, config.interactionMode.rawValue,
            "\(config.allowDestructiveInNeverMode)",
        ].joined(separator: "|")
        if remoteDesktopSession != nil && remoteDesktopConfigSignature == signature {
            return
        }
        stopRemoteDesktop()
        remoteDesktopConfigSignature = signature
        remoteDesktopError = nil
        remoteDesktopGeneration &+= 1
        let generation = remoteDesktopGeneration
        let blackout = config.privacyBlackoutBundleIDs
        Task { [weak self] in
            guard let self else { return }
            do {
                try? await self.liveScreenStream.start(
                    maxDimension: max(1280, remote.remoteScale),
                    blackoutBundleIDs: blackout,
                    frameRate: max(12, remote.fps),
                    compressionQuality: 0.7,
                    incognitoShieldEnabled: self.config.incognitoShieldEnabled
                )
                let session = RemoteDesktopSession(
                    configuration: remote,
                    capturer: self.liveScreenStream,
                    inputDriver: RemoteDesktopInputDriver(
                        geometryProvider: { ScreenCaptureKitDriver.currentPrimaryGeometry() },
                        contextProvider: { AccessibilityInspector.captureWindowContext() },
                        interactionMode: config.interactionMode,
                        reviewMode: config.reviewMode,
                        allowDestructiveInNeverMode: config.allowDestructiveInNeverMode,
                        auditLogger: AuditLogger(),
                        sessionID: "remote"
                    ),
                    pairingCode: .generate(),
                    blackoutBundleIDs: blackout
                )
                session.onPairingCodeChanged = { [weak self] code in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        if let info = self.remoteDesktopInfo {
                            self.remoteDesktopInfo = info.replacingPairingCode(code)
                        }
                        if let active = self.remoteDesktopSession {
                            self.remoteDesktopStatus = active.status()
                        }
                        self.appendLog("Remote desktop pairing code rotated: \(code)")
                    }
                }
                let info = try await session.start()
                guard self.remoteDesktopGeneration == generation else {
                    session.stop()
                    return
                }
                self.remoteDesktopSession = session
                self.remoteDesktopInfo = info
                self.remoteDesktopStatus = session.status()
                self.appendLog("Remote desktop ready at \(info.playerURLString) (code \(info.pairingCode))")
            } catch {
                guard self.remoteDesktopGeneration == generation else { return }
                self.remoteDesktopError = error.localizedDescription
                self.remoteDesktopSession = nil
                self.remoteDesktopInfo = nil
            }
        }
    }

    public func stopRemoteDesktop() {
        remoteDesktopGeneration &+= 1
        remoteDesktopSession?.stop()
        remoteDesktopSession = nil
        remoteDesktopConfigSignature = nil
        remoteDesktopInfo = nil
        remoteDesktopStatus = nil
    }

    public func refreshRemoteDesktopStatus() {
        guard let session = remoteDesktopSession else { return }
        let status = session.status()
        remoteDesktopStatus = status
        if let info = remoteDesktopInfo, info.pairingCode != status.pairingCode {
            remoteDesktopInfo = info.replacingPairingCode(status.pairingCode)
        }
    }

    // MARK: - History Backend & Movie Export

    public func reindexSQLiteHistory() -> Int {
        let count = historyConsoleController.reindexSQLiteHistory()
        appendLog("Indexed \(count) session(s) into SQLite history.")
        return count
    }

    /// Exports the most recent recorded session as a `.mov` movie (with any
    /// recorded narration audio) into ~/Movies/Zeus.
    public func exportLatestSessionMovie() async {
        if let outputURL = await historyConsoleController.exportLatestSessionMovie() {
            appendLog("Movie exported: \(outputURL.path)")
        }
    }

    private func nextHelperStatusGeneration() -> UInt64 {
        helperStatusGeneration &+= 1
        return helperStatusGeneration
    }

    private func applyHelperAgentStatus(_ status: HelperAgentStatus, generation: UInt64) {
        guard generation == helperStatusGeneration else { return }
        helperAgentStatus = status
        helperHotkeysActive = status.reachable && status.hasRegisteredHotkeys
    }

    /// Syncs configured shortcuts with the XPC helper and borrows conflicting
    /// Spotlight/input-source shortcuts when enabled in config.
    public func syncHelperAgent() {
        let voice = config.voiceHotkey
        let command = config.commandHotkey
        let borrow = config.borrowSystemShortcuts
        let helperGen = nextHelperStatusGeneration()
        Task { [weak self] in
            let status = await Task.detached(priority: .utility) {
                HelperAgentManager.syncShortcuts(
                    voiceHotkey: voice,
                    commandHotkey: command,
                    borrowSystemConflicts: borrow
                )
            }.value
            guard let self else { return }
            self.applyHelperAgentStatus(status, generation: helperGen)
        }
    }

    public func refreshHelperAgentStatus() {
        let helperGen = nextHelperStatusGeneration()
        Task { [weak self] in
            let status = await Task.detached(priority: .utility) {
                HelperAgentManager.status()
            }.value
            guard let self else { return }
            self.applyHelperAgentStatus(status, generation: helperGen)
        }
    }

    public func restartHelperAgent() {
        let voice = config.voiceHotkey
        let command = config.commandHotkey
        let borrow = config.borrowSystemShortcuts
        let helperGen = nextHelperStatusGeneration()
        Task { [weak self] in
            let status = await Task.detached(priority: .utility) {
                HelperAgentManager.restartHelper(
                    voiceHotkey: voice,
                    commandHotkey: command,
                    borrowSystemConflicts: borrow
                )
            }.value
            guard let self else { return }
            self.applyHelperAgentStatus(status, generation: helperGen)
        }
    }

    /// Returns borrowed Spotlight/input-source shortcuts to macOS and stops
    /// automatic borrowing until the user re-enables it.
    public func restoreBorrowedShortcuts() {
        config.borrowSystemShortcuts = false
        saveConfig()
        let helperGen = nextHelperStatusGeneration()
        Task { [weak self] in
            let status = await Task.detached(priority: .utility) {
                HelperAgentManager.restoreBorrowed()
            }.value
            guard let self else { return }
            self.applyHelperAgentStatus(status, generation: helperGen)
        }
    }

    private func prewarmLocalGrounderIfEnabled() {
        guard config.enableLocalROIGrounder else {
            warmedLocalGrounderModel = nil
            return
        }
        let model = config.localGrounderModel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty, warmedLocalGrounderModel != model else { return }
        warmedLocalGrounderModel = model
        Task {
            _ = await LocalROIGrounder.warmup(model: model, keepAlive: "10m")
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
        let snapshot = config
        let store = keychainStore
        do {
            let ping = try await Task.detached(priority: .userInitiated) {
                let key: String? = (snapshot.provider.isLocalOnly || snapshot.provider == .demo)
                    ? nil
                    : store.resolveCredential(for: snapshot.provider, allowInteractiveUI: false).apiKey
                let client = ProviderFactory.buildSingleClient(
                    provider: snapshot.provider,
                    model: snapshot.model,
                    baseURL: snapshot.resolvedBaseURL(),
                    apiKey: key,
                    useOpenAIResponsesAPI: snapshot.useOpenAIResponsesAPI,
                    useWarmCLISessions: snapshot.useWarmCLISessions
                )
                return try await client.ping()
            }.value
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

    public func refreshAudioInputs() {
        availableAudioInputs = AudioDeviceDiscovery.inputDevices()
    }

    public func copyLastAnswer() {
        guard let text = lastAnswerCardText?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else {
            return
        }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        statusLabel = "Answer copied"
    }

    public func probeDexterServer() async {
        isTestingDexter = true
        dexterStatusMessage = nil
        defer { isTestingDexter = false }
        let res = await DexterMotorClient.probe(rawURL: config.dexterServerURL)
        switch res {
        case let .success(msg):
            dexterStatusMessage = "✓ \(msg)"
        case let .failure(err):
            dexterStatusMessage = "Error: \(err.localizedDescription)"
        }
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

    @Published var parallelPrompt = ""
    @Published var showingParallelPrompt = false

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
        isLiveVoiceMode = true
        let modeGeneration = voiceSession.beginMode(isFishTalkModeActive ? .fishDuplexTalk : .localVAD)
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
            voiceSession.refineMode(.externalLiveSpeech)
            externalLiveSpeechActive = true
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
        setFishTalkActive(false)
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
        if voiceSession.handleSocketFailure() == .stopTalk {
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
        let hardwareAEC = Self.effectiveHardwareAECEnabled(config: coordinatorConfig)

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

    private func startLocalContinuousVAD() {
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

    private func appendConversationTurn(_ turn: ConversationTurn) {
        conversationTurns.append(turn)
        if conversationTurns.count > 12 {
            conversationTurns.removeFirst(conversationTurns.count - 12)
        }
    }

    /// Silent Act by default: ONLY speaks audio when `config.voiceSpeakBackEnabled == true`.
    private func speakUpdate(_ text: String) {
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

    private func finishLiveConfirmation(_ allowed: Bool) {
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

    private func discardPrompts(for session: AgentSession) {
        queuedConfirmations.removeAll { $0.session === session }
        if confirmationOwner === session { clearPendingConfirmationState() }
        if reviewOwner === session {
            reviewClearTask?.cancel()
            pendingReview = nil
            reviewOwner = nil
        }
        presentNextConfirmation()
    }

    private func presentNextConfirmation() {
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

    private func setLanesPaused(_ paused: Bool, reason: String = "Paused by user") {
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

    private func refreshTakeoverGuardActivation() {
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

    public func clearAnnotations() {
        for task in annotationExpirationTasks.values {
            task.cancel()
        }
        annotationExpirationTasks.removeAll()
        annotations.removeAll()
        inkCanvas = InkCanvasState()
        reticleClearTask?.cancel()
        reticleClearTask = nil
        reticleHighlight = nil
        companionClearTask?.cancel()
        companionClearTask = nil
        companionOwnershipToken &+= 1
        companionPoint = nil
        lastAnswerCardText = nil
        if !isRunning && !isLiveVoiceMode {
            buddy.hide()
        }
    }

    public func removeAnnotation(id: String) {
        annotationExpirationTasks[id]?.cancel()
        annotationExpirationTasks.removeValue(forKey: id)
        annotations.removeAll { $0.id == id }
        refreshLastAnswerCardText()
        if annotations.isEmpty && !isRunning && !isLiveVoiceMode && companionPoint == nil {
            buddy.hide()
        }
    }

    // MARK: - Skydive Ink DSL & History Console

    @discardableResult
    public func applyInk(_ command: InkCommand) -> InkApplyResult {
        let result = inkCanvas.apply(command)
        if !result.changed, let message = result.message {
            appendLog(message)
        }
        return result
    }

    public func clearInkCanvas() {
        inkCanvas = InkCanvasState()
    }

    private func mirrorHistoryConsoleState(_ state: HistoryConsoleController.State) {
        if isHistoryConsoleOpen != state.isOpen { isHistoryConsoleOpen = state.isOpen }
        if historyConsoleSessions != state.sessions { historyConsoleSessions = state.sessions }
        if historyConsoleQuery != state.query { historyConsoleQuery = state.query }
        if historyConsoleSelectedID != state.selectedID { historyConsoleSelectedID = state.selectedID }
        if historyConsoleTranscript != state.transcript { historyConsoleTranscript = state.transcript }
        if historyConsoleReplayIndex != state.replayIndex { historyConsoleReplayIndex = state.replayIndex }
        if movieExportMessage != state.movieExportMessage { movieExportMessage = state.movieExportMessage }
    }

    public func openHistoryConsole() {
        historyConsoleController.open()
    }

    public func requestHistoryConsole() {
        historyConsoleController.requestOpen { onRequestOpenHistoryConsole?() }
    }

    public func closeHistoryConsole() {
        historyConsoleController.close()
    }

    public func refreshHistoryConsole() {
        historyConsoleController.refresh()
    }

    public func selectHistorySession(_ id: String) {
        historyConsoleController.select(id)
    }

    public func setHistoryReplayIndex(_ index: Int?) {
        historyConsoleController.setReplayIndex(index)
    }

    public func historyReplayNext() {
        historyConsoleController.replayNext()
    }

    public func historyReplayPrevious() {
        historyConsoleController.replayPrevious()
    }

    @discardableResult
    public func applyExternalAnnotation(
        _ annotation: ScreenAnnotation,
        companionClearDelayMs: Int = 2200
    ) -> Int {
        addAnnotation(annotation)
        if config.showCompanionPointer {
            companionClearTask?.cancel()
            let pt = CGPoint(x: annotation.logicalX, y: annotation.logicalY)
            companionPoint = pt
            buddy.fly(to: pt, verb: annotation.style.rawValue.capitalized)
            scheduleCompanionClear(fromExternalAnnotation: true, delayMs: companionClearDelayMs)
        }
        return annotations.count
    }

    @discardableResult
    public func eraseExternalAnnotation(id: String) -> Int {
        let trimmed = ScreenAnnotation.normalizeID(id)
        let idsToCancel = annotations
            .filter { $0.id == trimmed || ScreenAnnotation.normalizeOptionalID($0.annotationID) == trimmed }
            .map(\.id)
        for taskID in idsToCancel {
            annotationExpirationTasks[taskID]?.cancel()
            annotationExpirationTasks.removeValue(forKey: taskID)
        }
        annotations.removeAll { $0.id == trimmed || ScreenAnnotation.normalizeOptionalID($0.annotationID) == trimmed }
        refreshLastAnswerCardText()
        if annotations.isEmpty && !isRunning && !isLiveVoiceMode {
            companionClearTask?.cancel()
            companionClearTask = nil
            companionOwnershipToken &+= 1
            companionPoint = nil
            buddy.hide()
        }
        return annotations.count
    }

    @discardableResult
    public func clearExternalAnnotations() -> Int {
        clearAnnotations()
        return annotations.count
    }

    public func startOverlayIPC(
        directory: URL = ZeusPaths.overlayIPCDirectory,
        notificationName: Notification.Name = OverlayIPCClient.defaultNotificationName
    ) {
        stopOverlayIPC()
        let receiver = OverlayIPCReceiver(
            directory: directory,
            notificationName: notificationName
        ) { [weak self] command in
            guard let self else { return 0 }
            switch command.kind {
            case .annotate:
                if let annotation = command.annotation {
                    return self.applyExternalAnnotation(annotation)
                }
                return self.annotations.count
            case .eraseAnnotation:
                if let eraseID = command.eraseID, !eraseID.isEmpty {
                    return self.eraseExternalAnnotation(id: eraseID)
                }
                return self.annotations.count
            case .clearAnnotations:
                return self.clearExternalAnnotations()
            case .ink:
                guard let commands = command.inkCommands, !commands.isEmpty else {
                    return self.inkCanvas.items.count
                }
                for cmd in commands {
                    self.applyInk(cmd)
                }
                return self.inkCanvas.items.count
            }
        }
        receiver.start()
        overlayIPCReceiver = receiver
    }

    public func stopOverlayIPC() {
        overlayIPCReceiver?.stop()
        overlayIPCReceiver = nil
    }

    private var resolvedCurrentAppBundleURL: URL {
        let bundleURL = Bundle.main.bundleURL
        if bundleURL.pathExtension == "app" {
            return bundleURL
        }
        let fm = FileManager.default
        let homeApp = fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications/Zeus.app")
        if fm.fileExists(atPath: homeApp.path) {
            return homeApp.resolvingSymlinksInPath()
        }
        return URL(fileURLWithPath: "/Applications/Zeus.app")
    }

    public func checkForUpdates(userInitiated: Bool = true) async {
        guard !isInstallingUpdate, !updateStatus.blocksUpdateCheck else { return }
        updateOperationEpoch &+= 1
        let epoch = updateOperationEpoch
        lastUpdateErrorMessage = nil
        updateStatus = .checking
        do {
            let result = try await updater.checkForUpdate(currentVersion: zeusVersion)
            guard epoch == updateOperationEpoch, !isInstallingUpdate else { return }
            if case .installedReadyToRelaunch = updateStatus { return }
            updateStatus = result
            if case let .updateAvailable(info) = result {
                appendLog("Update v\(info.version) available: \(info.releaseURL.absoluteString)")
            } else if userInitiated {
                appendLog(result.summaryText)
            }
        } catch {
            guard epoch == updateOperationEpoch, !isInstallingUpdate else { return }
            if case .installedReadyToRelaunch = updateStatus { return }
            if userInitiated {
                updateStatus = .failed(error.localizedDescription)
                appendLog("Update check failed: \(error.localizedDescription)")
            } else {
                updateStatus = .idle
            }
        }
    }

    public func installAvailableUpdate() async {
        guard !isInstallingUpdate, case let .updateAvailable(info) = updateStatus else { return }
        isInstallingUpdate = true
        updateOperationEpoch &+= 1
        let epoch = updateOperationEpoch
        lastUpdateErrorMessage = nil
        updateStatus = .downloading(version: info.version)
        defer { isInstallingUpdate = false }

        let targetURL = resolvedCurrentAppBundleURL
        do {
            let installedURL = try await updater.downloadVerifyAndInstall(info, targetBundleURL: targetURL) { [weak self] progress in
                Task { @MainActor [weak self] in
                    guard let self, self.updateOperationEpoch == epoch, self.isInstallingUpdate else { return }
                    self.updateStatus = progress
                }
            }
            guard epoch == updateOperationEpoch else { return }
            updateStatus = .installedReadyToRelaunch(version: info.version, bundlePath: installedURL.path)
            appendLog("Installed signed & notarized Zeus v\(info.version) at \(installedURL.path).")
        } catch {
            guard epoch == updateOperationEpoch else { return }
            updateStatus = .failed(error.localizedDescription)
            appendLog("Update install failed: \(error.localizedDescription)")
        }
    }

    public func relaunchApp(bundlePath: String) {
        lastUpdateErrorMessage = nil
        let url = URL(fileURLWithPath: bundlePath)
        let completion: @Sendable (Error?) -> Void = { [weak self] error in
            Task { @MainActor [weak self] in
                if let error {
                    let message = "Could not relaunch Zeus: \(error.localizedDescription)"
                    self?.lastUpdateErrorMessage = message
                    self?.appendLog(message)
                } else {
                    NSApplication.shared.terminate(nil)
                }
            }
        }
        if let customHandler = openApplicationForRelaunchHandler {
            customHandler(url, completion)
            return
        }
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        config.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: config) { _, error in
            completion(error)
        }
    }

    public func smokeSummarySnapshot() -> [String: Any] {
        [
            "ok": true,
            "version": zeusVersion,
            "provider": config.provider.rawValue,
            "model": config.model,
            "interactionMode": config.interactionMode.rawValue,
            "privacyBlackoutCount": config.privacyBlackoutBundleIDs.count,
            "ollamaReachable": ollamaReachable,
            "ollamaVisionModels": ollamaModels.filter(\.supportsVision).map(\.name),
            "lmStudioReachable": lmStudioReachable,
            "freeLLMReachable": freeLLMReachable,
            "whisperReady": whisperStatus.isReady,
            "parakeetAvailable": whisperStatus.parakeetAvailable,
            "neuralVoiceReady": neuralVoiceStatus.isLocalNeuralReady,
            "voiceEngine": config.voiceEngine.rawValue,
            "voiceSpeakBackEnabled": config.voiceSpeakBackEnabled,
            "useLiveOnDeviceSpeech": config.useLiveOnDeviceSpeech,
            "playSoundCues": config.playSoundCues,
            "useStreamingCommands": config.useStreamingCommands,
            "showScreenEdgeGlow": config.showScreenEdgeGlow,
            "kokoroCached": neuralVoiceStatus.kokoroCached,
            "fishS2Cached": neuralVoiceStatus.fishS2Cached,
            "showVLMCoordinateGrid": config.showVLMCoordinateGrid,
            "deepSeekFastMode": config.deepSeekFastMode,
            "autoFallbackEnabled": config.autoFallbackEnabled,
            "chatgptCLIInstalled": ChatGPTCodexCLIClient.locateBinary() != nil,
            "claudeCodeCLIInstalled": ClaudeCodeCLIClient.locateBinary() != nil,
            "dexterConfigured": !config.dexterServerURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            "useLiveMultimodalSocket": config.useLiveMultimodalSocket,
            "mouseSpeed": config.mouseSpeed.rawValue,
            "enableHardwareAEC": config.enableHardwareAEC,
            "useOpenAIResponsesAPI": config.useOpenAIResponsesAPI,
            "enableLocalROIGrounder": config.enableLocalROIGrounder,
            "enableVisualActionVerifier": config.enableVisualActionVerifier,
            "autoCheckUpdates": config.autoCheckUpdates,
            "incognitoShieldEnabled": config.incognitoShieldEnabled,
            "decision2Enabled": config.decision2Enabled,
            "decision2DailyBudgetUSD": config.decision2DailyBudgetUSD,
            "decision2ForVoiceIntent": config.decision2ForVoiceIntent,
            "fishAgentConfigured": !config.fishAgentID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            "pendingWorkflowSuggestionCount": pendingWorkflowSuggestions.count,
            "helperVersion": helperAgentStatus.helperVersion ?? "",
            "readyFallbackBackend": readyFallbackSuggestion?.displayLabel ?? "",
            "autoYieldMicToOtherApps": config.autoYieldMicToOtherApps,
            "adaptiveNoiseFloorVAD": config.adaptiveNoiseFloorVAD,
            "preferParakeetSTT": config.preferParakeetSTT,
            "useWarmCLISessions": config.useWarmCLISessions,
            "preferAXFirstOnDemandVision": config.preferAXFirstOnDemandVision,
            "escalateModelOnStuck": config.escalateModelOnStuck,
            "gazeTrackingEnabled": config.gazeTrackingEnabled,
            "allowConcurrentLanes": config.allowConcurrentLanes,
            "activeLaneCount": activeLaneCount,
            "liveMultimodalBackendReady": liveMultimodalBackendReady,
            "liveMultimodalBackendName": liveMultimodalBackendName,
        ]
    }

    public func smokeSummaryJSON(refreshingReadiness: Bool = true, allowKeychain: Bool = true) async -> String {
        if refreshingReadiness {
            await refreshReadiness(allowKeychain: allowKeychain)
        }
        let obj = smokeSummarySnapshot()
        guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]),
              let str = String(data: data, encoding: .utf8) else {
            return "{\"ok\":true}"
        }
        return str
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

    // MARK: - Private Event Handling & Buddy Sync

    func handle(event: SessionEvent, from session: AgentSession? = nil) {
        if let session {
            switch event {
            case .awaitingConfirmation:
                if pendingConfirmation != nil || pendingReview != nil {
                    queuedConfirmations.append((session, event))
                    return
                }
                confirmationOwner = session
            case .confirmReview:
                // A timed review must never expire unseen behind another prompt.
                guard pendingConfirmation == nil, pendingReview == nil else {
                    Task { await session.resolveConfirmation(.deny) }
                    return
                }
                reviewOwner = session
            case .askedUser:
                discardPrompts(for: session)
            case .stopped, .completed, .failed:
                discardPrompts(for: session)
                if activeLanes.count > 1 {
                    appendLog("Lane finished: \(event)")
                    if pendingConfirmation == nil && pendingReview == nil {
                        liveActionVerb = ""
                        statusLabel = "Running…"
                    }
                    return
                }
            default: break
            }
        }
        switch event {
        case let .started(_, _, mode):
            activeRunMode = mode
            donePillResetTask?.cancel()
            donePillResetTask = nil
            isShowingDonePill = false
            let verb = mode == .guide ? "Guiding…" : "Starting…"
            liveActionVerb = verb
            statusLabel = mode == .guide ? "Guiding" : "Running"
            if config.showCompanionPointer {
                buddy.setThinking(verb: verb)
            }

        case let .observing(step, _):
            let verb = step <= 1 ? "Looking…" : "Checking #\(step)…"
            liveActionVerb = verb
            statusLabel = "Observing #\(step)"
            if config.showCompanionPointer {
                buddy.setThinking(verb: verb)
            }

        case let .setOfMarksUpdated(elements):
            if config.showSetOfMarksOverlay {
                setOfMarksElements = elements
            } else {
                setOfMarksElements = []
            }

        case let .planned(step, action, _):
            lastPlannedIsAnnotation = (action.toolName == "annotate")
            let verb = Self.conciseVerb(for: action)
            liveActionVerb = verb
            statusLabel = "Step #\(step): \(action.toolName)"
            if config.showCompanionPointer {
                buddy.activeVerb = verb
            }

        case let .resolvedTarget(_, lx, ly, label):
            let targetPoint = CGPoint(x: lx, y: ly)
            lastResolvedTargetPoint = targetPoint
            let verb = liveActionVerb.isEmpty ? label : liveActionVerb
            if config.showCompanionPointer {
                companionClearTask?.cancel()
                companionPoint = targetPoint
                buddy.fly(to: targetPoint, verb: verb)
            }
            guard !lastPlannedIsAnnotation else { break }
            if activeRunMode == .act {
                onSpatialTargetUpdated?(targetPoint)
            }
            let isDry = (activeRunReview == .dryRun) || (activeRunMode == .guide)
            showReticle(x: lx, y: ly, label: label, isDryRun: isDry, mode: activeRunMode)

        case let .annotated(annotation):
            addAnnotation(annotation)
            appendLog("Highlight: \(annotation.label)")

        case let .annotationErased(targetID):
            let normalized = ScreenAnnotation.normalizeID(targetID)
            let removedIDs = annotations
                .filter { $0.annotationID == normalized || $0.id == normalized }
                .map(\.id)
            for removedID in removedIDs {
                annotationExpirationTasks[removedID]?.cancel()
                annotationExpirationTasks.removeValue(forKey: removedID)
            }
            annotations.removeAll { $0.annotationID == normalized || $0.id == normalized }
            refreshLastAnswerCardText()

        case .annotationsCleared:
            clearAnnotations()

        case let .steered(directive):
            if directive.localizedCaseInsensitiveContains("Mode -> Guide")
                || directive.localizedCaseInsensitiveContains("interaction mode to Guide") {
                activeRunMode = .guide
            } else if directive.localizedCaseInsensitiveContains("Mode -> Act")
                || directive.localizedCaseInsensitiveContains("interaction mode to Act") {
                activeRunMode = .act
            }
            liveActionVerb = "Redirecting…"
            if config.showCompanionPointer {
                buddy.setThinking(verb: "Redirecting…")
            }
            appendLog("Steered: \(directive)")

        case let .awaitingConfirmation(step, action, reason, lx, ly):
            onSpatialTargetUpdated?(nil)
            liveActionVerb = "Approve \(action.toolName)?"
            statusLabel = "Approval Needed"
            presentConfirmation(step: step, action: action, reason: reason)
            playCueKind("confirm")
            if let lx, let ly {
                let targetPoint = CGPoint(x: lx, y: ly)
                lastResolvedTargetPoint = targetPoint
                if config.showCompanionPointer {
                    companionClearTask?.cancel()
                    companionPoint = targetPoint
                    buddy.fly(to: targetPoint, verb: "Approve?")
                }
                showReticle(x: lx, y: ly, label: action.summary, isDryRun: true, mode: activeRunMode)
            } else if config.showCompanionPointer {
                buddy.setWaiting(verb: "Approval needed")
            }
            speakUpdate("Approval needed to \(action.summary). Say yes to allow, or no to deny.")

        case let .confirmReview(step, lx, ly, milliseconds):
            liveActionVerb = "Review before clicking…"
            statusLabel = "Review"
            pendingReview = (step, milliseconds, Date().addingTimeInterval(Double(milliseconds) / 1000.0))
            reviewClearTask?.cancel()
            reviewClearTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(milliseconds + 40))
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard let self, self.pendingReview?.step == step else { return }
                    self.pendingReview = nil
                    self.reviewOwner = nil
                    self.presentNextConfirmation()
                    if !self.isRunning && !self.isLiveVoiceMode {
                        self.liveActionVerb = ""
                        self.statusLabel = "Ready"
                    }
                }
            }
            if let lx, let ly {
                let targetPoint = CGPoint(x: lx, y: ly)
                lastResolvedTargetPoint = targetPoint
                if config.showCompanionPointer {
                    companionClearTask?.cancel()
                    companionPoint = targetPoint
                    buddy.fly(to: targetPoint, verb: "Review")
                }
                showReticle(x: lx, y: ly, label: "Review", isDryRun: true, mode: activeRunMode)
            } else if config.showCompanionPointer {
                buddy.setWaiting(verb: "Review")
            }
            playCueKind("confirm")
            appendLog("Review: waiting up to \(milliseconds)ms before continuing")

        case let .dryRunPreview(_, action, lx, ly, _):
            let verb = "Preview: \(Self.conciseVerb(for: action))"
            liveActionVerb = verb
            statusLabel = "Dry Run"
            if let lx, let ly {
                let pt = CGPoint(x: lx, y: ly)
                lastResolvedTargetPoint = pt
                if config.showCompanionPointer {
                    companionClearTask?.cancel()
                    companionPoint = pt
                    buddy.fly(to: pt, verb: verb)
                }
                showReticle(x: lx, y: ly, label: action.summary, isDryRun: true, mode: activeRunMode)
            }
            appendLog("Dry Run: \(action.summary)")

        case let .executing(_, action):
            let verb = Self.conciseVerb(for: action)
            liveActionVerb = verb
            statusLabel = "Acting: \(action.toolName)"
            if config.showCompanionPointer {
                if let pt = lastResolvedTargetPoint, Self.isSpatialPointerAction(action) {
                    buddy.fly(to: pt, verb: verb)
                    if Self.triggersClickRipple(action) {
                        buddy.ripple(at: pt)
                        playCueKind("action_click")
                    }
                } else {
                    buddy.setThinking(verb: verb)
                }
            } else if Self.triggersClickRipple(action) {
                playCueKind("action_click")
            }

        case let .stepCompleted(step, summary, _, durationMs):
            onSpatialTargetUpdated?(nil)
            appendLog("#\(step) (\(durationMs)ms): \(summary)")

        case let .paused(reason):
            onSpatialTargetUpdated?(nil)
            if let session, let laneID = activeLanes.first(where: { $0.value.session === session })?.key {
                pausedLaneIDs.insert(laneID)
            }
            if activeLanes.isEmpty {
                isPaused = true
            } else {
                syncAggregatePausedState()
            }
            if pendingConfirmation == nil && pendingReview == nil {
                liveActionVerb = "Paused"
                statusLabel = "Paused"
                if config.showCompanionPointer {
                    buddy.setWaiting(verb: "Paused")
                }
            }
            appendLog("Paused: \(reason)")
            if !reason.localizedCaseInsensitiveContains("manual mouse") {
                speakUpdate(reason)
            }

        case .resumed:
            if let session, let laneID = activeLanes.first(where: { $0.value.session === session })?.key {
                pausedLaneIDs.remove(laneID)
            }
            syncAggregatePausedState()
            if pendingConfirmation == nil && pendingReview == nil {
                liveActionVerb = "Resuming…"
                statusLabel = "Running"
                if config.showCompanionPointer {
                    buddy.setThinking(verb: "Resuming…")
                }
            }
            appendLog("Resumed")

        case let .stopped(reason):
            onSpatialTargetUpdated?(nil)
            reviewClearTask?.cancel()
            reviewClearTask = nil
            pendingReview = nil
            isRunning = false
            isPaused = false
            liveActionVerb = ""
            isShowingDonePill = false
            statusLabel = isLiveVoiceMode ? "Live Voice…" : "Stopped"
            appendLog("Stopped: \(reason)")
            if isLiveVoiceMode {
                if config.showCompanionPointer {
                    buddy.setListening(active: true, level: micLevel)
                }
            } else {
                buddy.hide()
            }
            scheduleCompanionClear()

        case let .learned(summary):
            appendLog("🧠 \(summary)")

        case let .spoke(utterance):
            appendLog("🔊 \(utterance)")
            speakUpdate(utterance)

        case let .askedUser(question):
            let hasOtherLanes = activeLanes.count > 1
            if !hasOtherLanes {
                isRunning = false
                isPaused = false
                liveActionVerb = ""
                statusLabel = isLiveVoiceMode ? "Live Voice · Reply" : "Waiting for reply"
            }
            pendingQuestion = question
            appendConversationTurn(ConversationTurn(role: .assistant, text: question, isQuestion: true))
            appendLog("? \(question)")
            playCueKind("confirm")
            if !hasOtherLanes && config.showCompanionPointer {
                buddy.setWaiting(verb: "Waiting for reply")
            }
            speakUpdate(question)
            if !hasOtherLanes { scheduleCompanionClear() }

        case .hangupRequested:
            appendLog("Hang up requested by model")
            if isLiveVoiceMode {
                stopLiveVoiceMode()
            }

        case let .glideScrollRequested(direction, speed):
            startGlideScroll(direction: direction, speed: speed)

        case let .inkCommand(command):
            applyInk(command)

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
            onSpatialTargetUpdated?(nil)
            reviewClearTask?.cancel()
            reviewClearTask = nil
            pendingReview = nil
            isRunning = false
            isPaused = false
            liveActionVerb = ""
            statusLabel = isLiveVoiceMode ? "Live Voice…" : "Done"
            appendConversationTurn(ConversationTurn(role: .assistant, text: summary, isQuestion: false))
            appendLog("✓ \(summary)")
            playCueKind("done")
            triggerDonePill(message: "Done")
            if config.showCompanionPointer {
                buddy.setDone(ok: true, verb: "Done")
            }
            speakUpdate(summary)
            scheduleCompanionClear()

        case let .failed(error):
            onSpatialTargetUpdated?(nil)
            reviewClearTask?.cancel()
            reviewClearTask = nil
            pendingReview = nil
            isRunning = false
            isPaused = false
            liveActionVerb = ""
            statusLabel = "Error"
            appendConversationTurn(ConversationTurn(role: .assistant, text: "Error: \(error)", isQuestion: false))
            appendLog("✗ \(error)")
            playCueKind("error")
            if config.showCompanionPointer {
                buddy.setDone(ok: false, verb: "Error")
            }
            scheduleCompanionClear()
        }
    }

    private func triggerDonePill(message: String) {
        donePillResetTask?.cancel()
        donePillMessage = message
        isShowingDonePill = true
        donePillResetTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(2200))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self else { return }
                self.isShowingDonePill = false
                if !self.isRunning && !self.isLiveVoiceMode {
                    self.isInputFocused = false
                    self.isPillHovered = false
                    if self.pendingQuestion == nil {
                        self.statusLabel = "Ready"
                    }
                }
            }
        }
    }

    private static func conciseVerb(for action: DesktopAction) -> String {
        switch action {
        case let .click(target, button, clicks):
            if let q = target.queryText, !q.isEmpty {
                let short = q.count > 18 ? String(q.prefix(17)) + "…" : q
                return button == .right ? "Right-clicking \(short)" : "Clicking \(short)"
            }
            if clicks > 1 { return "Double-clicking…" }
            return button == .right ? "Right-clicking…" : "Clicking…"
        case let .doubleClick(target):
            if let q = target.queryText, !q.isEmpty {
                let short = q.count > 16 ? String(q.prefix(15)) + "…" : q
                return "Opening \(short)…"
            }
            return "Double-clicking…"
        case .tripleClick:
            return "Selecting text…"
        case .rightClick:
            return "Right-clicking…"
        case .move:
            return "Moving pointer…"
        case .holdMouse:
            return "Holding mouse…"
        case .releaseMouse:
            return "Releasing mouse…"
        case .drag:
            return "Dragging…"
        case .drawPath, .drawArc:
            return "Drawing…"
        case .typeText:
            return "Typing…"
        case let .hotkey(keys):
            let combo = keys.prefix(3).joined(separator: "+")
            return combo.isEmpty ? "Pressing shortcut…" : "Pressing \(combo)"
        case .scroll:
            return "Scrolling…"
        case .glideScroll:
            return "Auto-scrolling…"
        case .openNotificationCenter:
            return "Notifications…"
        case let .openApp(name):
            let short = name.count > 18 ? String(name.prefix(17)) + "…" : name
            return "Opening \(short)…"
        case .openURL:
            return "Opening link…"
        case .spotlight:
            return "Searching Spotlight…"
        case .paste:
            return "Pasting text…"
        case .releaseAll:
            return "Releasing inputs…"
        case .confirmPause:
            return "Reviewing…"
        case .hangup:
            return "Hanging up…"
        case .ink:
            return "Inking…"
        case .wait:
            return "Waiting…"
        case .inspect:
            return "Inspecting…"
        case .zoomInspect:
            return "Zooming in…"
        case .say:
            return "Responding…"
        case .annotate:
            return "Drawing…"
        case .clearAnnotations, .eraseAnnotation:
            return "Clearing ink…"
        case .done:
            return "Done"
        case .askUser:
            return "Asking you…"
        }
    }

    private static func isSpatialPointerAction(_ action: DesktopAction) -> Bool {
        switch action {
        case .click, .doubleClick, .tripleClick, .rightClick, .move, .holdMouse, .releaseMouse, .drag, .drawPath, .drawArc, .scroll, .annotate:
            return true
        default:
            return false
        }
    }

    private static func triggersClickRipple(_ action: DesktopAction) -> Bool {
        switch action {
        case .click, .doubleClick, .tripleClick, .rightClick, .holdMouse, .drag:
            return true
        default:
            return false
        }
    }

    private func scheduleCompanionClear(fromExternalAnnotation: Bool = false, delayMs: Int = 2200) {
        companionClearTask?.cancel()
        companionOwnershipToken &+= 1
        let token = companionOwnershipToken
        guard companionPoint != nil else { return }
        let sleepMs = max(10, delayMs)
        companionClearTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(sleepMs))
            guard !Task.isCancelled, let self, self.companionOwnershipToken == token else { return }
            self.companionPoint = nil
            if fromExternalAnnotation && !self.isRunning && !self.isLiveVoiceMode {
                self.buddy.hide()
            }
        }
    }

    private func refreshLastAnswerCardText() {
        lastAnswerCardText = annotations.last(where: {
            $0.style == .card && !$0.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        })?.label
    }

    private func addAnnotation(_ annotation: ScreenAnnotation) {
        annotationExpirationTasks[annotation.id]?.cancel()
        annotations.removeAll { $0.id == annotation.id }
        if let named = ScreenAnnotation.normalizeOptionalID(annotation.annotationID) {
            let replaced = annotations
                .filter { ScreenAnnotation.normalizeOptionalID($0.annotationID) == named }
                .map(\.id)
            for oldID in replaced {
                annotationExpirationTasks[oldID]?.cancel()
                annotationExpirationTasks.removeValue(forKey: oldID)
            }
            annotations.removeAll { ScreenAnnotation.normalizeOptionalID($0.annotationID) == named }
        }
        annotations.append(annotation)
        if annotations.count > 12 {
            let overflow = annotations.count - 12
            for evicted in annotations.prefix(overflow) {
                annotationExpirationTasks[evicted.id]?.cancel()
                annotationExpirationTasks.removeValue(forKey: evicted.id)
            }
            annotations.removeFirst(overflow)
        }
        refreshLastAnswerCardText()
        guard !annotation.keep, annotation.ttlSeconds > 0 else { return }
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
