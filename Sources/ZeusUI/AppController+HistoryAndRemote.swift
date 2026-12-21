import AppKit
import CoreGraphics
import Foundation
import ZeusBrain
import ZeusCore
import ZeusDesktop
import ZeusVoice
import AVFoundation

extension AppController {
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
        let index = HistoryIndex(backend: .sqlite)
        let count = (try? index.reindex(force: true)) ?? 0
        appendLog("Indexed \(count) session(s) into SQLite history.")
        return count
    }

    /// Exports the most recent recorded session as a `.mov` movie (with any
    /// recorded narration audio) into ~/Movies/Zeus.
    public func exportLatestSessionMovie() async {
        let history = HistoryStore()
        guard let latest = history.recent(limit: 1).first else {
            movieExportMessage = "No recorded sessions to export yet."
            return
        }
        do {
            let transcript = try history.transcript(sessionID: latest.id)
            let moviesDirectory = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Movies/Zeus", isDirectory: true)
            try? FileManager.default.createDirectory(at: moviesDirectory, withIntermediateDirectories: true)
            let outputURL = moviesDirectory.appendingPathComponent("zeus-\(latest.id).mov")
            let result = try await SessionMovieExporter.export(
                MovieExportRequest(
                    transcript: transcript,
                    outputURL: outputURL,
                    sessionsDirectory: history.directory
                )
            )
            let liveNote = result.liveFrameCount > 0 ? ", \(result.liveFrameCount) live captures" : ""
            movieExportMessage = "Exported \(result.videoFrameCount) frames (\(String(format: "%.1f", result.durationSeconds))s\(liveNote)) → \(result.outputURL.path)"
            appendLog("Movie exported: \(result.outputURL.path)")
        } catch {
            movieExportMessage = "Movie export failed: \(error.localizedDescription)"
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

    public func openHistoryConsole() {
        isHistoryConsoleOpen = true
        refreshHistoryConsole()
    }

    /// Opens the History Console state and asks the UI layer to present its window.
    public func requestHistoryConsole() {
        openHistoryConsole()
        onRequestOpenHistoryConsole?()
    }

    public func closeHistoryConsole() {
        isHistoryConsoleOpen = false
    }

    public func refreshHistoryConsole() {
        historyConsoleSessions = historyConsoleModel.sessions(query: historyConsoleQuery)
        if let selected = historyConsoleSelectedID,
           !historyConsoleSessions.contains(where: { $0.id == selected }) {
            historyConsoleSelectedID = nil
            historyConsoleTranscript = nil
            historyConsoleReplayIndex = nil
        }
        if historyConsoleSelectedID == nil, let first = historyConsoleSessions.first {
            selectHistorySession(first.id)
        }
    }

    public func selectHistorySession(_ id: String) {
        historyConsoleSelectedID = id
        let transcript = historyConsoleModel.transcript(sessionID: id)
        historyConsoleTranscript = transcript
        historyConsoleReplayIndex = (transcript?.steps.isEmpty == false) ? 0 : nil
    }

    public func setHistoryReplayIndex(_ index: Int?) {
        guard let transcript = historyConsoleTranscript, !transcript.steps.isEmpty else {
            historyConsoleReplayIndex = nil
            return
        }
        guard let index else {
            historyConsoleReplayIndex = nil
            return
        }
        historyConsoleReplayIndex = min(max(index, 0), transcript.steps.count - 1)
    }

    public func historyReplayNext() {
        let count = historyConsoleTranscript?.steps.count ?? 0
        historyConsoleReplayIndex = HistoryConsoleModel.nextReplayIndex(after: historyConsoleReplayIndex, stepCount: count)
    }

    public func historyReplayPrevious() {
        let count = historyConsoleTranscript?.steps.count ?? 0
        historyConsoleReplayIndex = HistoryConsoleModel.previousReplayIndex(before: historyConsoleReplayIndex, stepCount: count)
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
}
