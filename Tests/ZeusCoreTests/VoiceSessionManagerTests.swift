import Testing
import ZeusBrain
import ZeusCore
import ZeusDesktop
@testable import ZeusUI

@Suite @MainActor
struct VoiceSessionManagerTests {
    private func coordinator() throws -> LiveMultimodalCoordinator {
        LiveMultimodalCoordinator(
            backend: try GeminiLiveMultimodalClient(apiKey: "unused"),
            capturer: SyntheticScreenCapture(),
            inputDriver: DryRunInputDriver(),
            config: ZeusConfig()
        )
    }

    @Test func stopInvalidatesAllGenerations() {
        let manager = VoiceSessionManager()
        let talk = manager.beginTalkStart()
        let mode = manager.start(talk: false)
        let socket = manager.beginSocket(backendName: "test")
        #expect(manager.mode == .liveMultimodalAct(backendName: "test"))
        manager.stop()
        #expect(manager.mode == .idle)
        #expect(manager.modeGeneration != mode)
        #expect(manager.socketGeneration != socket)
        #expect(manager.talkStartGeneration != talk)
        let restarted = manager.start(talk: false)
        #expect(restarted != mode)
    }

    @Test func talkFailureStopsWithoutDesktopFallback() throws {
        var events: [String] = []
        let manager = VoiceSessionManager(dependencies: .init(
            stopped: { events.append("stop") },
            talkFailed: { events.append($0) },
            fallback: { _ in events.append("VAD") }
        ))
        manager.start(talk: true)
        _ = manager.beginSocket(backendName: "Fish")
        let current = try coordinator()
        manager.install(current)
        #expect(!manager.beginLocalVAD())
        manager.handleSocketFailure(current, reason: "disconnect")
        #expect(events == ["stop", "disconnect"])
        #expect(manager.mode == .idle)
        #expect(manager.liveCoordinator == nil)
        #expect(!manager.beginLocalVAD())
    }

    @Test func actFailureFallsBackOnceAndIgnoresStaleSockets() throws {
        var events: [String] = []
        let manager = VoiceSessionManager(dependencies: .init(
            stopped: { events.append("stop") },
            stopPCM: { events.append("PCM") },
            fallback: { events.append($0) }
        ))
        manager.start(talk: false)
        _ = manager.beginSocket(backendName: "test")
        let current = try coordinator()
        manager.install(current)
        manager.isLiveCoordinatorActing = true
        manager.handleSocketFailure(try coordinator(), reason: "stale")
        #expect(manager.ownsLiveSocket(current))
        manager.handleSocketFailure(current, reason: "VAD")
        manager.handleSocketFailure(current, reason: "duplicate")
        #expect(events == ["PCM", "VAD"])
        #expect(manager.mode == .localVAD)
        #expect(manager.liveCoordinator == nil)
        #expect(!manager.isLiveCoordinatorActing)
        #expect(manager.beginLocalVAD())
    }

    @Test func hardwareAECRequiresPlaybackAndPermission() {
        var config = ZeusConfig()
        config.enableHardwareAEC = true
        config.voiceSpeakBackEnabled = false
        #expect(!VoiceSessionManager.effectiveHardwareAECEnabled(config: config))
        #expect(VoiceSessionManager.effectiveHardwareAECEnabled(config: config, forceAudioPlayback: true))
        config.voiceSpeakBackEnabled = true
        #expect(VoiceSessionManager.effectiveHardwareAECEnabled(config: config))
        config.enableHardwareAEC = false
        #expect(!VoiceSessionManager.effectiveHardwareAECEnabled(config: config, forceAudioPlayback: true))
    }

    @Test func leavingTalkOnlyStartsActForCurrentGeneration() async {
        var starts = 0
        let manager = VoiceSessionManager(dependencies: .init(startAct: { starts += 1 }))
        manager.start(talk: true)
        let cancelled = manager.leaveTalkForAct()
        #expect(manager.mode == .idle)
        manager.stop()
        await cancelled?.value
        #expect(starts == 0)
        manager.start(talk: true)
        await manager.leaveTalkForAct()?.value
        #expect(starts == 1)
    }
}
