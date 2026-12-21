import CoreGraphics
import Foundation
import Testing
@testable import ZeusBrain
@testable import ZeusCore
@testable import ZeusDesktop
@testable import ZeusUI

private final class V262MockBackend: LiveMultimodalBackend, @unchecked Sendable {
    let backendName = "mock-live-v262"
    let maxVideoFPS: Double = 1.0
    let audioSampleRate: Int = 16_000
    let events: AsyncStream<LiveMultimodalEvent>
    private let continuation: AsyncStream<LiveMultimodalEvent>.Continuation
    private let lock = NSLock()
    private(set) var toolResponses: [(callID: String, name: String, json: String)] = []

    init() {
        var cont: AsyncStream<LiveMultimodalEvent>.Continuation!
        events = AsyncStream { cont = $0 }
        continuation = cont
    }

    func emit(_ event: LiveMultimodalEvent) {
        continuation.yield(event)
    }

    func connect(interactionMode: InteractionMode, speakAudio: Bool) async throws {
        continuation.yield(.connected(backend: backendName))
    }

    func sendAudioPCM16(_ pcmData: Data, sampleRate: Int) async {}
    func sendVideoFrame(_ jpegData: Data) async {}
    func sendText(_ text: String) async {}

    func sendToolResponse(callID: String, name: String, responseJSON: String) async {
        lock.withLock { toolResponses.append((callID, name, responseJSON)) }
    }

    func disconnect() async {
        continuation.finish()
    }

    func recordedResponses() -> [(callID: String, name: String, json: String)] {
        lock.withLock { toolResponses }
    }
}

private actor V262ActingInputDriver: DesktopInputDriver {
    private(set) var releaseCount = 0
    private(set) var clickStarted = false
    private let blockClick: Bool
    private var clickGate: CheckedContinuation<Void, Error>?

    init(blockClick: Bool = false) {
        self.blockClick = blockClick
    }

    func waitForClickStarted() async {
        while !clickStarted {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    func releaseBlockedClick() {
        clickGate?.resume()
        clickGate = nil
    }

    func move(to point: CGPoint) async throws {}

    func click(at point: CGPoint, button: MouseButton, clicks: Int) async throws {
        clickStarted = true
        guard blockClick else { return }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                clickGate = cont
            }
        } onCancel: {
            Task { await self.cancelPendingClick() }
        }
    }

    private func cancelPendingClick() {
        clickGate?.resume(throwing: CancellationError())
        clickGate = nil
    }

    func holdMouse(button: MouseButton) async throws {}
    func releaseMouse(button: MouseButton) async throws {}
    func releaseAllHeld() async { releaseCount += 1 }
    func drag(from start: CGPoint, to end: CGPoint) async throws {}
    func scroll(at point: CGPoint?, deltaX: Double, deltaY: Double) async throws {}
    func typeText(_ text: String, submit: Bool) async throws {}
    func hotkey(_ keys: [String]) async throws {}
    func openApp(_ name: String) async throws {}
    func openURL(_ urlString: String) async throws {}
    func spotlight(_ query: String) async throws {}
    func pasteText(_ text: String) async throws {}
}

private actor V262StateRecorder {
    var transitions: [Bool] = []
    func record(_ active: Bool) { transitions.append(active) }
    func snapshot() -> [Bool] { transitions }
}

@Suite("Live Voice v2.6.2 Regressions")
struct LiveVoiceRegressionV262Tests {
    @MainActor
    private static func makeController(tempDir: URL) -> AppController {
        var config = ZeusConfig()
        config.provider = .demo
        config.interactionMode = .act
        config.reviewMode = .safe
        config.remoteDesktop.enabled = false
        let store = ConfigStore(configURL: tempDir.appendingPathComponent("config.json"))
        try? store.save(config)
        return AppController(configStore: store)
    }

    private static func makeConfig() -> ZeusConfig {
        var config = ZeusConfig()
        config.provider = .demo
        config.interactionMode = .act
        config.reviewMode = .safe
        config.remoteDesktop.enabled = false
        return config
    }

    @Test("Takeover while Live Voice is idle listening keeps the session alive")
    @MainActor
    func takeoverWhileIdleListeningKeepsLiveVoiceAlive() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zeus-v262-idle-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let controller = Self.makeController(tempDir: dir)
        var guardArmedStates: [Bool] = []
        controller.onAgentActiveChanged = { guardArmedStates.append($0) }

        let backend = V262MockBackend()
        let driver = V262ActingInputDriver(blockClick: false)
        let coordinator = LiveMultimodalCoordinator(
            backend: backend,
            capturer: SyntheticScreenCapture(),
            inputDriver: driver,
            config: controller.config,
            snapshotProvider: { _ in AccessibilitySnapshot(windowContext: WindowContextSnapshot(), elements: []) },
            closeButtonInspector: { _ in nil }
        )
        controller.installLiveCoordinatorForTesting(coordinator)
        controller.isLiveVoiceMode = true
        controller.isListeningVoice = true

        #expect(guardArmedStates.last == false)
        controller.handleHumanTakeover()

        #expect(controller.isLiveVoiceMode == true)
        #expect(controller.isListeningVoice == true)
        #expect(controller.hasLiveCoordinatorForTesting == true)
        #expect(controller.isLiveCoordinatorActingForTesting == false)
        await coordinator.stop()
    }

    @Test("Takeover during active live act cancels tool and releases held inputs while keeping Live Voice connected")
    @MainActor
    func takeoverDuringLiveActCancelsOnlyTool() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zeus-v262-act-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let controller = Self.makeController(tempDir: dir)
        var guardArmedStates: [Bool] = []
        controller.onAgentActiveChanged = { guardArmedStates.append($0) }

        let backend = V262MockBackend()
        let driver = V262ActingInputDriver(blockClick: true)
        let recorder = V262StateRecorder()
        let coordinator = LiveMultimodalCoordinator(
            backend: backend,
            capturer: SyntheticScreenCapture(),
            inputDriver: driver,
            config: controller.config,
            snapshotProvider: { _ in AccessibilitySnapshot(windowContext: WindowContextSnapshot(), elements: []) },
            closeButtonInspector: { _ in nil },
            onActingStateChanged: { active in
                Task { await recorder.record(active) }
            }
        )
        try await coordinator.start()
        controller.installLiveCoordinatorForTesting(coordinator)
        controller.isLiveVoiceMode = true
        controller.isListeningVoice = true
        controller.setLiveCoordinatorActingForTesting(true)
        #expect(guardArmedStates.last == true)

        backend.emit(.toolCall(LiveToolCallPayload(id: "act-1", name: "act", lines: ["click 500 500"])))
        backend.emit(.toolCall(LiveToolCallPayload(id: "act-2", name: "check", question: "still open?")))
        await driver.waitForClickStarted()

        controller.handleHumanTakeover()
        #expect(controller.isLiveVoiceMode == true)
        #expect(controller.hasLiveCoordinatorForTesting == true)
        #expect(controller.isLiveCoordinatorActingForTesting == false)
        #expect(guardArmedStates.last == false)
        #expect(controller.statusLabel == "Live Voice…")

        let deadline = ContinuousClock.now.advanced(by: .seconds(30))
        while ContinuousClock.now < deadline {
            if await driver.releaseCount >= 1 && backend.recordedResponses().count >= 2 { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(await driver.releaseCount >= 1)
        let responses = backend.recordedResponses()
        #expect(responses.contains(where: { $0.callID == "act-1" && $0.json.contains("cancelled") }))
        #expect(responses.contains(where: { $0.callID == "act-2" && $0.json.contains("cancelled") }))
        await coordinator.stop()
    }

    @Test("Coordinator toggles onActingStateChanged only for act tools, never for say/check/clear")
    func actingStateTogglesOnlyForAct() async throws {
        let backend = V262MockBackend()
        let driver = V262ActingInputDriver(blockClick: false)
        let recorder = V262StateRecorder()
        let coordinator = LiveMultimodalCoordinator(
            backend: backend,
            capturer: SyntheticScreenCapture(),
            inputDriver: driver,
            config: Self.makeConfig(),
            snapshotProvider: { _ in AccessibilitySnapshot(windowContext: WindowContextSnapshot(), elements: []) },
            closeButtonInspector: { _ in nil },
            onActingStateChanged: { active in
                Task { await recorder.record(active) }
            }
        )
        try await coordinator.start()

        backend.emit(.toolCall(LiveToolCallPayload(id: "s1", name: "say", text: "hi")))
        backend.emit(.toolCall(LiveToolCallPayload(id: "c1", name: "check", question: "app?")))
        backend.emit(.toolCall(LiveToolCallPayload(id: "x1", name: "clear")))

        let waitNonAct = ContinuousClock.now.advanced(by: .seconds(30))
        while backend.recordedResponses().count < 3 && ContinuousClock.now < waitNonAct {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(backend.recordedResponses().count == 3)
        #expect(await recorder.snapshot().isEmpty)

        backend.emit(.toolCall(LiveToolCallPayload(id: "a1", name: "act", lines: ["click 200 200"])))
        let waitAct = ContinuousClock.now.advanced(by: .seconds(30))
        while backend.recordedResponses().count < 4 && ContinuousClock.now < waitAct {
            try? await Task.sleep(for: .milliseconds(10))
        }
        // Allow transition record tasks to finish.
        let waitTransitions = ContinuousClock.now.advanced(by: .seconds(30))
        while await recorder.snapshot().count < 2 && ContinuousClock.now < waitTransitions {
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(await recorder.snapshot() == [true, false])
        await coordinator.stop()
    }

    @Test("Hardware AEC enables only when voice speak-back is active")
    @MainActor
    func hardwareAECFollowsSpeakBack() {
        var cfg = ZeusConfig()
        cfg.enableHardwareAEC = true
        cfg.voiceSpeakBackEnabled = false
        #expect(AppController.effectiveHardwareAECEnabled(config: cfg) == false)

        cfg.voiceSpeakBackEnabled = true
        #expect(AppController.effectiveHardwareAECEnabled(config: cfg) == true)

        cfg.enableHardwareAEC = false
        #expect(AppController.effectiveHardwareAECEnabled(config: cfg) == false)
    }

    @Test("Listening placeholder distinguishes connecting from active live socket")
    @MainActor
    func listeningPlaceholderDistinguishesConnecting() {
        #expect(CommandBarView.listeningPlaceholderLabel(statusLabel: "Live Socket…") == "Connecting…")
        #expect(CommandBarView.listeningPlaceholderLabel(statusLabel: "Live gemini-live:gemini-4-live") == "Listening · Live…")
        #expect(CommandBarView.listeningPlaceholderLabel(statusLabel: "Live Voice…") == "Listening · Live…")
        #expect(CommandBarView.listeningPlaceholderLabel(statusLabel: "Listening…") == "Listening…")
    }

    @Test("Live reply captions expand the pill sheet and persist across turnComplete")
    @MainActor
    func liveCaptionExpandsSheetAndPersistsAcrossTurnComplete() {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zeus-v262-reply-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let controller = Self.makeController(tempDir: dir)
        controller.isLiveVoiceMode = true
        controller.isListeningVoice = true
        #expect(controller.hasExpandedSheet == false)

        controller.receiveLiveInputTranscript("What is two plus two?")
        controller.receiveLiveCaptionChunk("Two plus ")
        controller.receiveLiveCaptionChunk("two is four.")
        #expect(controller.hasExpandedSheet == true)
        #expect(controller.liveReplyText == "Two plus two is four.")

        controller.finishLiveReplyTurn()
        #expect(controller.hasExpandedSheet == true)
        #expect(controller.liveReplyText == "Two plus two is four.")
        #expect(controller.conversationTurns.last?.text == "Two plus two is four.")
    }
}
