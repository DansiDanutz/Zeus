import AppKit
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
    @Published public var whisperStatus: WhisperStatus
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
    @Published public var micLevel: Float = 0.0
    @Published public var stepLogs: [String] = []
    @Published public var isActivityExpanded: Bool = false
    @Published public var pendingConfirmation: (step: Int, action: DesktopAction, reason: String)?
    @Published public var reticleHighlight: ReticleHighlight?
    @Published public var annotations: [ScreenAnnotation] = []
    @Published public var setOfMarksElements: [UIElementSummary] = []

    @Published public var lastPingMessage: String?
    @Published public var isPinging: Bool = false

    public var onAgentActiveChanged: ((Bool) -> Void)?

    public let configStore: ConfigStore
    public let keychainStore: KeychainStore
    public let learningStore: SelfLearningStore
    private let audioRecorder = AudioRecorder()
    private let voiceSpeaker = VoiceSpeaker()
    private let liveScreenStream = LiveScreenStream(ringCapacity: 4)

    private var activeSession: AgentSession?
    private var activeTask: Task<Void, Never>?
    private var reticleClearTask: Task<Void, Never>?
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
        self.readiness = nil
    }

    public func refreshReadiness() async {
        permissions = PermissionInspector.currentStatus()
        whisperStatus = VoiceTranscriber.inspectStatus()
        let ollama = await OllamaDiscovery.discover()
        ollamaReachable = ollama.reachable
        ollamaModels = ollama.models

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

    public func saveConfig() {
        try? configStore.save(config)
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
        activeTask?.cancel()
        pendingConfirmation = nil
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
            learningStore: learningStore
        )
        activeSession = session

        let useLiveStream = !useFakeDemo
        activeTask = Task { [weak self] in
            guard let self else { return }
            if useLiveStream {
                try? await self.liveScreenStream.start(
                    maxDimension: 1440,
                    blackoutBundleIDs: runConfig.privacyBlackoutBundleIDs,
                    frameRate: 10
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
            }
        }
    }

    public func toggleVoiceRecording() {
        if isListeningVoice {
            stopVoiceAndSubmit()
        } else {
            startVoiceRecording()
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

        Task {
            defer { try? FileManager.default.removeItem(at: url) }
            do {
                let text = try await VoiceTranscriber.transcribe(audioFileURL: url)
                await MainActor.run {
                    if text.isEmpty {
                        self.statusLabel = "No speech detected"
                    } else {
                        self.appendLog("Voice: \"\(text)\"")
                        self.submitOrSteer(text: text)
                    }
                }
            } catch {
                await MainActor.run {
                    self.statusLabel = "Voice failed"
                    self.appendLog("Transcription error: \(error.localizedDescription)")
                }
            }
        }
    }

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
        Task {
            await liveScreenStream.stop()
        }
        guard let session = activeSession else {
            isRunning = false
            isPaused = false
            statusLabel = "Stopped"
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
            "whisperReady": whisperStatus.isReady,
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
            if config.voiceSpeakBackEnabled {
                voiceSpeaker.speak("Approval needed for \(action.summary).")
            }

        case let .dryRunPreview(_, action, lx, ly, _):
            statusLabel = "Dry Run"
            if let lx, let ly {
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
            if config.voiceSpeakBackEnabled && !reason.localizedCaseInsensitiveContains("manual mouse") {
                voiceSpeaker.speak(reason)
            }

        case .resumed:
            isPaused = false
            statusLabel = "Running"
            appendLog("Resumed")

        case let .stopped(reason):
            isRunning = false
            isPaused = false
            statusLabel = "Stopped"
            appendLog("Stopped: \(reason)")

        case let .learned(summary):
            appendLog("🧠 \(summary)")

        case let .completed(summary):
            isRunning = false
            isPaused = false
            statusLabel = "Done"
            appendLog("✓ \(summary)")
            if config.voiceSpeakBackEnabled {
                voiceSpeaker.speak(summary)
            }

        case let .failed(error):
            isRunning = false
            isPaused = false
            statusLabel = "Error"
            appendLog("✗ \(error)")
        }
    }

    private func addAnnotation(_ annotation: ScreenAnnotation) {
        annotationExpirationTasks[annotation.id]?.cancel()
        annotations.removeAll { $0.id == annotation.id }
        annotations.append(annotation)
        if annotations.count > 8 {
            let overflow = annotations.count - 8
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
