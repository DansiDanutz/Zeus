import CoreGraphics
import Foundation
import os
import Testing
@testable import ZeusBrain
import ZeusCore
import ZeusDesktop
import ZeusUI

@Suite("LiveVoiceTextReplyV255")
struct LiveVoiceTextReplyV255Tests {
    @Test func geminiAndOpenAIParseTurnComplete() {
        let gemini = GeminiLiveMultimodalClient.parseServerMessage(
            data: Data(#"{"serverContent":{"turnComplete":true}}"#.utf8)
        )
        #expect(gemini == [.turnComplete])

        let openai = OpenAIRealtimeMultimodalClient.parseServerEvent(
            data: Data(#"{"type":"response.done"}"#.utf8)
        )
        #expect(openai == [.turnComplete])
    }

    @MainActor
    @Test func mergeStreamingTextPreservesTokenBoundariesAndResetsOnTurn() {
        let subword = AppController.mergeStreamingText(current: "multi", incoming: "modal", turnSealed: false)
        #expect(subword == "multimodal")

        let s1 = AppController.mergeStreamingText(current: "Hello", incoming: " ", turnSealed: false)
        let s2 = AppController.mergeStreamingText(current: s1, incoming: "world", turnSealed: false)
        #expect(s2 == "Hello world")

        let repeatToken = AppController.mergeStreamingText(current: "ha", incoming: " ha", turnSealed: false)
        #expect(repeatToken == "ha ha")

        let fresh = AppController.mergeStreamingText(current: "", incoming: " Four ", turnSealed: true)
        let cont = AppController.mergeStreamingText(current: fresh, incoming: "is the answer.", turnSealed: false)
        #expect(cont == "Four is the answer.")

        let wsWhileSealed = AppController.mergeStreamingText(current: cont, incoming: "   \n ", turnSealed: true)
        #expect(wsWhileSealed == cont)

        let nextTurn = AppController.mergeStreamingText(current: cont, incoming: "Fresh reply", turnSealed: true)
        #expect(nextTurn == "Fresh reply")
    }

    @MainActor
    @Test func appControllerExpandsSheetForLiveReplyAndSilentActSpeakUpdate() {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zeus-v255-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let controller = AppController(
            configStore: ConfigStore(configURL: tempDir.appendingPathComponent("config.json")),
            learningStore: SelfLearningStore(memoryURL: tempDir.appendingPathComponent("memory.json"))
        )
        controller.config.voiceSpeakBackEnabled = false
        #expect(controller.hasExpandedSheet == false)

        controller.receiveLiveInputTranscript("What is two ")
        controller.receiveLiveInputTranscript("plus two?")
        #expect(controller.livePartialTranscript == "What is two plus two?")

        controller.receiveLiveCaptionChunk("Four")
        controller.receiveLiveCaptionChunk(".")
        #expect(controller.liveReplyText == "Four.")
        #expect(controller.lastSpokenText == "Four.")
        #expect(controller.hasExpandedSheet == true)

        controller.finishLiveReplyTurn()
        #expect(controller.conversationTurns.last?.role == .assistant)
        #expect(controller.conversationTurns.last?.text == "Four.")
        #expect(controller.conversationTurns.dropLast().last?.role == .user)
        #expect(controller.conversationTurns.dropLast().last?.text == "What is two plus two?")

        controller.receiveLiveCaptionChunk("Next answer")
        #expect(controller.liveReplyText == "Next answer")

        controller.dismissLiveReply()
        #expect(controller.liveReplyText.isEmpty)
        #expect(controller.hasExpandedSheet == false)
    }

    @MainActor
    @Test func liveBannerDeduplicatesWithoutCorruptingStreamingDeltas() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zeus-v255-banner-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let controller = AppController(
            configStore: ConfigStore(configURL: tempDir.appendingPathComponent("config.json")),
            learningStore: SelfLearningStore(memoryURL: tempDir.appendingPathComponent("memory.json"))
        )
        controller.receiveLiveBanner("READY")
        controller.receiveLiveBanner("READY")
        #expect(controller.liveReplyText == "READY")

        controller.receiveLiveCaptionChunk(" ok")
        #expect(controller.liveReplyText == "READY ok")
        controller.receiveLiveBanner("Done")
        #expect(controller.liveReplyText == "READY ok\nDone")

        let backend = MockV255LiveBackend()
        let captions = OSAllocatedUnfairLock(initialState: [String]())
        let banners = OSAllocatedUnfairLock(initialState: [String]())

        var cfg = ZeusConfig()
        cfg.interactionMode = .guide
        cfg.voiceSpeakBackEnabled = false

        let coordinator = LiveMultimodalCoordinator(
            backend: backend,
            capturer: MockV255Capturer(),
            inputDriver: DryRunInputDriver(),
            config: cfg,
            onCaption: { txt in captions.withLock { $0.append(txt) } },
            onBanner: { txt in banners.withLock { $0.append(txt) } },
            snapshotProvider: { _ in AccessibilitySnapshot(windowContext: WindowContextSnapshot(), elements: []) },
            closeButtonInspector: { _ in nil }
        )

        try await coordinator.start()
        backend.emit(.toolCall(LiveToolCallPayload(
            id: "say-1",
            name: "say",
            lines: [],
            target: nil,
            question: nil,
            text: "Working on it",
            argumentsJSON: #"{"text":"Working on it"}"#
        )))

        for _ in 0..<40 {
            if banners.withLock({ !$0.isEmpty }) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        await coordinator.stop()

        #expect(banners.withLock { $0 } == ["Working on it"])
        #expect(captions.withLock { $0 }.isEmpty)
    }

    @MainActor
    @Test func toolOnlyTurnCompleteDoesNotDuplicatePriorReplyHistory() {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zeus-v255-turn-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let controller = AppController(
            configStore: ConfigStore(configURL: tempDir.appendingPathComponent("config.json")),
            learningStore: SelfLearningStore(memoryURL: tempDir.appendingPathComponent("memory.json"))
        )
        controller.receiveLiveInputTranscript("What is 2 + 2?")
        controller.receiveLiveCaptionChunk("Four.")
        controller.finishLiveReplyTurn()
        #expect(controller.conversationTurns.count == 2)
        #expect(controller.conversationTurns[0].role == .user)
        #expect(controller.conversationTurns[0].text == "What is 2 + 2?")
        #expect(controller.conversationTurns[1].role == .assistant)
        #expect(controller.conversationTurns[1].text == "Four.")

        controller.receiveLiveInputTranscript("Open Calculator")
        controller.finishLiveReplyTurn()
        #expect(controller.conversationTurns.count == 2)
        #expect(controller.liveReplyText == "Four.")

        controller.receiveLiveCaptionChunk("Opened Calculator.")
        controller.finishLiveReplyTurn()
        #expect(controller.conversationTurns.count == 4)
        #expect(controller.conversationTurns[2].role == .user)
        #expect(controller.conversationTurns[2].text == "Open Calculator")
        #expect(controller.conversationTurns[3].role == .assistant)
        #expect(controller.conversationTurns[3].text == "Opened Calculator.")
    }

    @Test func liveCoordinatorInvokesTurnCompleteAndDisconnectCallbacks() async throws {
        let backend = MockV255LiveBackend()
        let turnCompleted = OSAllocatedUnfairLock(initialState: 0)
        let disconnectReasons = OSAllocatedUnfairLock(initialState: [String]())

        var cfg = ZeusConfig()
        cfg.interactionMode = .guide
        cfg.voiceSpeakBackEnabled = false

        let coordinator = LiveMultimodalCoordinator(
            backend: backend,
            capturer: MockV255Capturer(),
            inputDriver: DryRunInputDriver(),
            config: cfg,
            snapshotProvider: { _ in AccessibilitySnapshot(windowContext: WindowContextSnapshot(), elements: []) },
            closeButtonInspector: { _ in nil },
            onTurnComplete: {
                turnCompleted.withLock { $0 += 1 }
            },
            onDisconnect: { reason in
                disconnectReasons.withLock { $0.append(reason) }
            }
        )

        try await coordinator.start()
        backend.emit(.turnComplete)
        backend.emit(.disconnected(reason: "network drop"))

        for _ in 0..<40 {
            let done = turnCompleted.withLock { $0 >= 1 } && disconnectReasons.withLock { !$0.isEmpty }
            if done { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        await coordinator.stop()

        #expect(turnCompleted.withLock { $0 } == 1)
        #expect(disconnectReasons.withLock { $0 } == ["network drop"])
    }
}

private final class MockV255LiveBackend: LiveMultimodalBackend, @unchecked Sendable {
    let backendName = "mock-v255"
    let maxVideoFPS = 1.0
    let audioSampleRate = 16_000
    let events: AsyncStream<LiveMultimodalEvent>
    private let continuation: AsyncStream<LiveMultimodalEvent>.Continuation

    init() {
        var cont: AsyncStream<LiveMultimodalEvent>.Continuation!
        self.events = AsyncStream { cont = $0 }
        self.continuation = cont
    }

    func emit(_ event: LiveMultimodalEvent) {
        continuation.yield(event)
    }

    func connect(interactionMode: InteractionMode, speakAudio: Bool) async throws {}
    func sendAudioPCM16(_ pcmData: Data, sampleRate: Int) async {}
    func sendVideoFrame(_ jpegData: Data) async {}
    func sendText(_ text: String) async {}
    func sendToolResponse(callID: String, name: String, responseJSON: String) async {}
    func disconnect() async { continuation.finish() }
}

private actor MockV255Capturer: ScreenCapturing {
    private let frame: CapturedFrame

    init() {
        let geom = DisplayGeometry(
            displayID: 1,
            logicalOriginX: 0,
            logicalOriginY: 0,
            logicalWidth: 1000,
            logicalHeight: 1000,
            backingScaleFactor: 1.0,
            imageWidth: 100,
            imageHeight: 100
        )
        self.frame = CapturedFrame(
            geometry: geom,
            imageData: Data([0xFF, 0xD8, 0xFF, 0xD9]),
            mimeType: "image/jpeg",
            cgImage: nil,
            thumbnail16x16: Array(repeating: 0, count: 256)
        )
    }

    func capture(maxDimension: Int, blackoutBundleIDs: [String]) async throws -> CapturedFrame { frame }
    func invalidateCachedFrame() async {}
    func clearFrameBarrier() async {}
    func currentFrameEpoch() async -> UInt64 { frame.epoch }
    func waitForSettledFrame(afterEpoch: UInt64, maxWaitMs: Int, maxDimension: Int, blackoutBundleIDs: [String]) async throws -> CapturedFrame { frame }
}
