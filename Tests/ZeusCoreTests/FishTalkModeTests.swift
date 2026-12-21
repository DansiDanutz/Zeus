import Foundation
import Testing
import ZeusCore
import ZeusDesktop
import ZeusVoice
@testable import ZeusBrain
@testable import ZeusUI

private actor MockFishTalkBrain: FishTalkBrain {
    let replyText: String
    private(set) var receivedHistories: [[FishTalkMessage]] = []

    init(replyText: String) {
        self.replyText = replyText
    }

    func reply(history: [FishTalkMessage]) async throws -> String {
        receivedHistories.append(history)
        return replyText
    }
}

private final class MockFishDuplexTransport: FishDuplexTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var sentFrames: [FishDuplexWireValue] = []
    private var incomingQueue: [Result<URLSessionWebSocketTask.Message, Error>] = []
    private var waiters: [CheckedContinuation<URLSessionWebSocketTask.Message, Error>] = []
    private(set) var cancelCode: URLSessionWebSocketTask.CloseCode?

    func send(_ message: URLSessionWebSocketTask.Message) async throws {
        if case let .data(data) = message {
            let decoded = try FishDuplexWire.decode(data)
            lock.withLock { sentFrames.append(decoded) }
        }
    }

    func receive() async throws -> URLSessionWebSocketTask.Message {
        enum Action {
            case immediate(Result<URLSessionWebSocketTask.Message, Error>)
            case wait
        }
        let next: Action = lock.withLock {
            if !incomingQueue.isEmpty {
                return .immediate(incomingQueue.removeFirst())
            }
            return .wait
        }
        switch next {
        case let .immediate(result):
            return try result.get()
        case .wait:
            return try await withCheckedThrowingContinuation { cont in
                lock.withLock { waiters.append(cont) }
            }
        }
    }

    func cancel(with closeCode: URLSessionWebSocketTask.CloseCode) {
        let pending: [CheckedContinuation<URLSessionWebSocketTask.Message, Error>] = lock.withLock {
            cancelCode = closeCode
            let copy = waiters
            waiters.removeAll()
            return copy
        }
        for waiter in pending {
            waiter.resume(throwing: CancellationError())
        }
    }

    func enqueue(_ value: FishDuplexWireValue) {
        let msg = URLSessionWebSocketTask.Message.data(FishDuplexWire.encode(value))
        let waiter: CheckedContinuation<URLSessionWebSocketTask.Message, Error>? = lock.withLock {
            if !waiters.isEmpty { return waiters.removeFirst() }
            incomingQueue.append(.success(msg))
            return nil
        }
        waiter?.resume(returning: msg)
    }

    func recordedSent() -> [FishDuplexWireValue] {
        lock.withLock { sentFrames }
    }

    func recordedCancelCode() -> URLSessionWebSocketTask.CloseCode? {
        lock.withLock { cancelCode }
    }
}

private actor CountingCapturer: ScreenCapturing {
    private(set) var captureCount = 0

    func capture(maxDimension: Int, blackoutBundleIDs: [String]) async throws -> CapturedFrame {
        captureCount += 1
        return try await SyntheticScreenCapture().capture(maxDimension: maxDimension, blackoutBundleIDs: blackoutBundleIDs)
    }
}

private actor TalkNoopDriver: DesktopInputDriver {
    func move(to point: CGPoint) async throws {}
    func click(at point: CGPoint, button: MouseButton, clicks: Int) async throws {}
    func holdMouse(button: MouseButton) async throws {}
    func releaseMouse(button: MouseButton) async throws {}
    func releaseAllHeld() async {}
    func drag(from start: CGPoint, to end: CGPoint) async throws {}
    func scroll(at point: CGPoint?, deltaX: Double, deltaY: Double) async throws {}
    func typeText(_ text: String, submit: Bool) async throws {}
    func hotkey(_ keys: [String]) async throws {}
    func openApp(_ name: String) async throws {}
    func openURL(_ urlString: String) async throws {}
    func spotlight(_ query: String) async throws {}
    func pasteText(_ text: String) async throws {}
}

@Suite("Fish Talk mode")
struct FishTalkModeTests {
    @Test("MessagePack round-trips the Duplex frame types")
    func messagePackRoundTrip() throws {
        let original: FishDuplexWireValue = .map([
            "type": .string("audio"),
            "seq": .int(17),
            "ok": .bool(true),
            "absent": .nilValue,
            "data": .binary(Data([0, 1, 2, 255])),
            "nested": .map(["text": .string("Hello, 世界")]),
        ])
        #expect(try FishDuplexWire.decode(FishDuplexWire.encode(original)) == original)
    }

    @Test("MessagePack decoder bounds nesting depth, container length, and uint64 overflow")
    func messagePackHardeningLimits() {
        // Depth > 32
        var deeplyNested = Data(repeating: 0x91, count: FishDuplexWire.maxNestingDepth + 2)
        deeplyNested.append(0xc0)
        #expect(throws: FishDuplexWireError.self) {
            _ = try FishDuplexWire.decode(deeplyNested)
        }

        // Container count exceeds remaining bytes (array32 claiming 1_000_000 elements with 0 bytes left)
        let oversizedArray = Data([0xdd, 0x00, 0x0f, 0x42, 0x40])
        #expect(throws: FishDuplexWireError.self) {
            _ = try FishDuplexWire.decode(oversizedArray)
        }

        // uint64 > Int64.max (0xcf followed by 0x8000_0000_0000_0000)
        let overflowingUInt64 = Data([0xcf, 0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])
        #expect(throws: FishDuplexWireError.self) {
            _ = try FishDuplexWire.decode(overflowingUInt64)
        }
    }

    @Test("Duplex wire events decode without binding to extra server fields")
    func parsesDuplexEvents() throws {
        let started = FishDuplexEvent.parse(.map([
            "type": .string("session.started"),
            "session_id": .string("s1"),
            "audio": .map(["output_sample_rate": .int(24_000), "sample_rate": .int(16_000)]),
            "limits": .map(["max_text_bytes": .int(4_096)]),
            "extra_future_field": .string("ignored"),
        ]))
        #expect(started == .sessionStarted(sessionID: "s1", outputSampleRate: 24_000, maxTextBytes: 4_096))

        let committed = FishDuplexEvent.parse(.map([
            "type": .string("turn.committed"),
            "turn_id": .string("t1"),
            "text": .string("Help me think about this"),
            "kind": .string("turn"),
        ]))
        #expect(committed == .turnCommitted(
            turnID: "t1", text: "Help me think about this", kind: "turn", approvedEagerID: nil
        ))

        let reply = FishDuplexEvent.parse(.map([
            "type": .string("reply.done"),
            "reply_id": .string("r1"),
            "status": .string("completed"),
            "heard_text": .string("Yes."),
            "unheard_text": .string(""),
        ]))
        #expect(reply == .replyDone(replyID: "r1", status: "completed", heardText: "Yes.", unheardText: ""))
    }

    @Test("Duplex session.start is a binary PCM16 request with the required fields")
    func sessionStartPayload() throws {
        let payload = FishDuplexTalkBackend.sessionStartPayload(
            voiceReferenceID: "voice-1", language: "en"
        )
        #expect(payload["type"]?.stringValue == "session.start")
        #expect(payload["audio"]?["encoding"]?.stringValue == "pcm_s16le")
        #expect(payload["audio"]?["sample_rate"]?.intValue == 16_000)
        #expect(payload["turns"]?["transcription"]?.boolValue == true)
        #expect(payload["voice"]?["reference_id"]?.stringValue == "voice-1")
        #expect(payload["model"] == nil)
    }

    @Test("Reply chunks stay under the byte limit without losing text")
    func replyChunks() {
        let text = String(repeating: "Café ", count: 200)
        let chunks = FishDuplexTalkBackend.replyChunks(text, maxBytes: 64)
        #expect(chunks.joined() == text)
        #expect(chunks.allSatisfy { $0.utf8.count <= 64 })
        #expect(chunks.count > 1)
    }

    @Test("Talk control phrases are kept local")
    func controlPhrases() {
        for phrase in ["stop", "Act mode!", "switch to act mode", "exit talk mode"] {
            #expect(FishDuplexTalkBackend.isControlPhrase(phrase))
        }
        #expect(!FishDuplexTalkBackend.isControlPhrase("summarize this for me"))
    }

    @Test("Voice router enters Talk mode explicitly")
    func voiceIntent() {
        #expect(VoiceIntentRouter.classify(
            "talk mode", isRunning: false, isPaused: false, hasPendingConfirmation: false
        ) == .startTalk)
        #expect(VoiceIntentRouter.classify(
            "let's chat", isRunning: false, isPaused: false, hasPendingConfirmation: false
        ) == .startTalk)
        #expect(VoiceIntentRouter.classify(
            "act mode", isRunning: false, isPaused: false, hasPendingConfirmation: false
        ) == .switchMode(.act))
    }

    @Test("OpenAICompatibleTalkBrain enforces HTTPS or loopback HTTP and non-empty model")
    func talkBrainEndpointValidation() throws {
        #expect(throws: FishDuplexTalkError.self) {
            _ = try OpenAICompatibleTalkBrain(
                baseURL: "http://example.com/v1", apiKey: "secret", model: "deepseek-flash"
            )
        }
        #expect(throws: FishDuplexTalkError.self) {
            _ = try OpenAICompatibleTalkBrain(
                baseURL: "https://api.deepseek.com/v1", apiKey: "secret", model: "   "
            )
        }
        _ = try OpenAICompatibleTalkBrain(
            baseURL: "https://api.deepseek.com/v1", apiKey: "secret", model: "deepseek-flash"
        )
        _ = try OpenAICompatibleTalkBrain(
            baseURL: "http://127.0.0.1:11434/v1", apiKey: "", model: "qwen3:8b", provider: .ollama
        )
    }

    @Test("FishDuplexTalkBackend handles connect, turn reply, audio, barge-in, and fatal errors end-to-end")
    func mockTransportLifecycle() async throws {
        let transport = MockFishDuplexTransport()
        let brain = MockFishTalkBrain(replyText: "Hello back from DeepSeek.")
        let backend = try FishDuplexTalkBackend(
            apiKey: "test-key",
            brain: brain,
            voiceReferenceID: "voice-abc",
            transportFactory: { _ in transport }
        )
        #expect(backend.maxVideoFPS == 0)

        let collector = Task { () -> [LiveMultimodalEvent] in
            var received: [LiveMultimodalEvent] = []
            for await event in backend.events {
                received.append(event)
                if case .disconnected = event { break }
            }
            return received
        }

        transport.enqueue(.map([
            "type": .string("session.started"),
            "session_id": .string("sess-1"),
            "audio": .map(["output_sample_rate": .int(24_000)]),
            "limits": .map(["max_text_bytes": .int(1024)]),
        ]))
        try await backend.connect(interactionMode: .act, speakAudio: true)

        transport.enqueue(.map([
            "type": .string("turn.committed"),
            "turn_id": .string("t-1"),
            "text": .string("Say hello"),
            "kind": .string("turn"),
        ]))

        let waitReply = ContinuousClock.now + .seconds(5)
        while !transport.recordedSent().contains(where: { $0["type"]?.stringValue == "reply.text" })
                && ContinuousClock.now < waitReply {
            try? await Task.sleep(for: .milliseconds(10))
        }
        let replyFrame = try #require(transport.recordedSent().first(where: { $0["type"]?.stringValue == "reply.text" }))
        #expect(replyFrame["text"]?.stringValue == "Hello back from DeepSeek.")
        #expect(replyFrame["last"]?.boolValue == true)

        transport.enqueue(.map(["type": .string("audio"), "data": .binary(Data([1, 2, 3, 4]))]))
        transport.enqueue(.map(["type": .string("turn.speech_started")]))
        transport.enqueue(.map([
            "type": .string("reply.done"),
            "reply_id": replyFrame["reply_id"] ?? .string(""),
            "status": .string("completed"),
            "heard_text": .string("Hello back from DeepSeek."),
            "unheard_text": .string(""),
        ]))
        transport.enqueue(.map([
            "type": .string("error"),
            "code": .string("fatal_auth"),
            "message": .string("expired"),
            "recoverable": .bool(false),
        ]))

        let events = await collector.value
        #expect(events.contains(where: {
            if case .connected = $0 { return true }
            return false
        }))
        #expect(events.contains(where: {
            if case let .audioChunk(data, rate) = $0 { return data == Data([1, 2, 3, 4]) && rate == 24_000 }
            return false
        }))
        #expect(events.contains(where: {
            if case let .toolCancelled(ids) = $0 { return ids == ["barge-in"] }
            return false
        }))
        #expect(events.contains(where: {
            if case let .outputText(text) = $0 { return text == "Hello back from DeepSeek." }
            return false
        }))
        #expect(events.contains(.turnComplete))
        #expect(events.contains(where: {
            if case let .disconnected(reason) = $0 { return reason.contains("fatal_auth") }
            return false
        }))
        #expect(transport.recordedCancelCode() == .goingAway)
        #expect(await brain.receivedHistories.count == 1)
    }

    @Test("LiveMultimodalCoordinator never captures video frames when backend.maxVideoFPS is 0")
    func zeroVideoFPSSkipsVideoPump() async throws {
        let transport = MockFishDuplexTransport()
        let backend = try FishDuplexTalkBackend(
            apiKey: "test-key",
            brain: MockFishTalkBrain(replyText: "ok"),
            transportFactory: { _ in transport }
        )
        transport.enqueue(.map([
            "type": .string("session.started"),
            "session_id": .string("sess-novid"),
            "audio": .map(["output_sample_rate": .int(24_000)]),
            "limits": .map(["max_text_bytes": .int(1024)]),
        ]))
        let capturer = CountingCapturer()
        let coordinator = LiveMultimodalCoordinator(
            backend: backend,
            capturer: capturer,
            inputDriver: TalkNoopDriver(),
            config: ZeusConfig(),
            snapshotProvider: { _ in AccessibilitySnapshot(windowContext: WindowContextSnapshot(), elements: []) },
            closeButtonInspector: { _ in nil }
        )
        try await coordinator.start()
        try? await Task.sleep(for: .milliseconds(150))
        #expect(await capturer.captureCount == 0)
        await coordinator.stop()
    }

    @Test("Hardware AEC reflects forced speak-back and stopLiveVoiceMode cancels Act-mode transition")
    @MainActor
    func aecAndLeaveTalkTransitionGuard() async throws {
        var cfg = ZeusConfig()
        cfg.enableHardwareAEC = true
        cfg.voiceSpeakBackEnabled = false
        #expect(AppController.effectiveHardwareAECEnabled(config: cfg) == false)
        var forced = cfg
        forced.voiceSpeakBackEnabled = true
        #expect(AppController.effectiveHardwareAECEnabled(config: forced) == true)

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zeus-v264-talk-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        var testConfig = ZeusConfig()
        testConfig.provider = .demo
        testConfig.remoteDesktop.enabled = false
        let store = ConfigStore(configURL: dir.appendingPathComponent("config.json"))
        try store.save(testConfig)
        let controller = AppController(configStore: store)
        controller.isLiveVoiceMode = true
        controller.setFishTalkModeActiveForTesting(true)

        controller.leaveFishTalkModeForActVoice()
        #expect(controller.isFishTalkModeActive == false)
        #expect(controller.isLiveVoiceMode == false)

        // Cancelling immediately invalidates liveModeGeneration so the delayed restart does not fire.
        controller.stopLiveVoiceMode()
        try? await Task.sleep(for: .milliseconds(250))
        #expect(controller.isLiveVoiceMode == false)
    }

    @Test("Fish Talk socket failure stops Talk mode without falling back to desktop-capable VAD")
    @MainActor
    func fishTalkSocketFailureStopsInsteadOfActFallback() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zeus-v264-fail-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        var testConfig = ZeusConfig()
        testConfig.provider = .demo
        testConfig.interactionMode = .act
        testConfig.remoteDesktop.enabled = false
        let store = ConfigStore(configURL: dir.appendingPathComponent("config.json"))
        try store.save(testConfig)
        let controller = AppController(configStore: store)

        let transport = MockFishDuplexTransport()
        let backend = try FishDuplexTalkBackend(
            apiKey: "test-key",
            brain: MockFishTalkBrain(replyText: "ok"),
            transportFactory: { _ in transport }
        )
        let coordinator = LiveMultimodalCoordinator(
            backend: backend,
            capturer: SyntheticScreenCapture(),
            inputDriver: DryRunInputDriver(),
            config: testConfig,
            snapshotProvider: { _ in AccessibilitySnapshot(windowContext: WindowContextSnapshot(), elements: []) },
            closeButtonInspector: { _ in nil }
        )
        controller.installLiveCoordinatorForTesting(coordinator)
        controller.isLiveVoiceMode = true
        controller.isListeningVoice = true
        controller.setFishTalkModeActiveForTesting(true)

        controller.handleSocketFailure(coordinator, reason: "invalid key")
        #expect(controller.isFishTalkModeActive == false)
        #expect(controller.isLiveVoiceMode == false)
        #expect(controller.isListeningVoice == false)
        #expect(controller.hasLiveCoordinatorForTesting == false)
        #expect(controller.statusLabel == "Talk Unavailable")
        await coordinator.stop()
    }

    @Test("Unheard interrupted replies are removed from history and partial replies are updated in place")
    func unheardAndPartialRepliesUpdateHistory() async throws {
        let transport = MockFishDuplexTransport()
        let brain = MockFishTalkBrain(replyText: "Unheard answer.")
        let backend = try FishDuplexTalkBackend(
            apiKey: "test-key",
            brain: brain,
            transportFactory: { _ in transport }
        )

        transport.enqueue(.map([
            "type": .string("session.started"),
            "session_id": .string("sess-hist"),
            "audio": .map(["output_sample_rate": .int(24_000)]),
            "limits": .map(["max_text_bytes": .int(1024)]),
        ]))
        try await backend.connect(interactionMode: .act, speakAudio: true)

        // Turn 1: interrupted with empty heard_text -> assistant reply must be removed.
        transport.enqueue(.map([
            "type": .string("turn.committed"),
            "turn_id": .string("t-1"),
            "text": .string("First question"),
            "kind": .string("turn"),
        ]))
        let waitFirst = ContinuousClock.now + .seconds(5)
        while transport.recordedSent().filter({ $0["type"]?.stringValue == "reply.text" }).count < 1
                && ContinuousClock.now < waitFirst {
            try? await Task.sleep(for: .milliseconds(10))
        }
        let firstReplyID = try #require(transport.recordedSent().first(where: { $0["type"]?.stringValue == "reply.text" })?["reply_id"]?.stringValue)
        transport.enqueue(.map([
            "type": .string("reply.interrupted"),
            "reply_id": .string(firstReplyID),
            "heard_text": .string(""),
        ]))
        transport.enqueue(.map([
            "type": .string("reply.done"),
            "reply_id": .string(firstReplyID),
            "status": .string("interrupted"),
            "heard_text": .string(""),
            "unheard_text": .string("Unheard answer."),
        ]))

        // Turn 2: history must contain only the two user turns, then reply partially heard.
        transport.enqueue(.map([
            "type": .string("turn.committed"),
            "turn_id": .string("t-2"),
            "text": .string("Second question"),
            "kind": .string("turn"),
        ]))
        let waitSecond = ContinuousClock.now + .seconds(5)
        while transport.recordedSent().filter({ $0["type"]?.stringValue == "reply.text" }).count < 2
                && ContinuousClock.now < waitSecond {
            try? await Task.sleep(for: .milliseconds(10))
        }
        let secondHistory = try #require(await brain.receivedHistories.last)
        #expect(secondHistory == [
            FishTalkMessage(role: "user", content: "First question"),
            FishTalkMessage(role: "user", content: "Second question"),
        ])

        let secondReplyID = try #require(transport.recordedSent().filter({ $0["type"]?.stringValue == "reply.text" }).last?["reply_id"]?.stringValue)
        transport.enqueue(.map([
            "type": .string("reply.done"),
            "reply_id": .string(secondReplyID),
            "status": .string("interrupted"),
            "heard_text": .string("Partial"),
            "unheard_text": .string("rest"),
        ]))

        // Turn 3: partial heard_text replaces the assistant entry in place.
        transport.enqueue(.map([
            "type": .string("turn.committed"),
            "turn_id": .string("t-3"),
            "text": .string("Third question"),
            "kind": .string("turn"),
        ]))
        let waitThird = ContinuousClock.now + .seconds(5)
        while transport.recordedSent().filter({ $0["type"]?.stringValue == "reply.text" }).count < 3
                && ContinuousClock.now < waitThird {
            try? await Task.sleep(for: .milliseconds(10))
        }
        let thirdHistory = try #require(await brain.receivedHistories.last)
        #expect(thirdHistory == [
            FishTalkMessage(role: "user", content: "First question"),
            FishTalkMessage(role: "user", content: "Second question"),
            FishTalkMessage(role: "assistant", content: "Partial"),
            FishTalkMessage(role: "user", content: "Third question"),
        ])
        await backend.disconnect()
    }
}
