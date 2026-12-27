import Foundation
import ZeusBrain
import ZeusCore
import ZeusDesktop
import ZeusVoice

@MainActor
final class VoiceSessionManager {
    struct Dependencies: Sendable {
        var guardChanged: @MainActor @Sendable () -> Void = {}
        var yieldMic: @MainActor @Sendable (String) -> Void = { _ in }
        var stopped: @MainActor @Sendable () -> Void = {}
        var stopPCM: @MainActor @Sendable () -> Void = {}
        var stopScreenIfUnused: @MainActor @Sendable () async -> Void = {}
        var talkFailed: @MainActor @Sendable (String) -> Void = { _ in }
        var fallback: @MainActor @Sendable (String) -> Void = { _ in }
        var switchingToAct: @MainActor @Sendable () -> Void = {}
        var startAct: @MainActor @Sendable () -> Void = {}
        var level: @MainActor @Sendable (Float) -> Void = { _ in }
        var microphoneError: @MainActor @Sendable (String) -> Void = { _ in }
        var connected: @MainActor @Sendable (String) -> Void = { _ in }
    }

    var dependencies: Dependencies
    private var voiceSession = VoiceSessionStateMachine()
    var mode: VoiceSessionMode { voiceSession.mode }
    var modeGeneration: UInt64 { voiceSession.modeGeneration }
    var socketGeneration: UInt64 { voiceSession.socketGeneration }
    var talkStartGeneration: UInt64 { voiceSession.talkStartGeneration }
    var isFishTalkActive: Bool { voiceSession.isFishTalkActive }

    init(dependencies: Dependencies = .init()) {
        self.dependencies = dependencies
    }

    private(set) var fishRealtimeClient: FishRealtimeClient?
    private(set) var liveCoordinator: LiveMultimodalCoordinator? {
        didSet { dependencies.guardChanged() }
    }
    var isLiveCoordinatorActing: Bool = false {
        didSet { dependencies.guardChanged() }
    }
    var liveMultimodalBackendReady: Bool = false
    var liveMultimodalBackendName: String = ""

    var turnAssembler = VoiceTurnAssembler()
    var partialClauseDetector = StablePartialClauseDetector()
    var speculativeTask: Task<Void, Never>?
    var parkedPreplan: SpeculativePreplan?
    var parkedPrefetchedFrame: CapturedFrame?
    private var livePCMContinuation: AsyncStream<Data>.Continuation?
    private var liveSocketTask: Task<Void, Never>?
    private var otherMicMonitorTask: Task<Void, Never>?

    static func effectiveHardwareAECEnabled(config: ZeusConfig, forceAudioPlayback: Bool = false) -> Bool {
        VoiceSessionStateMachine.effectiveHardwareAECEnabled(config: config, forceAudioPlayback: forceAudioPlayback)
    }

    func syncLiveVoice(_ active: Bool) { voiceSession.syncLiveVoice(active) }
    func setTalkActive(_ active: Bool) { voiceSession.setTalkActive(active) }
    func beginTalkStart() -> UInt64 { voiceSession.beginTalkStart() }

    func prepareTalk() {
        if voiceSession.isLiveVoiceActive { stop() }
        setTalkActive(true)
    }

    @discardableResult
    func start(talk: Bool, monitorMic: Bool = false) -> UInt64 {
        let generation = voiceSession.beginMode(talk ? .fishDuplexTalk : .localVAD)
        startOtherMicMonitor(enabled: monitorMic)
        return generation
    }

    func beginExternalSpeech() { voiceSession.refineMode(.externalLiveSpeech) }

    func beginLocalVAD() -> Bool {
        guard voiceSession.isLiveVoiceActive, !isFishTalkActive, liveCoordinator == nil else { return false }
        voiceSession.refineMode(.localVAD)
        return true
    }

    func beginSocket(backendName: String) -> UInt64 {
        voiceSession.refineMode(.liveMultimodalAct(backendName: backendName))
        return voiceSession.beginSocket()
    }

    func cancelSpeculation(resetDetector: Bool) {
        speculativeTask?.cancel()
        speculativeTask = nil
        parkedPreplan = nil
        if resetDetector { partialClauseDetector.reset() }
    }

    func stop() {
        voiceSession.stopAll()
        turnAssembler.reset()
        cancelSpeculation(resetDetector: true)
        parkedPrefetchedFrame = nil
        otherMicMonitorTask?.cancel()
        otherMicMonitorTask = nil
        shutdownTransport()
        dependencies.stopped()
    }

    func connectFish(
        _ client: FishRealtimeClient, apiKey: String, voiceID: String, createResponse: Bool,
        inputDeviceUID: String? = nil, enableHardwareAEC: Bool = true,
        onFailure: @escaping @MainActor @Sendable (String) -> Void
    ) {
        fishRealtimeClient?.disconnect()
        fishRealtimeClient = client
        let generation = modeGeneration
        Task { [weak self] in
            guard let self, self.fishRealtimeClient === client else { return }
            do {
                try await client.connect(
                    apiKey: apiKey,
                    instructions: "You are Zeus, a concise macOS desktop assistant. Acknowledge commands briefly and clearly.",
                    voiceReferenceID: voiceID.isEmpty ? nil : voiceID,
                    createResponse: createResponse,
                    inputDeviceUID: inputDeviceUID,
                    enableHardwareAEC: enableHardwareAEC
                )
            } catch {
                guard self.modeGeneration == generation, self.fishRealtimeClient === client else { return }
                client.disconnect()
                self.fishRealtimeClient = nil
                onFailure(error.localizedDescription)
            }
        }
    }

    func shutdownTransport() {
        detachSocket()
        fishRealtimeClient?.disconnect()
        fishRealtimeClient = nil
    }

    private func detachSocket() {
        let coordinator = liveCoordinator
        coordinator?.requestStop()
        liveCoordinator = nil
        isLiveCoordinatorActing = false
        livePCMContinuation?.finish()
        livePCMContinuation = nil
        liveSocketTask?.cancel()
        liveSocketTask = nil
        if let coordinator {
            Task { [weak self] in
                await coordinator.stop()
                guard let self, self.liveCoordinator == nil else { return }
                await self.dependencies.stopScreenIfUnused()
            }
        }
    }

    @discardableResult
    func leaveTalkForAct() -> Task<Void, Never>? {
        guard isFishTalkActive else { return nil }
        stop()
        let generation = modeGeneration
        dependencies.switchingToAct()
        return Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard let self, self.modeGeneration == generation, self.mode == .idle else { return }
            self.dependencies.startAct()
        }
    }

    func ownsLiveSocket(_ coordinator: LiveMultimodalCoordinator) -> Bool {
        voiceSession.isLiveVoiceActive && liveCoordinator === coordinator
    }

    func handleSocketFailure(_ coordinator: LiveMultimodalCoordinator, reason: String) {
        guard ownsLiveSocket(coordinator) else { return }
        switch voiceSession.handleSocketFailure() {
        case .ignore: return
        case .stopTalk:
            stop()
            dependencies.talkFailed(reason)
        case .fallBackToLocalVAD:
            detachSocket()
            dependencies.stopPCM()
            dependencies.fallback(reason)
        }
    }

    func startOtherMicMonitor(enabled: Bool) {
        otherMicMonitorTask?.cancel()
        otherMicMonitorTask = nil
        guard enabled else { return }
        let initialActive = OtherMicMonitor.activeExternalRecordingBundleIDs()
        otherMicMonitorTask = Task { [weak self] in
            var tracker = ExternalMicYieldTracker(initialActive: initialActive)
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { break }
                if let externalApp = tracker.poll(
                    currentActive: OtherMicMonitor.activeExternalRecordingBundleIDs()
                ) {
                    self?.dependencies.yieldMic("Yielded mic to \(externalApp)")
                    break
                }
            }
        }
    }

    func install(_ coordinator: LiveMultimodalCoordinator) {
        detachSocket()
        liveCoordinator = coordinator
    }

    func connect(
        _ coordinator: LiveMultimodalCoordinator, backend: any LiveMultimodalBackend,
        config: ZeusConfig, forceAudioPlayback: Bool, recorder: AudioRecorder, screen: LiveScreenStream
    ) {
        install(coordinator)
        let deviceUID = config.voiceInputDeviceUID
        let hardwareAEC = Self.effectiveHardwareAECEnabled(config: config, forceAudioPlayback: forceAudioPlayback)

        let socketTask = Task { [weak self] in
            guard let self else { return }
            guard self.ownsLiveSocket(coordinator) else { return }
            let (pcmStream, capturedCont) = AsyncStream<Data>.makeStream(bufferingPolicy: .bufferingNewest(32))
            self.livePCMContinuation = capturedCont
            let pumpTask = Task {
                for await chunk in pcmStream {
                    if Task.isCancelled { break }
                    await coordinator.pushAudioPCM16(chunk, sampleRate: backend.audioSampleRate)
                }
            }
            defer {
                capturedCont.finish()
                pumpTask.cancel()
            }

            do {
                if backend.maxVideoFPS > 0 {
                    try? await screen.start(
                        maxDimension: 960, blackoutBundleIDs: config.privacyBlackoutBundleIDs,
                        frameRate: 15, incognitoShieldEnabled: config.incognitoShieldEnabled
                    )
                }
                guard self.ownsLiveSocket(coordinator) else { throw CancellationError() }
                try await coordinator.start()
                guard self.ownsLiveSocket(coordinator) else { throw CancellationError() }
                try await recorder.startPCMStream(
                    sampleRate: backend.audioSampleRate,
                    inputDeviceUID: deviceUID,
                    enableHardwareAEC: hardwareAEC,
                    onLevel: { [weak self] level in
                        Task { @MainActor [weak self] in
                            guard let self, self.ownsLiveSocket(coordinator) else { return }
                            self.dependencies.level(level)
                        }
                    },
                    onRecoveryError: { [weak self] message in
                        Task { @MainActor [weak self] in
                            guard let self, self.ownsLiveSocket(coordinator) else { return }
                            self.dependencies.microphoneError(message)
                        }
                    },
                    onPCMChunk: { chunk in
                        capturedCont.yield(chunk)
                    }
                )
                guard self.ownsLiveSocket(coordinator) else { throw CancellationError() }
                self.dependencies.connected(self.isFishTalkActive ? "Talk · Fish Audio" : "Live \(backend.backendName)")
                _ = await pumpTask.value
                await MainActor.run {
                    if self.liveCoordinator === coordinator {
                        self.livePCMContinuation = nil
                        self.liveSocketTask = nil
                    }
                }
                if self.liveCoordinator == nil || self.liveCoordinator === coordinator {
                    await self.dependencies.stopScreenIfUnused()
                }
            } catch {
                capturedCont.finish()
                pumpTask.cancel()
                if self.ownsLiveSocket(coordinator) {
                    self.handleSocketFailure(coordinator, reason: error.localizedDescription)
                } else {
                    await coordinator.stop()
                    if self.liveCoordinator == nil { await self.dependencies.stopScreenIfUnused() }
                }
            }
        }
        liveSocketTask = socketTask
    }
}
