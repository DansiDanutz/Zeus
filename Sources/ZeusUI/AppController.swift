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
    @Published public internal(set) var isFishTalkModeActive: Bool = false
    /// Voice mode and the generations that invalidate stale voice callbacks.
    var voiceSession = VoiceSessionStateMachine()
    @Published public var isSpeakingVoice: Bool = false
    @Published public var lastSpokenText: String = ""
    @Published public var liveReplyText: String = ""
    var liveReplyTurnSealed: Bool = true
    var liveInputTurnSealed: Bool = true
    var hasPendingLiveReplyTurn: Bool = false
    var hasPendingLiveInputTurn: Bool = false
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
    var liveConfirmation: (id: UUID, continuation: CheckedContinuation<Bool, Never>)? {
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
    @Published public var isHistoryConsoleOpen: Bool = false
    @Published public var historyConsoleSessions: [HistorySessionSummary] = []
    @Published public var historyConsoleQuery: String = "" {
        didSet {
            if isHistoryConsoleOpen && oldValue != historyConsoleQuery {
                refreshHistoryConsole()
            }
        }
    }
    @Published public var historyConsoleSelectedID: String?
    @Published public var historyConsoleTranscript: SessionTranscript?
    @Published public var historyConsoleReplayIndex: Int?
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
    var helperStatusGeneration: UInt64 = 0
    @Published public var remoteDesktopInfo: RemoteDesktopConnectionInfo?
    @Published public var remoteDesktopStatus: RemoteDesktopServer.Status?
    @Published public var remoteDesktopError: String?
    @Published public var configSaveError: String?
    @Published public var movieExportMessage: String?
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
    @Published var parallelPrompt = ""
    @Published var showingParallelPrompt = false

    var activeLanes: [String: (session: AgentSession, task: Task<Void, Never>, useLiveStream: Bool)] = [:] {
        didSet { refreshTakeoverGuardActivation() }
    }
    /// Pause and takeover-grace bookkeeping; mutate paused lanes through `pausedLaneIDs`.
    var lanePolicy = LanePromptPolicy()
    var pausedLaneIDs: Set<String> {
        get { lanePolicy.pausedLaneIDs }
        set {
            lanePolicy.pausedLaneIDs = newValue
            refreshTakeoverGuardActivation()
        }
    }
    var relativeScrollMemory = RelativeScrollMemory()
    var glideScrollTask: Task<Void, Never>? {
        didSet { refreshTakeoverGuardActivation() }
    }
    static let glideScrollMaximumDuration: Duration = .seconds(120)
    var earlyLaunchedAppInUtterance: String?
    var otherMicMonitorTask: Task<Void, Never>?
    var gazeCalibrationWindowController: GazeCalibrationWindowController?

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
    let updater: ZeusUpdater
    let historyConsoleModel: HistoryConsoleModel
    var overlayIPCReceiver: OverlayIPCReceiver?
    let audioRecorder = AudioRecorder()
    let voiceSpeaker = VoiceSpeaker()
    let livePCMPlayer = StreamingPCMPlayer()
    let liveSpeechRecognizer = LiveSpeechRecognizer()
    private let soundCues = ZeusSoundCues()
    let liveScreenStream = LiveScreenStream(ringCapacity: 16)
    var fishRealtimeClient: FishRealtimeClient?
    var liveCoordinator: LiveMultimodalCoordinator? {
        didSet { refreshTakeoverGuardActivation() }
    }
    var isLiveCoordinatorActing: Bool = false {
        didSet { refreshTakeoverGuardActivation() }
    }
    var liveMultimodalBackendReady: Bool = false
    var liveMultimodalBackendName: String = ""

    var hasLiveCoordinatorForTesting: Bool { liveCoordinator != nil }
    var isLiveCoordinatorActingForTesting: Bool { isLiveCoordinatorActing }

    /// Test seam: attaches a duplex coordinator without opening a socket or the microphone.
    func installLiveCoordinatorForTesting(_ coordinator: LiveMultimodalCoordinator) {
        liveCoordinator = coordinator
    }

    func setLiveCoordinatorActingForTesting(_ acting: Bool) {
        isLiveCoordinatorActing = acting
    }

    /// See `VoiceSessionStateMachine.effectiveHardwareAECEnabled(config:forceAudioPlayback:)`.
    public static func effectiveHardwareAECEnabled(config: ZeusConfig) -> Bool {
        VoiceSessionStateMachine.effectiveHardwareAECEnabled(config: config)
    }
    var livePCMContinuation: AsyncStream<Data>.Continuation?
    var liveSocketTask: Task<Void, Never>?
    var remoteDesktopSession: RemoteDesktopSession?
    var remoteDesktopConfigSignature: String?
    var remoteDesktopGeneration: UInt64 = 0
    var decisionUtteranceEpoch: UInt64 = 0
    lazy var decisionClassifierSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 1.5
        configuration.timeoutIntervalForResource = 2.5
        return URLSession(configuration: configuration)
    }()

    var confirmationOwner: AgentSession? {
        didSet { refreshTakeoverGuardActivation() }
    }
    var reviewOwner: AgentSession? {
        didSet { refreshTakeoverGuardActivation() }
    }
    var queuedConfirmations: [(session: AgentSession, event: SessionEvent)] = []
    var activeSession: AgentSession?
    var activeTask: Task<Void, Never>?
    var reticleClearTask: Task<Void, Never>?
    var companionClearTask: Task<Void, Never>?
    private var fallbackClearTask: Task<Void, Never>?
    var turnFlushTask: Task<Void, Never>?
    var donePillResetTask: Task<Void, Never>?
    private var hoverExitTask: Task<Void, Never>?
    var turnAssembler = VoiceTurnAssembler()
    var partialClauseDetector = StablePartialClauseDetector()
    var speculativeTask: Task<Void, Never>?
    var parkedPreplan: SpeculativePreplan?
    var parkedPrefetchedFrame: CapturedFrame?
    var voiceInterruptionEpoch: UInt64 = 0
    var lastTurnTimestamp: Date?
    var lastResolvedTargetPoint: CGPoint?
    var annotationExpirationTasks: [String: Task<Void, Never>] = [:]
    var activeRunMode: InteractionMode = .act
    var activeRunReview: ReviewMode = .safe
    var lastPlannedIsAnnotation: Bool = false
    var externalLiveSpeechActive: Bool = false
    var warmedLocalGrounderModel: String?
    var updateOperationEpoch: UInt64 = 0
    var isInstallingUpdate: Bool = false
    var companionOwnershipToken: UInt64 = 0
    var confirmationAppearedAt: ContinuousClock.Instant?
    var confirmationArmTask: Task<Void, Never>?
    var reviewClearTask: Task<Void, Never>?
    var preConfirmationFrontmostPID: pid_t?
    var lastExternalFrontmostPID: pid_t?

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
        self.historyConsoleModel = HistoryConsoleModel(store: historyStore)
        self.config = configStore.load()
        self.permissions = PermissionInspector.currentStatus()
        self.whisperStatus = VoiceTranscriber.inspectStatus()
        self.neuralVoiceStatus = LocalMLXVoiceBackend.inspectStatus(
            fishCloudKeyPresent: keychainStore.resolveFishAudioAPIKey(allowInteractiveUI: false).isPresent
        )
        self.readiness = nil
        self.availableAudioInputs = AudioDeviceDiscovery.inputDevices()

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

    func scheduleCompanionClear(fromExternalAnnotation: Bool = false, delayMs: Int = 2200) {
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

    func refreshLastAnswerCardText() {
        lastAnswerCardText = annotations.last(where: {
            $0.style == .card && !$0.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        })?.label
    }

    func addAnnotation(_ annotation: ScreenAnnotation) {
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

    func appendLog(_ text: String) {
        stepLogs.append(text)
        if stepLogs.count > 40 {
            stepLogs.removeFirst(stepLogs.count - 40)
        }
    }
}
