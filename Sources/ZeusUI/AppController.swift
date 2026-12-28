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

/// Regular-expression pieces behind `AppController.isQuestionGoal(_:)`. All expect lowercased text.
private enum QuestionGoalPattern {
    static let interrogative = #"(?:(?:what|who|where|why|how|which|whose|is|are|was|were|did|does|has|had)\b"#
        + #"|when(?:'s|\s+(?:is|are|was|were|do|does|did|has|have|had|will|would|can|could|should))\b"#
        + #"|do\s+(?:i|we|you|they|any|all|both|these|those|the|my|our|your|his|her|their)\b"#
        + #"|have\s+(?:i|we|you|they|any|these|those)\b)"#
    /// Requires whitespace after a period so “notes.edit” is a file name, not a new sentence.
    static let laterSentence = #"(?:[;\n]\s*|[.!?]\s+)(?:(?:and|then|also|now)[\s,]+)*"#
    /// Comma- or sequence-separated imperative clauses (“What is the total, and save it to a file”).
    static let laterImperativeClause = #"(?:(?:[;\n]\s*|[.!?]\s+|,\s*)(?:(?:and|then|also|now)[\s,]+)*"#
        + #"|\b(?:(?:and\s+)?then|also)\s+"#
        + #"|\band\s+(?:please\s+|(?:can|could|would|will)\s+you\s+)(?:please\s+)?)"#
    /// How-to / comparison questions may coordinate two verbs with bare “and” (“How do I copy and export?”).
    static let informationalCoordination = #"^(?:how\s+(?:do|can|could|should|would|to)\b|what(?:'s|\s+is)\s+the\s+difference\s+between\b)"#
    static let politeness = #"(?:please\s+)?(?:(?:can|could|would|will)\s+you\s+)?(?:please\s+)?"#
    static let requestClause = #"(?:^|[.,;:!?\n]\s*|\b(?:and|then|also)\s+)"# + politeness
    static let deliverableVerb = #"(?:write|create|save|export|compose|send|draft|delete|move|rename|reconcile"#
        + #"|draw|annotate|point|forget|remember|remove|make|edit|update)\b"#
    static let informationRequest = #"\b(?:(?:tell|show|give|read)\s+me"#
        + #"|look\s+up|find\s+out|check\s+(?:whether|if|how)|answer\s+(?:the|my|this)\s+question)\b"#
    /// Single-word verbs that can also name UI buttons or apps (“Compare button”, “shopping list”, “Google Translate”), so only clause starts count.
    static let informationClauseVerb = #"(?:explain|summari[sz]e|describe|compare|list|translate)\b"#
    static let actionVerb = #"(?:open|click|press|tap|close|play|turn|scroll|type|fill|search|launch|start"#
        + #"|stop|switch)\b"#
    static let embeddedQuestion = #"\b(?:what\s+is|how\s+(?:many|much))\b"#

    /// Text that must not influence classification: URLs, quoted literals, then wake/app prefixes.
    private static let noise = [
        #"https?://\S+"#,
        #""[^"]*""#,
        #"“[^”]*”"#,
        #"(?<!\w)'[^'\n]+(?:\b'\b[^'\n]+)*'(?!\w)"#,
        #"^\s*(?:(?:hey|hi|ok|okay),?\s+zeus\b|zeus(?=\s*,))[\s,.:;!-]*"#,
        #"^\s*in\s+[^,.;:!?\n]{1,40},\s*"#
    ]

    static func strippingNoise(from goal: String) -> String {
        let normalized = goal.lowercased()
            .replacingOccurrences(of: "‘", with: "'")
            .replacingOccurrences(of: "’", with: "'")
        return noise
            .reduce(normalized) { $0.replacingOccurrences(of: $1, with: " ", options: .regularExpression) }
            .trimmingCharacters(in: .whitespacesAndNewlines)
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
            voiceSessionManager.syncLiveVoice(isLiveVoiceMode)
            refreshTakeoverGuardActivation()
        }
    }
    /// True only while the Fish Live 3 Duplex conversation backend is active.
    /// Talk mode is audio-only conversation; it captures no screens and exposes no desktop tools.
    @Published public private(set) var isFishTalkModeActive: Bool = false
    /// Voice mode and the generations that invalidate stale voice callbacks.
    private let voiceSessionManager: VoiceSessionManager = VoiceSessionManager()
    @Published public var isSpeakingVoice: Bool = false
    @Published public var lastSpokenText: String = ""
    @Published public var liveReplyText: String = "" {
        didSet {
            if liveReplyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                isLiveReplyQuestionAnswer = false
            }
        }
    }
    @Published public var isLiveReplyQuestionAnswer = false
    @Published public private(set) var liveReplySequence: UInt64 = 0
    @Published public var isHUDVisible: Bool = true
    @Published public var isActiveGoalQuestion = false
    @Published public var activeWorkflowName: String? = nil
    @Published public var liveReplyWorkflowName: String? = nil
    private var sessionQuestionFlags: [ObjectIdentifier: Bool] = [:]
    /// Latest answer card per question session. It outranks the model's closing summary.
    private var sessionCardAnswers: [ObjectIdentifier: String] = [:]
    /// How each task ended, for the event that follows it.
    private var outcomes: [ObjectIdentifier?: TaskOutcome] = [:]
    private func outcome(of session: AgentSession?) -> TaskOutcome? { outcomes[session.map(ObjectIdentifier.init)] }
    var sessionWorkflowNames: [ObjectIdentifier: String] = [:]

    func workflowName(for session: AgentSession?) -> String? {
        guard let session else { return activeWorkflowName }
        return sessionWorkflowNames[ObjectIdentifier(session)]
    }

    func isQuestionSession(_ session: AgentSession?) -> Bool {
        guard let session else { return isActiveGoalQuestion }
        return sessionQuestionFlags[ObjectIdentifier(session)]
            ?? Self.isQuestionGoal(Self.originalGoal(from: session.goal))
    }
    @Published var questionHUDSize = CGSize(width: 760, height: 680)

    public var isShowingQuestionAnswerCard: Bool {
        isLiveReplyQuestionAnswer && !liveReplyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Whether `goal` asks for information (40pt answer card) rather than for an action or file.
    public nonisolated static func isQuestionGoal(_ goal: String) -> Bool {
        typealias Pattern = QuestionGoalPattern
        let text = Pattern.strippingNoise(from: goal)
        guard !text.isEmpty else { return false }
        func matches(_ pattern: String) -> Bool {
            text.range(of: pattern, options: .regularExpression) != nil
        }
        // “How do I copy and export a chart?” is informational; “What is the total, and save it to a file” is a task.
        if matches("^" + Pattern.interrogative) {
            if matches(Pattern.laterImperativeClause + Pattern.politeness + Pattern.deliverableVerb) {
                return false
            }
            if !matches(Pattern.informationalCoordination)
                && matches(#"\band\s+"# + Pattern.politeness + Pattern.deliverableVerb) {
                return false
            }
            return true
        }
        if matches(Pattern.requestClause + Pattern.deliverableVerb) { return false }
        if matches(Pattern.informationRequest)
            || matches(Pattern.requestClause + Pattern.informationClauseVerb)
            || matches(Pattern.laterSentence + Pattern.interrogative) {
            return true
        }
        if matches(Pattern.requestClause + Pattern.actionVerb) { return false }
        return text.contains("?") || matches(Pattern.embeddedQuestion)
    }

    public nonisolated static func originalGoal(from goal: String) -> String {
        goal.components(separatedBy: "\n\n[USER ANSWER TO YOUR CLARIFICATION QUESTION").first ?? goal
    }

    public func showLiveReply(_ text: String, isQuestionAnswer: Bool, isNewReply: Bool = true, workflowName: String? = nil) {
        isLiveReplyQuestionAnswer = isQuestionAnswer
        liveReplyText = isQuestionAnswer ? String(text.prefix(1_200)) : text
        liveReplyWorkflowName = workflowName
        if isNewReply && !liveReplyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            liveReplySequence = liveReplySequence == .max ? 1 : liveReplySequence + 1
        }
    }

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
    @Published public var annotations: [ScreenAnnotation] = [] {
        didSet {
            // Every removal path (erase, expiry, eviction, clear) lands here.
            let retained = questionAnnotationIDs.intersection(annotations.map(\.id))
            if retained != questionAnnotationIDs { questionAnnotationIDs = retained }
            let goneNumbers = Set(oldValue.filter(\.isControlNumber).map(\.id)).subtracting(annotations.map(\.id))
            if !goneNumbers.isEmpty { NumberedControls.shared.withdraw(goneNumbers) }
        }
    }
    /// Annotations drawn as the 40pt answer card, fixed when each card is added.
    @Published public var questionAnnotationIDs: Set<String> = []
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
    @Published public var pendingQuestion: String? {
        didSet { if pendingQuestion == nil { pendingQuestionOriginalGoal = nil } }
    }
    var pendingQuestionOriginalGoal: String?
    @Published public var bufferedVoicePreview: String = ""
    @Published public var lastHeardTranscript: String = ""

    @Published public var lastPingMessage: String?
    @Published public var isPinging: Bool = false
    @Published public var isTestingVoice: Bool = false
    @Published public var lastVoiceTestMessage: String?
    @Published public var lastAnswerCardText: String?
    @Published public var availableAudioInputs: [AudioInputDevice] = []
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
    @Published public var fishAgentStatusMessage: String? = nil
    @Published public var pendingWorkflowSuggestions: [WorkflowSuggestion] = []
    @Published public var readyFallbackSuggestion: ZeroKeyBackendSuggestion? = nil
    @Published public var activeLaneCount: Int = 0
    @Published public var gazeCalibrationSummary: String = GazeTracker.shared.calibrationSummary

    private let laneCoordinator = TaskLaneCoordinator()
    private var activeLanes: [String: TaskLaneCoordinator.Lane] { laneCoordinator.lanes }
    private var relativeScrollMemory = RelativeScrollMemory()
    private(set) var glideScrollTask: Task<Void, Never>? {
        didSet { refreshTakeoverGuardActivation() }
    }
    static let glideScrollMaximumDuration: Duration = .seconds(120)
    private var earlyLaunchedAppInUtterance: String?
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
    private var liveCoordinator: LiveMultimodalCoordinator? { voiceSessionManager.liveCoordinator }
    private var isLiveCoordinatorActing: Bool {
        get { voiceSessionManager.isLiveCoordinatorActing }
        set { voiceSessionManager.isLiveCoordinatorActing = newValue }
    }

    var hasLiveCoordinatorForTesting: Bool { liveCoordinator != nil }
    var isLiveCoordinatorActingForTesting: Bool { isLiveCoordinatorActing }

    /// Test seam: attaches a duplex coordinator without opening a socket or the microphone.
    func installLiveCoordinatorForTesting(_ coordinator: LiveMultimodalCoordinator) {
        voiceSessionManager.install(coordinator)
    }

    func setLiveCoordinatorActingForTesting(_ acting: Bool) {
        isLiveCoordinatorActing = acting
    }

    func installActiveLaneForTesting(id: String, session: AgentSession) {
        laneCoordinator.addLane(id: id, lane: .init(session: session, task: Task {}, useLiveStream: false))
        isRunning = true
    }

    func isLanePausedForTesting(id: String) -> Bool {
        laneCoordinator.isLanePaused(id: id)
    }

    func setConfirmationOwnerForTesting(_ session: AgentSession?) {
        laneCoordinator.setConfirmationOwner(session)
    }

    func removeActiveLaneForTesting(id: String) {
        laneCoordinator.removeLane(id: id)
        isRunning = !activeLanes.isEmpty
        syncAggregatePausedState()
    }

    let humanYield = HumanYield()

    /// Continues `sessions` by itself once the person has stopped using the computer.
    private func continueWhenPersonPauses(_ sessions: [AgentSession]) {
        guard config.resumeAfterTakeover else { return }
        humanYield.wait(
            for: sessions,
            holdWhile: { [weak self] in
                guard let self else { return false }
                if !self.inputText.isEmpty || (self.showingParallelPrompt && !self.parallelPrompt.isEmpty) { return true }
                // Reading a password or a private message is not a break.
                return await self.protectedWindowIsInFront(self.config)
            },
            onQuiet: { [weak self] ready in
                guard let self else { return }
                let resumed = self.laneCoordinator.resumePausedLanes(of: ready)
                self.syncAggregatePausedState()
                self.appendLog("Continuing — mouse and keyboard are free")
                for session in resumed { Task { await session.resume() } }
            }
        )
    }

    private func syncAggregatePausedState() {
        isPaused = laneCoordinator.aggregateIsPaused
    }

    private func bindLaneCoordinator() {
        laneCoordinator.hooks = TaskLaneCoordinator.Hooks(
            stateDidChange: { [weak self] in self?.refreshTakeoverGuardActivation() },
            laneCountDidChange: { [weak self] count in self?.activeLaneCount = count },
            hasPendingPrompt: { [weak self] in
                self?.pendingConfirmation != nil || self?.pendingReview != nil
            },
            hasLiveConfirmation: { [weak self] in self?.liveConfirmation != nil },
            dismissConfirmation: { [weak self] in self?.clearPendingConfirmationState() },
            dismissReview: { [weak self] in
                self?.reviewClearTask?.cancel()
                self?.pendingReview = nil
            },
            replayConfirmation: { [weak self] event, session in
                self?.handle(event: event, from: session)
            }
        )
    }

    /// See `VoiceSessionManager.effectiveHardwareAECEnabled(config:forceAudioPlayback:)`.
    public static func effectiveHardwareAECEnabled(config: ZeusConfig) -> Bool {
        VoiceSessionManager.effectiveHardwareAECEnabled(config: config)
    }
    private let remoteDesktopManager: RemoteDesktopManager
    private var decisionUtteranceEpoch: UInt64 = 0
    private lazy var decisionClassifierSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 1.5
        configuration.timeoutIntervalForResource = 2.5
        return URLSession(configuration: configuration)
    }()

    var confirmationOwner: AgentSession? { laneCoordinator.confirmationOwner }
    private var activeSession: AgentSession?
    private var activeTask: Task<Void, Never>?
    private var reticleClearTask: Task<Void, Never>?
    private var companionClearTask: Task<Void, Never>?
    private var fallbackClearTask: Task<Void, Never>?
    private var turnFlushTask: Task<Void, Never>?
    private var donePillResetTask: Task<Void, Never>?
    private var hoverExitTask: Task<Void, Never>?
    // Forward turn data used by the existing task submission path.
    private var turnAssembler: VoiceTurnAssembler {
        get { voiceSessionManager.turnAssembler }
        set { voiceSessionManager.turnAssembler = newValue }
    }
    private var partialClauseDetector: StablePartialClauseDetector {
        get { voiceSessionManager.partialClauseDetector }
        set { voiceSessionManager.partialClauseDetector = newValue }
    }
    private var speculativeTask: Task<Void, Never>? {
        get { voiceSessionManager.speculativeTask }
        set { voiceSessionManager.speculativeTask = newValue }
    }
    private var parkedPreplan: SpeculativePreplan? {
        get { voiceSessionManager.parkedPreplan }
        set { voiceSessionManager.parkedPreplan = newValue }
    }
    private var parkedPrefetchedFrame: CapturedFrame? {
        get { voiceSessionManager.parkedPrefetchedFrame }
        set { voiceSessionManager.parkedPrefetchedFrame = newValue }
    }
    private var voiceInterruptionEpoch: UInt64 = 0
    private var lastTurnTimestamp: Date?
    /// When Zeus last answered in conversation, until a task starts. "Do it" then means what was discussed.
    private var lastTalkReplyAt: Date?
    static let goAheadWindowSeconds: TimeInterval = 120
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
        remoteDesktopManager = RemoteDesktopManager(dependencies: .live(stream: liveScreenStream))
        historyConsoleController.configuration = { [weak self] in self?.config ?? ZeusConfig() }
        historyConsoleController.onStateChange = { [weak self] state in
            self?.mirrorHistoryConsoleState(state)
        }

        remoteDesktopManager.onStateChange = { [weak self] manager in
            self?.remoteDesktopInfo = manager.info
            self?.remoteDesktopStatus = manager.status
            self?.remoteDesktopError = manager.error
        }
        remoteDesktopManager.log = { [weak self] in self?.appendLog($0) }
        remoteDesktopManager.observeTermination()
        bindLaneCoordinator()

        voiceSessionManager.dependencies = .init(
            guardChanged: { [weak self] in self?.refreshTakeoverGuardActivation() },
            yieldMic: { [weak self] in self?.pauseVoiceForSystemEvent(reason: $0) },
            stopped: { [weak self] in self?.voiceSessionDidStop() },
            stopPCM: { [weak self] in self?.audioRecorder.stopPCMStream() },
            stopScreenIfUnused: { [weak self] in
                guard let self, self.activeLanes.isEmpty else { return }
                await self.liveScreenStream.stop()
            },
            talkFailed: { [weak self] reason in
                guard let self else { return }
                self.appendLog("Talk mode disconnected (\(reason)) — stopped without falling back to desktop control.")
                if !self.isRunning { self.statusLabel = "Talk Unavailable" }
            },
            fallback: { [weak self] reason in
                guard let self else { return }
                self.appendLog("Live multimodal socket unavailable (\(reason)) — falling back to local VAD.")
                if !self.isRunning { self.statusLabel = "Live Voice · Local" }
                self.startLocalContinuousVAD()
            },
            switchingToAct: { [weak self] in
                self?.config.interactionMode = .act
                self?.saveConfig()
                self?.statusLabel = "Switching to Act…"
            },
            startAct: { [weak self] in self?.startLiveVoiceMode() },
            level: { [weak self] in self?.handleLiveAudioLevel($0) },
            microphoneError: { [weak self] in
                self?.statusLabel = "Microphone Error"
                self?.appendLog($0)
            },
            connected: { [weak self] in self?.statusLabel = $0 }
        )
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
        isActiveGoalQuestion = Self.isQuestionGoal(merged)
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
        let isNewTurn = liveReplyTurnSealed
        liveReplyTurnSealed = false
        hasPendingLiveReplyTurn = true
        liveInputTurnSealed = true
        showLiveReply(merged, isQuestionAnswer: isActiveGoalQuestion, isNewReply: isNewTurn, workflowName: activeWorkflowName)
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
        let isNewTurn = liveReplyTurnSealed || liveReplyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        liveReplyTurnSealed = false
        hasPendingLiveReplyTurn = true
        liveInputTurnSealed = true
        showLiveReply(updated, isQuestionAnswer: isActiveGoalQuestion, isNewReply: isNewTurn, workflowName: activeWorkflowName)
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
        if isFishTalkModeActive { lastTalkReplyAt = Date() }
    }

    public func dismissLiveReply() {
        liveReplyText = ""
        liveReplyWorkflowName = nil
        liveReplyTurnSealed = true
        hasPendingLiveReplyTurn = false
        if !isRunning {
            activeWorkflowName = nil
        }
    }

    public var isPillExpandedIdle: Bool {
        isPillHovered
            || isInputFocused
            || hasExpandedSheet
            || !inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// How much larger or smaller than usual the person made the Zeus bar and its cards.
    @Published public private(set) var barScale = BarScale.saved

    public func setBarScale(_ scale: BarScale) {
        barScale = scale.limited
        barScale.save()
    }

    public var preferredPillWidth: CGFloat { min((naturalPillWidth * barScale.width).rounded(), widestBar()) }
    /// What fits on the screen the bar is on.
    var widestBar: () -> CGFloat = { .infinity }

    var naturalPillWidth: CGFloat {
        if isShowingQuestionAnswerCard { return CommandBarView.questionAnswerCardWidth }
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
            allowDestructiveInNeverMode: config.allowDestructiveInNeverMode,
            executorPolicyMode: config.executorPolicyMode,
            maxAutoSpendUSD: config.maxAutoSpendUSD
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
               !FastCommandRouter.isInstant(stableClause, interactionMode: config.interactionMode) {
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

    public static let maxStoredConversationTurns = 60
    public static let maxContextConversationTurns = PlannerPrompt.maxConversationContextTurns
    public static let maxContextConversationCharacters = PlannerPrompt.maxConversationContextCharacters
    public static let conversationIdleTimeoutSeconds: TimeInterval = 1_800

    private func launchSpeculativePreplan(for clause: String) {
        speculativeTask?.cancel()
        let epochSnapshot = voiceInterruptionEpoch
        let runConfig = ProviderFactory.choice(for: clause, config: config).config
        let stream = liveScreenStream
        let conversationActive: Bool = {
            guard let turnTimestamp = lastTurnTimestamp else { return true }
            return Date().timeIntervalSince(turnTimestamp) <= Self.conversationIdleTimeoutSeconds || pendingQuestion != nil
        }()
        let priorTurns: [ConversationTurn] = conversationActive ? conversationTurns : []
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
                interruptionEpoch: 0,
                conversationContext: priorTurns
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
        voiceSessionManager.cancelSpeculation(resetDetector: resetDetector)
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
                    // Not when the person switched it off while the camera was starting.
                    if !ok, self.config.gazeTrackingEnabled {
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
        beginGlideScroll { [weak self] in
            guard let self, await !self.inputIsBlocked() else { self?.stopGlideScroll(); return }
            try? await driver.scroll(at: nil, deltaX: 0, deltaY: stepDeltaY)
        }
    }

    /// True while a protected app is in front or the screen is locked: then Zeus sends no input at all.
    private func inputIsBlocked() async -> Bool {
        if ScreenLockInspector.isScreenLocked() { return true }
        return await protectedWindowIsInFront(config)
    }

    /// Reads the window in front away from the main thread, as a busy app can take long to answer.
    var protectedWindowIsInFront: @Sendable (ZeusConfig) async -> Bool = { config in
        await Task.detached {
            SafetyGate.isProtectedWindow(
                AccessibilityInspector.captureSnapshot(geometry: ScreenCaptureKitDriver.currentPrimaryGeometry(), maxElements: 0).windowContext,
                blackoutBundleIDs: config.privacyBlackoutBundleIDs, incognitoShieldEnabled: config.incognitoShieldEnabled)
        }.value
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

    var isGlideScrolling: Bool { glideScrollTask != nil }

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
            voiceSessionManager.liveMultimodalBackendReady = true
            voiceSessionManager.liveMultimodalBackendName = chosenLive == .gemini ? "Gemini Live" : "OpenAI Realtime"
        } else {
            voiceSessionManager.liveMultimodalBackendReady = false
            voiceSessionManager.liveMultimodalBackendName = ""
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
        config = config.using(suggestion.provider, model: suggestion.model)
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
            prompt: suggestion.runnablePrompt,
            mode: config.interactionMode,
            reviewMode: nil
        )
        appendLog("Promoted repeated playbook to Saved Workflow: \(suggestion.name)")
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
        if !config.resumeAfterTakeover, humanYield.isWaiting {
            humanYield.stopWaiting()
            liveActionVerb = "Paused"
            statusLabel = "Paused"
        }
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
        remoteDesktopManager.sync(config: config)
    }

    public func stopRemoteDesktop() {
        remoteDesktopManager.stop()
    }

    public func refreshRemoteDesktopStatus() {
        remoteDesktopManager.refreshStatus()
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

    public private(set) lazy var modelSwitcher = ModelSwitcher(controller: self)

    public func selectProvider(_ provider: ProviderKind) {
        let firstVision = provider == .ollama ? ollamaModels.first(where: \.supportsVision)?.name : nil
        config = config.using(provider, model: config.rememberedModels[provider.rawValue] ?? firstVision)
        saveConfig()
    }

    public func setBaseURL(_ address: String, for provider: ProviderKind) {
        let address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        if provider == config.provider { config.customBaseURL = address } else { config.rememberedBaseURLs[provider.rawValue] = address.isEmpty ? nil : address }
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

    public func interruptSpeaking() {
        voiceSpeaker.stop()
        voiceSessionManager.fishRealtimeClient?.interruptOutput()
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
        isActiveGoalQuestion = false
        liveReplyText = ""
        liveReplyTurnSealed = true
        liveInputTurnSealed = true
        hasPendingLiveReplyTurn = false
        hasPendingLiveInputTurn = false
        lastHeardTranscript = ""
        activeFallbackNotice = nil
        liveReplyWorkflowName = nil
        if !isRunning && activeLanes.isEmpty {
            activeWorkflowName = nil
            sessionWorkflowNames.removeAll()
        }
        conversationTurns.removeAll()
        lastTurnTimestamp = nil
        lastTalkReplyAt = nil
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
        } else {
            voiceSessionManager.shutdownTransport()
            if isListeningVoice {
                _ = audioRecorder.stopRecording()
                isListeningVoice = false
                resetMicMeters()
                buddy.setListening(active: false)
            }
            audioRecorder.stopPCMStream()
        }
        finishLiveConfirmation(false)
        livePCMPlayer.stop()
        liveSpeechRecognizer.stop()
        voiceSpeaker.stop()
        isSpeakingVoice = false
        voiceSpeaker.shutdownSync()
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

    /// The missions that a running lane works for.
    var missionRuns: [String: MissionRun] = [:]
    var missionLoop: Task<Void, Never>?

    @Published var parallelPrompt = ""
    @Published var showingParallelPrompt = false

    var canStartParallelTask: Bool {
        config.allowConcurrentLanes && config.provider != .demo && isRunning && pendingQuestion == nil
            && (1..<TaskLaneCoordinator.maxConcurrentLanes).contains(activeLaneCount)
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
        if pendingQuestion != nil && isRunning && (!config.allowConcurrentLanes || activeLanes.count >= TaskLaneCoordinator.maxConcurrentLanes) {
            inputText = prompt
            return
        }
        if overrideText == nil {
            inputText = ""
        }
        isInputFocused = false
        onResignHUDFocus?()

        if pendingQuestion == nil, let session = activeSession, isRunning {
            let updated = Self.isQuestionGoal(Self.originalGoal(from: session.goal) + "\n" + prompt)
            sessionQuestionFlags[ObjectIdentifier(session)] = updated
            // A card drawn before the new directive no longer answers the whole request.
            sessionCardAnswers.removeValue(forKey: ObjectIdentifier(session))
            outcomes[ObjectIdentifier(session)] = nil
            isActiveGoalQuestion = updated
            Task {
                await session.steer(prompt)
            }
            return
        }

        if startMission(from: prompt) { return }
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
        startSession(goal: workflow.prompt, useFakeDemo: config.provider == .demo, matchedWorkflow: workflow)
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

    func consumeSessionGoal(_ goal: String) -> String {
        appendConversationTurn(ConversationTurn(role: .user, text: goal))
        defer { pendingQuestion = nil }
        guard let originalGoal = pendingQuestionOriginalGoal, let asked = pendingQuestion else { return goal }
        return """
        \(originalGoal)

        [USER ANSWER TO YOUR CLARIFICATION QUESTION ("\(asked)")]
        \(goal)
        Continue and complete the original goal using this answer. Do NOT re-ask this question.
        """
    }

    func resolveSessionWorkflow(
        goal: String,
        useFakeDemo: Bool,
        forcedMode: InteractionMode?,
        forcedReview: ReviewMode?,
        wasAnsweringClarification: Bool,
        matchedWorkflow: SavedWorkflow?
    ) -> (workflow: SavedWorkflow?, isExplicit: Bool) {
        if let matchedWorkflow {
            return (matchedWorkflow, true)
        }
        guard !useFakeDemo, forcedMode == nil, forcedReview == nil, !wasAnsweringClarification else {
            return (nil, false)
        }
        return (SavedWorkflowMatcher.match(goal: goal, in: config.workflows)?.workflow, false)
    }

    public func startSession(
        goal: String,
        useFakeDemo: Bool = false,
        forcedMode: InteractionMode? = nil,
        forcedReview: ReviewMode? = nil,
        matchedWorkflow: SavedWorkflow? = nil,
        mission: MissionRun? = nil
    ) {
        if config.allowConcurrentLanes && !useFakeDemo && activeLanes.count >= TaskLaneCoordinator.maxConcurrentLanes {
            appendLog("Task refused: concurrent lane capacity reached.")
            mission?.end(.replaced)
            return
        }
        if let turnTimestamp = lastTurnTimestamp,
           Date().timeIntervalSince(turnTimestamp) > Self.conversationIdleTimeoutSeconds,
           pendingQuestion == nil {
            conversationTurns.removeAll()
        }
        lastTurnTimestamp = Date()
        lastTalkReplyAt = nil
        bufferedVoicePreview = ""
        livePartialTranscript = ""
        donePillResetTask?.cancel()
        donePillResetTask = nil
        isShowingDonePill = false
        turnFlushTask?.cancel()
        turnFlushTask = nil
        turnAssembler.reset()

        let wasAnsweringClarification = (pendingQuestion != nil)
        let priorTurns = conversationTurns
        let sessionGoal = consumeSessionGoal(goal)
        let (resolvedWorkflow, isExplicitWorkflowTrigger) = mission != nil ? (nil, false) : resolveSessionWorkflow(
            goal: goal,
            useFakeDemo: useFakeDemo,
            forcedMode: forcedMode,
            forcedReview: forcedReview,
            wasAnsweringClarification: wasAnsweringClarification,
            matchedWorkflow: matchedWorkflow
        )
        let effectiveSessionGoal = resolvedWorkflow.map {
            SavedWorkflowMatcher.effectiveGoal(for: $0, userGoal: goal)
        } ?? sessionGoal
        let sessionIsQuestion = Self.isQuestionGoal(Self.originalGoal(from: effectiveSessionGoal))
        isActiveGoalQuestion = sessionIsQuestion

        var runConfig = config
        if sessionGoal != goal || resolvedWorkflow != nil || mission != nil { runConfig.fastCommandRoutingEnabled = false }
        if let forcedMode { runConfig.interactionMode = forcedMode }
        if let forcedReview { runConfig.reviewMode = forcedReview }
        if let workflow = resolvedWorkflow {
            let effectiveMode = SavedWorkflowMatcher.resolvedMode(
                current: runConfig.interactionMode,
                workflow: workflow,
                isExplicitTrigger: isExplicitWorkflowTrigger
            )
            runConfig.interactionMode = effectiveMode
            runConfig.reviewMode = SavedWorkflowMatcher.resolvedReviewMode(
                current: runConfig.reviewMode,
                workflow: workflow,
                effectiveMode: effectiveMode,
                isExplicitTrigger: isExplicitWorkflowTrigger
            )
            runConfig.fastCommandRoutingEnabled = false
        }
        let modelChoice = useFakeDemo ? nil : ProviderFactory.choice(for: mission?.goal ?? effectiveSessionGoal, config: runConfig)
        if let modelChoice { runConfig = modelChoice.config }

        let driver: DesktopInputDriver = (useFakeDemo || runConfig.reviewMode == .dryRun || runConfig.interactionMode == .guide)
            ? DryRunInputDriver()
            : CoreGraphicsInputDriver(mouseSpeed: runConfig.mouseSpeed)

        // Exact half-delta / full-delta RelativeScrollMemory fast path (0 AI calls, 0 capture).
        // With "ask before every step" the request takes the usual way, which asks.
        if activeLanes.isEmpty && !useFakeDemo && runConfig.fastCommandRoutingEnabled && runConfig.reviewMode != .always,
           let followUp = relativeScrollMemory.matchFollowUp(goal, now: Date().timeIntervalSince1970),
           case let .scroll(_, dx, dy) = followUp {
            stopGlideScroll()
            let label = dy < 0 ? "Scrolling down…" : (dy > 0 ? "Scrolling up…" : "Scrolling…")
            statusLabel = label
            liveActionVerb = label
            appendLog("Fast scroll follow-up: dx=\(Int(dx)) dy=\(Int(dy))")
            Task {
                let isBlocked = runConfig.reviewMode == .dryRun ? false : await self.inputIsBlocked()
                if !isBlocked { try? await driver.scroll(at: nil, deltaX: dx, deltaY: dy) }
                await AuditLogger().append(sessionID: "scroll", step: 1, action: followUp.summary, risk: .low, verdict: isBlocked ? "blocked" : "executed", durationMs: 0)
                if isBlocked { self.appendLog("Did not scroll: a protected app is in front") }
                if self.activeLanes.isEmpty {
                    self.isRunning = false
                    self.liveActionVerb = ""
                    self.statusLabel = self.isLiveVoiceMode ? "Live Voice…" : (isBlocked ? "Protected app" : "Done")
                }
            }
            return
        }

        let canAddConcurrentLane = runConfig.allowConcurrentLanes
            && !useFakeDemo
            && !activeLanes.isEmpty
            && activeLanes.count < TaskLaneCoordinator.maxConcurrentLanes

        if !canAddConcurrentLane {
            for (oldID, oldLane) in activeLanes {
                missionRuns.removeValue(forKey: oldID)?.end(.replaced)
                oldLane.task.cancel()
                let s = oldLane.session
                Task {
                    await s.emergencyStop(reason: "Replaced by new command")
                    await ConcurrentTaskArbiter.shared.releaseLane(id: oldID)
                }
            }
            laneCoordinator.removeAllLanes()
            activeTask?.cancel()
        }

        companionClearTask?.cancel()
        stopGlideScroll()
        if !canAddConcurrentLane {
            laneCoordinator.resetPrompts()
            sessionQuestionFlags.removeAll()
            sessionCardAnswers.removeAll()
            sessionWorkflowNames.removeAll()
            if isShowingQuestionAnswerCard {
                dismissLiveReply()
            }
            activeWorkflowName = resolvedWorkflow?.name
        } else if activeWorkflowName == nil, let wfName = resolvedWorkflow?.name {
            activeWorkflowName = wfName
        }
        activeFallbackNotice = nil
        lastResolvedTargetPoint = nil
        isRunning = true
        isPaused = false
        lastPlannedIsAnnotation = false
        if let workflow = resolvedWorkflow {
            liveActionVerb = canAddConcurrentLane ? "Starting lane \(activeLanes.count + 1)…" : "Workflow: \(workflow.name)"
            statusLabel = liveActionVerb
            appendLog("⚡ Workflow: \(workflow.name) [\(runConfig.interactionMode.rawValue)/\(runConfig.reviewMode.rawValue)]")
            appendLog("Goal: \(effectiveSessionGoal)")
        } else {
            liveActionVerb = canAddConcurrentLane ? "Starting lane \(activeLanes.count + 1)…" : "Starting…"
            statusLabel = liveActionVerb
            appendLog("Goal: \(goal)")
        }
        if let reason = modelChoice?.reason { appendLog("Model: \(reason)") }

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

        let prePlan = (sessionGoal == goal && resolvedWorkflow == nil) ? parkedPreplan : nil
        parkedPreplan = nil
        let preFrame = parkedPrefetchedFrame
        parkedPrefetchedFrame = nil
        speculativeTask?.cancel()
        speculativeTask = nil
        partialClauseDetector.reset()

        let laneID = "lane-\(UUID().uuidString.prefix(8))"
        let store = keychainStore
        let escalationConfig = runConfig
        let escalationProvider = ProviderFactory.escalation(for: escalationConfig, keychain: store)
        let refusalProvider = ProviderFactory.refusalFallback(for: escalationConfig, keychain: store)
        let activeMandate: MissionMandate? = mission != nil ? mission?.mandate : (!useFakeDemo && runConfig.autoMatchMandates)
            ? MandateStore().match(goal: effectiveSessionGoal)
            : nil
        let vault: (any BlindVaultReading)? = (runConfig.allowVaultAutofill || activeMandate?.allows(.vaultFill) == true)
            ? KeychainBlindVault()
            : nil
        let gazeProvider: (@Sendable () -> PointSpec?)? = runConfig.gazeTrackingEnabled
            ? { @Sendable in GazeTracker.shared.currentFixationGridPoint() }
            : nil
        let session = AgentSession(
            goal: effectiveSessionGoal,
            config: runConfig,
            planner: planner,
            capturer: capturer,
            inputDriver: driver,
            learningStore: learningStore,
            blindVault: vault,
            activeMandate: activeMandate,
            mandateStore: MandateStore(),
            escalationPlannerProvider: escalationProvider,
            refusalFallbackProvider: refusalProvider,
            modelResults: useFakeDemo ? nil : ModelResultStore(),
            gazeHintProvider: gazeProvider,
            taskArbiter: runConfig.allowConcurrentLanes ? ConcurrentTaskArbiter.shared : nil,
            laneID: runConfig.allowConcurrentLanes ? laneID : nil,
            conversationContext: priorTurns,
            prefetchedFrame: useFakeDemo ? nil : preFrame,
            prefetchedPlan: useFakeDemo ? nil : prePlan,
            matchedWorkflowID: resolvedWorkflow?.id,
            matchedWorkflowName: resolvedWorkflow?.name
        )
        sessionQuestionFlags[ObjectIdentifier(session)] = sessionIsQuestion
        if let workflow = resolvedWorkflow {
            sessionWorkflowNames[ObjectIdentifier(session)] = workflow.name
        }
        activeSession = session

        if runConfig.fastCommandRoutingEnabled,
           let matchedFast = FastCommandRouter.match(goal: goal, interactionMode: runConfig.interactionMode),
           case let .scroll(_, dx, dy) = matchedFast {
            relativeScrollMemory.record(deltaX: dx, deltaY: dy, now: Date().timeIntervalSince1970)
        }

        let isInstantFastPath = !useFakeDemo &&
            runConfig.fastCommandRoutingEnabled &&
            FastCommandRouter.isInstant(goal, interactionMode: runConfig.interactionMode)
        let useLiveStream = !useFakeDemo && !isInstantFastPath
        missionRuns[laneID] = mission
        let task = Task { [weak self] in
            guard let self else { return }
            // Also when it never began.
            defer { self.missionRuns.removeValue(forKey: laneID)?.end(.replaced) }
            guard !Task.isCancelled else { return }
            if runConfig.allowConcurrentLanes {
                // Defer target-app ownership until AgentSession.dispatch calls waitForAppAvailability
                // so two concurrent lanes targeting the same app never deadlock on admission.
                guard await ConcurrentTaskArbiter.shared.tryAcquireLane(id: laneID) else {
                    guard self.activeLanes[laneID] != nil else { return }
                    self.appendLog("Task refused: concurrent lane capacity reached.")
                    self.laneCoordinator.removeLane(id: laneID)
                    self.sessionQuestionFlags.removeValue(forKey: ObjectIdentifier(session))
                    self.sessionCardAnswers.removeValue(forKey: ObjectIdentifier(session))
                    self.outcomes[ObjectIdentifier(session)] = nil
                    self.sessionWorkflowNames.removeValue(forKey: ObjectIdentifier(session))
                    self.isRunning = !self.activeLanes.isEmpty
                    self.syncAggregatePausedState()
                    if let remaining = self.activeLanes.values.first {
                        self.activeSession = remaining.session
                        self.activeTask = remaining.task
                        self.isActiveGoalQuestion = self.isQuestionSession(remaining.session)
                        self.activeWorkflowName = self.sessionWorkflowNames[ObjectIdentifier(remaining.session)]
                    } else {
                        self.activeSession = nil
                        self.activeTask = nil
                        self.isActiveGoalQuestion = false
                        self.activeWorkflowName = nil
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
            let result = await session.run(autoDenyConfirmations: false)
            self.missionRuns.removeValue(forKey: laneID)?.end(.finished(result, await session.lastOutcome))
            _ = await consumer.value
            if runConfig.allowConcurrentLanes {
                await ConcurrentTaskArbiter.shared.releaseLane(id: laneID)
            }
            let shouldStopStream = await MainActor.run { () -> Bool in
                self.refreshWorkflowSuggestions()
                guard self.laneCoordinator.removeLane(id: laneID) != nil else { return false }
                self.laneCoordinator.discardPrompts(for: session)
                self.sessionQuestionFlags.removeValue(forKey: ObjectIdentifier(session))
                self.sessionCardAnswers.removeValue(forKey: ObjectIdentifier(session))
                self.outcomes[ObjectIdentifier(session)] = nil
                self.sessionWorkflowNames.removeValue(forKey: ObjectIdentifier(session))
                let stillHasStreamLane = self.activeLanes.values.contains(where: \.useLiveStream)
                if let remaining = self.activeLanes.values.first {
                    self.activeSession = remaining.session
                    self.activeTask = remaining.task
                    self.isActiveGoalQuestion = self.isQuestionSession(remaining.session)
                    self.activeWorkflowName = self.sessionWorkflowNames[ObjectIdentifier(remaining.session)]
                    self.syncAggregatePausedState()
                } else {
                    self.isRunning = false
                    self.isPaused = false
                    self.showingParallelPrompt = false
                    self.activeSession = nil
                    self.isActiveGoalQuestion = false
                    if !self.isShowingDonePill && self.liveReplyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        self.activeWorkflowName = nil
                    }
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
        laneCoordinator.addLane(id: laneID, lane: .init(session: session, task: task, useLiveStream: useLiveStream))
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
        let modeGeneration = voiceSessionManager.start(
            talk: preferredTalkBackend != nil || isFishTalkModeActive,
            monitorMic: config.autoYieldMicToOtherApps
        )
        isFishTalkModeActive = voiceSessionManager.isFishTalkActive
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
            voiceSessionManager.beginExternalSpeech()
            externalLiveSpeechActive = true
            Task { [weak self] in
                guard let self else { return }
                do {
                    try await externalStart()
                } catch {
                    await MainActor.run {
                        guard self.isLiveVoiceMode, self.voiceSessionManager.modeGeneration == modeGeneration else { return }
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

    public func stopLiveVoiceMode() {
        voiceSessionManager.stop()
    }

    private func voiceSessionDidStop() {
        isFishTalkModeActive = false
        turnFlushTask?.cancel()
        turnFlushTask = nil
        voiceInterruptionEpoch &+= 1
        bufferedVoicePreview = ""
        livePartialTranscript = ""

        stopGlideScroll()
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
        finishLiveConfirmation(false)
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
        let startGen = voiceSessionManager.beginTalkStart()
        let store = keychainStore
        Task { @MainActor [weak self] in
            async let fishLookup = store.resolveFishAudioAPIKeyBounded()
            async let brainLookup = store.resolveCredentialBounded(for: provider)
            let (fish, credential) = await (fishLookup, brainLookup)
            guard let self, self.voiceSessionManager.talkStartGeneration == startGen, !self.isRunning else { return }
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

            self.voiceSessionManager.prepareTalk()
            self.startLiveVoiceMode(preferredTalkBackend: backend)
            if self.isLiveVoiceMode { self.statusLabel = "Talk · Fish Audio" }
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
        voiceSessionManager.setTalkActive(active)
        isFishTalkModeActive = active
    }

    func leaveFishTalkModeForActVoice() {
        finishLiveReplyTurn() // Keeps an answer that "act mode" cut short.
        voiceSessionManager.leaveTalkForAct()
    }

    func ownsLiveSocket(_ coordinator: LiveMultimodalCoordinator) -> Bool {
        voiceSessionManager.ownsLiveSocket(coordinator)
    }

    func handleSocketFailure(_ coordinator: LiveMultimodalCoordinator, reason: String) {
        voiceSessionManager.handleSocketFailure(coordinator, reason: reason)
    }

    private func startLiveMultimodalSocket(
        backend: any LiveMultimodalBackend,
        forceAudioPlayback: Bool = false,
        disableDesktopControl: Bool = false
    ) {
        let socketGen = voiceSessionManager.beginSocket(backendName: backend.backendName)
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
                    guard let self, self.voiceSessionManager.socketGeneration == socketGen, self.liveCoordinator != nil else { return }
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
                    guard let self, self.voiceSessionManager.socketGeneration == socketGen,
                          let current = self.liveCoordinator else { return }
                    self.handleSocketFailure(current, reason: reason)
                }
            },
            onActingStateChanged: { [weak self] acting in
                Task { @MainActor [weak self] in
                    guard let self, self.voiceSessionManager.socketGeneration == socketGen,
                          self.liveCoordinator != nil else { return }
                    self.isLiveCoordinatorActing = acting
                }
            }
        )
        statusLabel = "Live Socket…"
        voiceSessionManager.connect(
            coordinator, backend: backend, config: config, forceAudioPlayback: forceAudioPlayback,
            recorder: audioRecorder, screen: liveScreenStream
        )
    }

    private func startFishLive3AgentVoice(apiKey: String) {
        let agentClient = FishAgentClient()
        let generation = voiceSessionManager.modeGeneration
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
                        guard self.isLiveVoiceMode, self.voiceSessionManager.modeGeneration == generation else { return }
                        self.config.fishAgentID = resolvedAgentID
                        self.saveConfig()
                    }
                }
                guard self.isLiveVoiceMode, self.voiceSessionManager.modeGeneration == generation else { return }
                let session = try await agentClient.createSession(
                    apiKey: apiKey,
                    agentID: resolvedAgentID,
                    voiceID: voiceID,
                    systemPrompt: systemPrompt
                )
                let host = URL(string: session.livekitURL)?.host ?? "pinned-host"
                await MainActor.run {
                    guard self.isLiveVoiceMode, self.voiceSessionManager.modeGeneration == generation else { return }
                    self.appendLog("Fish Private Agent verified (\(resolvedAgentID) · pinned \(host)) — streaming via Fish Realtime WebSocket.")
                    self.startFishRealtimeVoice(
                        apiKey: apiKey,
                        createResponse: speakBack,
                        voiceIDOverride: session.voiceID
                    )
                }
            } catch {
                await MainActor.run {
                    guard self.isLiveVoiceMode, self.voiceSessionManager.modeGeneration == generation else { return }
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
        let voiceID = (voiceIDOverride ?? config.fishAudioVoiceID).trimmingCharacters(in: .whitespacesAndNewlines)
        voiceSessionManager.connectFish(
            client,
            apiKey: apiKey,
            voiceID: voiceID,
            createResponse: createResponse,
            inputDeviceUID: config.voiceInputDeviceUID,
            enableHardwareAEC: Self.effectiveHardwareAECEnabled(config: config)
        ) { [weak self] reason in
            self?.appendLog("Fish Realtime unavailable (\(reason)) — switching to local Live VAD.")
            self?.startLocalContinuousVAD()
        }
    }

    private func startLocalContinuousVAD() {
        guard voiceSessionManager.beginLocalVAD() else { return }
        let generation = voiceSessionManager.socketGeneration
        Task { [weak self] in
            guard let self, self.isLiveVoiceMode, self.liveCoordinator == nil else { return }
            guard self.voiceSessionManager.socketGeneration == generation else { return }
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
                            guard let self, self.voiceSessionManager.socketGeneration == generation else { return }
                            self.handleLiveAudioLevel(level)
                        }
                    },
                    onSpeechStart: { [weak self] bargeIn in
                        Task { @MainActor [weak self] in
                            guard let self, self.voiceSessionManager.socketGeneration == generation else { return }
                            self.turnFlushTask?.cancel()
                            self.turnFlushTask = nil
                            self.voiceSpeaker.stop()
                            self.voiceSessionManager.fishRealtimeClient?.interruptOutput()
                            self.livePCMPlayer.interruptAndFlush()
                            self.isSpeakingVoice = false
                            self.statusLabel = bargeIn ? "Listening (Barge-In)…" : "Listening…"
                        }
                    },
                    onUtteranceReady: { [weak self] url in
                        Task { [weak self] in
                            defer { try? FileManager.default.removeItem(at: url) }
                            guard let self, await self.voiceSessionManager.socketGeneration == generation else { return }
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
                                    guard self.voiceSessionManager.socketGeneration == generation else { return }
                                    if preFrame != nil {
                                        self.parkedPrefetchedFrame = preFrame
                                    }
                                    self.handleLiveUtterance(text)
                                }
                            } catch {
                                await MainActor.run {
                                    guard self.voiceSessionManager.socketGeneration == generation else { return }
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
                    guard self.voiceSessionManager.socketGeneration == generation else { return }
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
        voiceSessionManager.startOtherMicMonitor(enabled: config.autoYieldMicToOtherApps)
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
        // On its own "now do it" sounds like background talk, so it must not reach the decision model.
        let continuesTalk = VoiceIntentRouter.isGoAhead(rawText)
            && lastTalkReplyAt.map { Date().timeIntervalSince($0) <= Self.goAheadWindowSeconds } == true
        if config.decisionModelEnabled, !continuesTalk, case let .command(text) = intent {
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
            if isRunning && (!isPaused || humanYield.isWaiting) { setLanesPaused(true, reason: "Paused by voice") }
            // A session that was already waiting sends no new event, so its label changes here.
            if isPaused { statusLabel = "Paused"; liveActionVerb = "Paused" }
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
        lastTurnTimestamp = Date()
        conversationTurns.append(turn)
        Self.trimConversationTurns(&conversationTurns, maxStored: Self.maxStoredConversationTurns)
    }

    static func trimConversationTurns(
        _ turns: inout [ConversationTurn],
        maxStored: Int = maxStoredConversationTurns
    ) {
        guard maxStored > 0 else {
            turns.removeAll()
            return
        }
        guard turns.count > maxStored else { return }
        let maxProtected = min(PlannerPrompt.maxPinnedConversationDirectives, maxStored / 2)
        let pinnedIndices = turns.indices.filter { PlannerPrompt.isConversationMemoryDirective(turns[$0]) }
        let protected = Set(pinnedIndices.suffix(maxProtected))
        var toRemove = turns.count - maxStored
        var kept: [ConversationTurn] = []
        kept.reserveCapacity(maxStored)
        for (index, turn) in turns.enumerated() {
            if toRemove > 0 && !protected.contains(index) {
                toRemove -= 1
                continue
            }
            kept.append(turn)
        }
        if kept.count > maxStored {
            kept.removeFirst(kept.count - maxStored)
        }
        turns = kept
    }

    /// Silent Act by default: ONLY speaks audio when `config.voiceSpeakBackEnabled == true`.
    private func speakUpdate(_ text: String, isQuestionAnswer: Bool = false, isNewReply: Bool = true, workflowName: String? = nil) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let sanitized = VoiceSpeaker.sanitizeForSpeech(trimmed, maxChars: 200)
        if !sanitized.isEmpty { lastSpokenText = sanitized }
        // Status text must not replace an answer the user is still reading.
        let showsStatus = !config.voiceSpeakBackEnabled && !sanitized.isEmpty && !isShowingQuestionAnswerCard
        if isQuestionAnswer || showsStatus {
            showLiveReply(isQuestionAnswer ? trimmed : sanitized, isQuestionAnswer: isQuestionAnswer, isNewReply: isNewReply, workflowName: workflowName)
            liveReplyTurnSealed = true
            hasPendingLiveReplyTurn = false
        }
        guard config.voiceSpeakBackEnabled else { return }

        guard Self.voiceEngineAllowed(for: config.provider, engine: config.voiceEngine) else {
            appendLog("Cloud voice disabled because the selected model provider is local-only; captions remain active.")
            return
        }

        if let realtime = voiceSessionManager.fishRealtimeClient,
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
        laneCoordinator.presentNextConfirmation()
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

    private func clearPendingConfirmationState() {
        laneCoordinator.takeConfirmationOwner()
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
        laneCoordinator.grantConfirmationGrace()
        if liveConfirmation != nil { finishLiveConfirmation(true); return }
        stopGlideScroll()
        let owner = confirmationOwner
        clearPendingConfirmationState()
        laneCoordinator.presentNextConfirmation()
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
        laneCoordinator.clearTakeoverGrace()
        if liveConfirmation != nil { finishLiveConfirmation(false); return }
        stopGlideScroll()
        let owner = confirmationOwner
        clearPendingConfirmationState()
        laneCoordinator.presentNextConfirmation()
        guard let session = owner else { return }
        Task {
            await session.resolveConfirmation(.deny)
        }
    }

    /// Continue past a Skydive `confirm MILLISECONDS X,Y` review pause immediately.
    public func approveReview() {
        guard pendingReview != nil else { return }
        laneCoordinator.grantReviewGrace()
        reviewClearTask?.cancel()
        reviewClearTask = nil
        let owner = laneCoordinator.takeReviewOwner()
        pendingReview = nil
        laneCoordinator.presentNextConfirmation()
        guard let session = owner else { return }
        Task { await session.resolveConfirmation(.allowOnce) }
    }

    /// Cancel the current turn while a Skydive review pause is waiting.
    public func cancelReview() {
        guard pendingReview != nil else { return }
        laneCoordinator.clearTakeoverGrace()
        reviewClearTask?.cancel()
        reviewClearTask = nil
        let owner = laneCoordinator.takeReviewOwner()
        pendingReview = nil
        laneCoordinator.presentNextConfirmation()
        guard let session = owner else { return }
        Task { await session.resolveConfirmation(.deny) }
    }

    public func pauseOrResume() {
        setLanesPaused(!isPaused)
    }

    private func setLanesPaused(_ paused: Bool, reason: String = "Paused by user", byPerson: Bool = true) {
        if paused && byPerson {
            humanYield.hold(activeLanes.values.map(\.session))
        } else if paused {
            humanYield.stopWaiting()
        } else {
            humanYield.cancel()
        }
        let sessions = laneCoordinator.setAllLanesPaused(paused)
        guard !sessions.isEmpty else { return }
        if paused {
            cancelSpeculativePreplan()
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
        humanYield.cancel()
        lastTalkReplyAt = nil
        pendingQuestion = nil
        // A duplex live session clicks and types from its own queue, outside the task lanes
        // cancelled below, and the model can start the next action by itself. A kill switch
        // has to end that session; local Live Voice only listens, so it keeps running.
        if endLiveSession, liveCoordinator != nil {
            stopLiveVoiceMode()
        }
        stopGlideScroll()
        let lanesToStop = laneCoordinator.clearForEmergencyStop()
        showingParallelPrompt = false
        cancelSpeculativePreplan()
        parkedPrefetchedFrame = nil
        for (_, lane) in lanesToStop {
            lane.task.cancel()
        }
        activeTask?.cancel()
        donePillResetTask?.cancel()
        donePillResetTask = nil
        isShowingDonePill = false
        liveActionVerb = ""
        voiceSpeaker.stop()
        voiceSessionManager.fishRealtimeClient?.interruptOutput()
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
        sessionQuestionFlags.removeAll()
        sessionCardAnswers.removeAll()
        sessionWorkflowNames.removeAll()
        activeWorkflowName = nil
        if liveReplyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            liveReplyWorkflowName = nil
        }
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

    private func isLiveActUnrelated(exemptLive: Bool, promptHasSessionOwner: Bool) -> Bool {
        guard isLiveVoiceMode, liveCoordinator != nil, isLiveCoordinatorActing,
              config.interactionMode == .act, config.reviewMode != .dryRun else {
            return false
        }
        return !exemptLive || promptHasSessionOwner
    }

    private func pauseUnrelatedProducers(_ exemption: TaskLaneCoordinator.TakeoverExemption) {
        if glideScrollTask != nil {
            stopGlideScroll()
            appendLog("Stopped auto-scroll — manual mouse/keyboard takeover")
        }
        if let coordinator = liveCoordinator,
           isLiveActUnrelated(exemptLive: exemption.live, promptHasSessionOwner: exemption.sessionID != nil) {
            isLiveCoordinatorActing = false
            Task {
                await coordinator.cancelActiveTools(reason: "Cancelled live action — manual mouse/keyboard takeover")
            }
            appendLog("Cancelled live action — manual mouse/keyboard takeover")
            if !isRunning {
                statusLabel = "Live Voice…"
            }
        }
        let sessions = laneCoordinator.pauseUnrelatedLanes(exemption)
        guard !sessions.isEmpty else { return }
        continueWhenPersonPauses(sessions)
        cancelSpeculativePreplan()
        Task {
            await withTaskGroup(of: Void.self) { group in
                for session in sessions {
                    group.addTask {
                        await session.pause(reason: "Paused — manual mouse/keyboard takeover")
                    }
                }
            }
        }
    }

    public func handleHumanTakeover(now: ContinuousClock.Instant = .now) {
        if let exemption = laneCoordinator.takeoverExemption(now: now) {
            pauseUnrelatedProducers(exemption)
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
        setLanesPaused(true, reason: "Paused — manual mouse/keyboard takeover", byPerson: false)
        continueWhenPersonPauses(activeLanes.values.map(\.session))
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
        let exemption = laneCoordinator.promptExemption
        let hasUnrelatedLanes = laneCoordinator.hasUnrelatedActiveLanes(exemption)
        let hasUnrelatedLive = isLiveActUnrelated(
            exemptLive: exemption.live,
            promptHasSessionOwner: exemption.sessionID != nil
        )
        let unrelatedActive = hasPrompt && (glideScrollTask != nil || hasUnrelatedLanes || hasUnrelatedLive)
        let hasActiveUnpausedLane = isRunning && (!isPaused || laneCoordinator.hasUnpausedLane)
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
        addAnnotation(annotation, isQuestionAnswer: false)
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
            "enableDexterLocator": config.enableDexterLocator,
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
            "autoChooseModel": config.autoChooseModel,
            "gazeTrackingEnabled": config.gazeTrackingEnabled,
            "allowConcurrentLanes": config.allowConcurrentLanes,
            "resumeAfterTakeover": config.resumeAfterTakeover,
            "activeLaneCount": activeLaneCount,
            "liveMultimodalBackendReady": voiceSessionManager.liveMultimodalBackendReady,
            "liveMultimodalBackendName": voiceSessionManager.liveMultimodalBackendName,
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
                guard laneCoordinator.admitConfirmation(event, from: session) else { return }
            case .confirmReview:
                // A timed review must never expire unseen behind another prompt.
                guard laneCoordinator.admitReview(from: session) else {
                    Task { await session.resolveConfirmation(.deny) }
                    return
                }
            case .askedUser:
                laneCoordinator.discardPrompts(for: session)
            case .stopped, .completed, .failed:
                laneCoordinator.discardPrompts(for: session)
                if activeLanes.count > 1 {
                    if case let .completed(summary) = event {
                        let wfName = sessionWorkflowNames[ObjectIdentifier(session)]
                        appendLog(wfName.map { "✓ Workflow \"\($0)\" (lane finished): \(summary)" } ?? "Lane finished: \(event)")
                        if isQuestionSession(session) {
                            let cardAnswer = sessionCardAnswers[ObjectIdentifier(session)]
                            let answer = cardAnswer ?? summary
                            let alreadyDisplayed = cardAnswer.map {
                                isShowingQuestionAnswerCard && liveReplyText == String($0.prefix(1_200))
                            } ?? false
                            appendConversationTurn(ConversationTurn(role: .assistant, text: answer, isQuestion: false))
                            speakUpdate(answer, isQuestionAnswer: true, isNewReply: !alreadyDisplayed, workflowName: wfName)
                        }
                    } else if let outcome = outcome(of: session), outcome.status == .unverified {
                        appendLog("Lane finished: \(outcome.headline) — \(outcome.summary)")
                        appendConversationTurn(ConversationTurn(role: .assistant, text: outcome.summary, isQuestion: false))
                        speakUpdate(outcome.summary, workflowName: workflowName(for: session))
                    } else {
                        appendLog("Lane finished: \(event)")
                    }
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
            outcomes[session.map(ObjectIdentifier.init)] = nil
            activeRunMode = mode
            donePillResetTask?.cancel()
            donePillResetTask = nil
            isShowingDonePill = false
            // A takeover can pause the session before this first event arrives; keep saying so.
            guard !isPaused else { return }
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
            guard !NumberedControls.shared.isOutdated(annotation) else { break }
            let isQuestion = isQuestionSession(session)
            if let session, isQuestion, annotation.style == .card {
                let trimmed = annotation.label.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { sessionCardAnswers[ObjectIdentifier(session)] = trimmed }
            }
            addAnnotation(annotation, isQuestionAnswer: isQuestion, workflowName: workflowName(for: session))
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
                    self.laneCoordinator.takeReviewOwner()
                    self.laneCoordinator.presentNextConfirmation()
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
            if let session {
                laneCoordinator.markPaused(session: session)
                // The session stepped aside because another app came forward, usually the person's.
                if reason.localizedCaseInsensitiveContains("paused for safety") { continueWhenPersonPauses([session]) }
            }
            if activeLanes.isEmpty {
                isPaused = true
            } else {
                syncAggregatePausedState()
            }
            if pendingConfirmation == nil && pendingReview == nil {
                let label = humanYield.isWaiting ? "Waiting for you…" : "Paused"
                liveActionVerb = label
                statusLabel = label
                if config.showCompanionPointer {
                    buddy.setWaiting(verb: label)
                }
            }
            appendLog("Paused: \(reason)")
            if !humanYield.isWaiting && !reason.localizedCaseInsensitiveContains("manual mouse") {
                speakUpdate(reason)
            }

        case .resumed:
            if let session {
                laneCoordinator.markResumed(session: session)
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

        case let .outcome(outcome):
            outcomes[session.map(ObjectIdentifier.init)] = outcome

        case let .stopped(reason) where outcome(of: session)?.status == .unverified:
            showUnconfirmed(reason, headline: outcome(of: session)?.headline ?? "", workflowName: workflowName(for: session))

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
            if liveReplyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                activeWorkflowName = nil
            }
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
            speakUpdate(utterance, isQuestionAnswer: isQuestionSession(session), workflowName: workflowName(for: session))

        case let .askedUser(question):
            let hasOtherLanes = activeLanes.count > 1
            if !hasOtherLanes {
                isRunning = false
                isPaused = false
                liveActionVerb = ""
                statusLabel = isLiveVoiceMode ? "Live Voice · Reply" : "Waiting for reply"
            }
            pendingQuestionOriginalGoal = (session ?? activeSession).map { Self.originalGoal(from: $0.goal) }
            pendingQuestion = question
            appendConversationTurn(ConversationTurn(role: .assistant, text: question, isQuestion: true))
            appendLog("? \(question)")
            playCueKind("confirm")
            if !hasOtherLanes && config.showCompanionPointer {
                buddy.setWaiting(verb: "Waiting for reply")
            }
            speakUpdate(question, workflowName: workflowName(for: session))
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
            let cardAnswer = session.flatMap { sessionCardAnswers[ObjectIdentifier($0)] }
            let answer = cardAnswer ?? summary
            let alreadyDisplayed = cardAnswer.map {
                isShowingQuestionAnswerCard && liveReplyText == String($0.prefix(1_200))
            } ?? false
            appendConversationTurn(ConversationTurn(role: .assistant, text: answer, isQuestion: false))
            let workflowName = session.flatMap { sessionWorkflowNames[ObjectIdentifier($0)] }
            activeWorkflowName = workflowName
            appendLog(workflowName.map { "✓ Workflow \"\($0)\": \(summary)" } ?? "✓ \(summary)")
            playCueKind("done")
            triggerDonePill(message: workflowName.map { "Done · \($0)" } ?? "Done")
            if config.showCompanionPointer {
                buddy.setDone(ok: true, verb: "Done")
            }
            speakUpdate(answer, isQuestionAnswer: cardAnswer != nil || isQuestionSession(session), isNewReply: !alreadyDisplayed, workflowName: workflowName)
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
            if liveReplyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                activeWorkflowName = nil
            }
            appendLog("✗ \(error)")
            playCueKind("error")
            if config.showCompanionPointer {
                buddy.setDone(ok: false, verb: "Error")
            }
            scheduleCompanionClear()
        }
    }

    /// Something may have been sent and nobody could check it: neither done nor simply stopped, so it is said aloud.
    private func showUnconfirmed(_ reason: String, headline: String, workflowName: String?) {
        onSpatialTargetUpdated?(nil)
        reviewClearTask?.cancel()
        reviewClearTask = nil
        pendingReview = nil
        isRunning = false
        isPaused = false
        liveActionVerb = ""
        isShowingDonePill = false
        statusLabel = headline
        appendConversationTurn(ConversationTurn(role: .assistant, text: reason, isQuestion: false))
        appendLog("? \(headline): \(reason)")
        playCueKind("confirm")
        if config.showCompanionPointer { buddy.setDone(ok: false, verb: headline) }
        speakUpdate(reason, workflowName: workflowName)
        scheduleCompanionClear()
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
        case .menu:
            return "Using the menu…"
        case .page:
            return "Working in the web page…"
        case let .mac(command):
            return command.operation.changesSomething ? "Making the change…" : "Looking it up…"
        case let .orchestrate(command):
            return "Running \(command.kind.rawValue)…"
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

    private func addAnnotation(_ annotation: ScreenAnnotation, isQuestionAnswer: Bool? = nil, workflowName: String? = nil) {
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
        let overflow = ScreenAnnotation.overflow(in: annotations)
        if !overflow.isEmpty {
            for id in overflow {
                annotationExpirationTasks[id]?.cancel()
                annotationExpirationTasks.removeValue(forKey: id)
            }
            annotations.removeAll { overflow.contains($0.id) }
        }
        refreshLastAnswerCardText()
        if annotation.style == .card && (isQuestionAnswer ?? isActiveGoalQuestion) {
            questionAnnotationIDs.insert(annotation.id)
            let trimmed = annotation.label.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                showLiveReply(trimmed, isQuestionAnswer: true, workflowName: workflowName)
                liveReplyTurnSealed = true
                hasPendingLiveReplyTurn = false
            }
        }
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
