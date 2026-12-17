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
    public let createdAt = Date()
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
    @Published public var pendingConfirmation: (step: Int, action: DesktopAction, reason: String)?
    @Published public var reticleHighlight: ReticleHighlight?
    @Published public var annotations: [ScreenAnnotation] = []
    @Published public var setOfMarksElements: [UIElementSummary] = []

    @Published public var lastPingMessage: String?
    @Published public var isPinging: Bool = false

    public var onAgentActiveChanged: ((Bool) -> Void)?

    public let configStore: ConfigStore
    public let keychainStore: KeychainStore
    private let audioRecorder = AudioRecorder()

    private var activeSession: AgentSession?
    private var activeTask: Task<Void, Never>?
    private var reticleClearTask: Task<Void, Never>?

    public init(
        configStore: ConfigStore = ConfigStore(),
        keychainStore: KeychainStore = KeychainStore()
    ) {
        self.configStore = configStore
        self.keychainStore = keychainStore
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
        if isRunning {
            emergencyStop()
        }
        startSession(
            goal: "Highlight target control safely (Dry-Run Preview)",
            useFakeDemo: true,
            forcedMode: .guide,
            forcedReview: .dryRun
        )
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
        statusLabel = "Starting…"
        appendLog("Goal: \(goal)")

        var runConfig = config
        if let forcedMode { runConfig.interactionMode = forcedMode }
        if let forcedReview { runConfig.reviewMode = forcedReview }

        let planner: VisionPlannerClient = useFakeDemo
            ? DemoScriptedClient()
            : ProviderFactory.makeClient(config: runConfig, keychain: keychainStore)
        let capturer: ScreenCapturing = useFakeDemo
            ? SyntheticScreenCapture()
            : ScreenCaptureKitDriver()
        let driver: DesktopInputDriver = (useFakeDemo || runConfig.reviewMode == .dryRun || runConfig.interactionMode == .guide)
            ? DryRunInputDriver()
            : CoreGraphicsInputDriver()

        let session = AgentSession(
            goal: goal,
            config: runConfig,
            planner: planner,
            capturer: capturer,
            inputDriver: driver
        )
        activeSession = session

        activeTask = Task { [weak self] in
            guard let self else { return }
            let consumer = Task {
                for await event in session.events {
                    await MainActor.run {
                        self.handle(event: event)
                    }
                }
            }
            _ = await session.run(autoDenyConfirmations: false)
            _ = await consumer.value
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
        annotations.removeAll()
        reticleHighlight = nil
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
            statusLabel = "Step #\(step): \(action.toolName)"

        case let .resolvedTarget(_, lx, ly, label):
            showReticle(x: lx, y: ly, label: label, isDryRun: config.reviewMode == .dryRun)

        case let .annotated(annotation):
            annotations.append(annotation)
            if annotations.count > 8 {
                annotations.removeFirst(annotations.count - 8)
            }
            appendLog("Highlight: \(annotation.label)")

        case .annotationsCleared:
            annotations.removeAll()

        case let .steered(directive):
            appendLog("Steered: \(directive)")

        case let .awaitingConfirmation(step, action, reason):
            statusLabel = "Approval Needed"
            pendingConfirmation = (step, action, reason)

        case let .dryRunPreview(_, action, lx, ly, _):
            statusLabel = "Dry Run"
            if let lx, let ly {
                showReticle(x: lx, y: ly, label: "DRY RUN · \(action.summary)", isDryRun: true)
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

        case .resumed:
            isPaused = false
            statusLabel = "Running"
            appendLog("Resumed")

        case let .stopped(reason):
            isRunning = false
            isPaused = false
            statusLabel = "Stopped"
            appendLog("Stopped: \(reason)")

        case let .completed(summary):
            isRunning = false
            isPaused = false
            statusLabel = "Done"
            appendLog("✓ \(summary)")

        case let .failed(error):
            isRunning = false
            isPaused = false
            statusLabel = "Error"
            appendLog("✗ \(error)")
        }
    }

    private func showReticle(x: Double, y: Double, label: String, isDryRun: Bool) {
        reticleHighlight = ReticleHighlight(logicalX: x, logicalY: y, label: label, isDryRun: isDryRun)
        reticleClearTask?.cancel()
        reticleClearTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1600))
            guard !Task.isCancelled else { return }
            self?.reticleHighlight = nil
        }
    }

    private func appendLog(_ text: String) {
        stepLogs.append(text)
        if stepLogs.count > 12 {
            stepLogs.removeFirst(stepLogs.count - 12)
        }
    }
}
