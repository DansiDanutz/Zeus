import CoreGraphics
import Foundation
import os
import Testing
@testable import ZeusBrain
import ZeusCore
import ZeusDesktop

@Suite("LiveNeverModeApprovalV257")
struct LiveNeverModeApprovalV257Tests {
    @Test func liveCoordinatorSkipsConfirmationWhenNeverAndAllowDestructiveEnabled() async throws {
        let backend = MockV257LiveBackend()
        let driver = MockV257InputDriver()
        let confirmCount = OSAllocatedUnfairLock(initialState: 0)

        var cfg = ZeusConfig()
        cfg.interactionMode = .act
        cfg.reviewMode = .never
        cfg.allowDestructiveInNeverMode = true
        cfg.voiceSpeakBackEnabled = false

        let coordinator = LiveMultimodalCoordinator(
            backend: backend,
            capturer: MockV257Capturer(),
            inputDriver: driver,
            config: cfg,
            snapshotProvider: { _ in AccessibilitySnapshot(windowContext: WindowContextSnapshot(), elements: []) },
            closeButtonInspector: { _ in "AXCloseButton" },
            onConfirmationRequest: { _, _ in
                confirmCount.withLock { $0 += 1 }
                return false
            }
        )

        try await coordinator.start()
        backend.emit(.toolCall(LiveToolCallPayload(
            id: "act-close-allowed",
            name: "act",
            lines: ["click 500 500"],
            target: nil,
            question: nil,
            text: nil,
            argumentsJSON: #"{"lines":["click 500 500"]}"#
        )))

        for _ in 0..<80 {
            if !backend.responses().isEmpty { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        await coordinator.stop()

        #expect(confirmCount.withLock { $0 } == 0)
        #expect(driver.clickedCount() == 1)
        #expect(backend.responses().first?.contains("\"ok\":true") == true)
    }

    @Test func liveCoordinatorStillPromptsWhenNeverAndAllowDestructiveDisabled() async throws {
        let backend = MockV257LiveBackend()
        let driver = MockV257InputDriver()
        let confirmCount = OSAllocatedUnfairLock(initialState: 0)

        var cfg = ZeusConfig()
        cfg.interactionMode = .act
        cfg.reviewMode = .never
        cfg.allowDestructiveInNeverMode = false
        cfg.voiceSpeakBackEnabled = false

        let coordinator = LiveMultimodalCoordinator(
            backend: backend,
            capturer: MockV257Capturer(),
            inputDriver: driver,
            config: cfg,
            snapshotProvider: { _ in AccessibilitySnapshot(windowContext: WindowContextSnapshot(), elements: []) },
            closeButtonInspector: { _ in "AXCloseButton" },
            onConfirmationRequest: { _, _ in
                confirmCount.withLock { $0 += 1 }
                return false
            }
        )

        try await coordinator.start()
        backend.emit(.toolCall(LiveToolCallPayload(
            id: "act-close-confirm",
            name: "act",
            lines: ["click 500 500"],
            target: nil,
            question: nil,
            text: nil,
            argumentsJSON: #"{"lines":["click 500 500"]}"#
        )))

        for _ in 0..<80 {
            if !backend.responses().isEmpty { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        await coordinator.stop()

        #expect(confirmCount.withLock { $0 } == 1)
        #expect(driver.clickedCount() == 0)
        #expect(backend.responses().first?.contains("\"ok\":false") == true)
    }
}

private final class MockV257LiveBackend: LiveMultimodalBackend, @unchecked Sendable {
    let backendName = "mock-v257"
    let maxVideoFPS = 1.0
    let audioSampleRate = 16_000
    let events: AsyncStream<LiveMultimodalEvent>
    private let continuation: AsyncStream<LiveMultimodalEvent>.Continuation
    private let storedResponses = OSAllocatedUnfairLock(initialState: [String]())

    init() {
        var cont: AsyncStream<LiveMultimodalEvent>.Continuation!
        self.events = AsyncStream { cont = $0 }
        self.continuation = cont
    }

    func emit(_ event: LiveMultimodalEvent) { continuation.yield(event) }
    func responses() -> [String] { storedResponses.withLock { $0 } }

    func connect(interactionMode: InteractionMode, speakAudio: Bool) async throws {}
    func sendAudioPCM16(_ pcmData: Data, sampleRate: Int) async {}
    func sendVideoFrame(_ jpegData: Data) async {}
    func sendText(_ text: String) async {}
    func sendToolResponse(callID: String, name: String, responseJSON: String) async {
        storedResponses.withLock { $0.append(responseJSON) }
    }
    func disconnect() async { continuation.finish() }
}

private final class MockV257InputDriver: DesktopInputDriver, @unchecked Sendable {
    private let clicks = OSAllocatedUnfairLock(initialState: 0)
    func clickedCount() -> Int { clicks.withLock { $0 } }

    func move(to point: CGPoint) async throws {}
    func click(at point: CGPoint, button: MouseButton, clicks count: Int) async throws {
        self.clicks.withLock { $0 += 1 }
    }
    func holdMouse(button: MouseButton) async throws {}
    func releaseMouse(button: MouseButton) async throws {}
    func releaseAllHeld() async {}
    func drag(from start: CGPoint, to end: CGPoint) async throws {}
    func drawPath(_ points: [CGPoint]) async throws {}
    func scroll(at point: CGPoint?, deltaX: Double, deltaY: Double) async throws {}
    func typeText(_ text: String, submit: Bool) async throws {}
    func hotkey(_ keys: [String]) async throws {}
    func openApp(_ name: String) async throws {}
    func openURL(_ urlString: String) async throws {}
    func spotlight(_ query: String) async throws {}
    func pasteText(_ text: String) async throws {}
}

private actor MockV257Capturer: ScreenCapturing {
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
