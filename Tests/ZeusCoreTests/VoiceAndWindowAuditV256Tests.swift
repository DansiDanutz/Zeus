import AppKit
import AVFoundation
import CoreAudio
import Foundation
import os
import SwiftUI
import Testing
@testable import ZeusBrain
import ZeusCore
import ZeusDesktop
@testable import ZeusUI
@testable import ZeusVoice

@Suite("VoiceAndWindowAuditV256")
struct VoiceAndWindowAuditV256Tests {
    @Test func pcmResamplerRoutesChannelZeroOnDiscreteFourChannelInput() throws {
        let discreteTag = kAudioChannelLayoutTag_DiscreteInOrder | 4
        let layout = AVAudioChannelLayout(layoutTag: discreteTag)!
        let inFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 48_000,
            interleaved: false,
            channelLayout: layout
        )

        let resampler = try PCMResampler(inputFormat: inFormat, sampleRate: 16_000)
        guard let inBuf = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: 2_048),
              let channels = inBuf.floatChannelData else {
            Issue.record("Failed to allocate 4ch Float32 input buffer")
            return
        }
        inBuf.frameLength = 2_048
        for i in 0..<2_048 {
            let sample = Float(sin(2.0 * Double.pi * 440.0 * Double(i) / 48_000.0)) * 0.5
            for ch in 0..<4 {
                channels[ch][i] = sample
            }
        }

        guard let outBuf = resampler.convert(inBuf),
              let samples = outBuf.int16ChannelData?[0],
              outBuf.frameLength > 0 else {
            Issue.record("PCMResampler produced empty output for 4ch DiscreteInOrder input")
            return
        }

        var maxAbs = 0
        for i in 0..<Int(outBuf.frameLength) {
            let mag = abs(Int(samples[i]))
            if mag > maxAbs { maxAbs = mag }
        }
        #expect(maxAbs > 5_000)
    }

    @Test func otherMicMonitorIgnoresBackgroundAudioHelpersWhileFlaggingCalls() {
        #expect(OtherMicMonitor.isExternalRecordingApp(bundleID: "com.openai.codex.system-audio-spectrum", ownBundleID: "dev.danslab.zeus") == false)
        #expect(OtherMicMonitor.isExternalRecordingApp(bundleID: "com.existential.BlackHole", ownBundleID: "dev.danslab.zeus") == false)
        #expect(OtherMicMonitor.isExternalRecordingApp(bundleID: "com.rogueamoeba.loopback", ownBundleID: "dev.danslab.zeus") == false)
        #expect(OtherMicMonitor.isExternalRecordingApp(bundleID: "com.apple.FaceTime", ownBundleID: "dev.danslab.zeus") == true)
        #expect(OtherMicMonitor.isExternalRecordingApp(bundleID: "us.zoom.xos", ownBundleID: "dev.danslab.zeus") == true)
    }

    @Test func externalMicYieldTrackerExpiresBaselineAfterRelease() {
        var tracker = ExternalMicYieldTracker(initialActive: ["us.zoom.xos"])
        #expect(tracker.poll(currentActive: ["us.zoom.xos"]) == nil)
        #expect(tracker.poll(currentActive: []) == nil)
        #expect(tracker.baseline.isEmpty)
        #expect(tracker.poll(currentActive: ["us.zoom.xos"]) == "us.zoom.xos")
        #expect(tracker.poll(currentActive: ["com.apple.FaceTime"]) == "com.apple.FaceTime")
    }

    @Test func geminiResolvedLiveModelMapsNonLiveModelsToGemini4Live() {
        #expect(GeminiLiveMultimodalClient.resolvedLiveModel(for: "gemini-2.5-flash") == "gemini-4-live")
        #expect(GeminiLiveMultimodalClient.resolvedLiveModel(for: "gemini-4-live") == "gemini-4-live")
        #expect(GeminiLiveMultimodalClient.resolvedLiveModel(for: "gemini-2.5-flash-live-preview") == "gemini-2.5-flash-live-preview")
        #expect(GeminiLiveMultimodalClient.resolvedLiveModel(for: "  ") == "gemini-4-live")
    }

    @Test func whisperLanguageCodeUsesAutoForMultilingualModels() {
        #expect(VoiceTranscriber.whisperLanguageCode(forModelPath: "/models/ggml-large-v3-turbo-q5_0.bin") == "auto")
        #expect(VoiceTranscriber.whisperLanguageCode(forModelPath: "/models/ggml-base.bin") == "auto")
        #expect(VoiceTranscriber.whisperLanguageCode(forModelPath: "/models/ggml-base.en.bin") == "en")
    }

    @MainActor
    @Test func commandBarExpandsHeightForLiveReplyCard() {
        let shortHeight = CommandBarView.measuredReplyTextHeight("OK")
        #expect(shortHeight >= 20.0)

        let longReply = Array(repeating: "Aceasta este o propozitie lunga de test pentru raspunsul afisat in cardul Zeus.", count: 14).joined(separator: " ")
        let longHeight = CommandBarView.measuredReplyTextHeight(longReply)
        #expect(longHeight > 150.0)

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zeus-v256-hud-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let controller = AppController(
            configStore: ConfigStore(configURL: tempDir.appendingPathComponent("config.json")),
            learningStore: SelfLearningStore(memoryURL: tempDir.appendingPathComponent("memory.json"))
        )
        controller.liveReplyText = "Nu am reușit să aduc Freeform în prim-plan (fereastra T3 Code a rămas activă), așa că nu am putut desena scara. Deschide manual Freeform și îți desenez scara imediat."

        let hosting = NSHostingView(
            rootView: CommandBarView(
                controller: controller,
                onOpenSettings: {},
                onOpenOnboarding: {}
            )
        )
        hosting.frame = NSRect(x: 0, y: 0, width: 410, height: 400)
        hosting.layoutSubtreeIfNeeded()
        #expect(hosting.fittingSize.height >= 110.0)
    }

    @Test func liveCoordinatorCallsOnHangupOnVoiceStop() async throws {
        let backend = MockV256LiveBackend()
        let hangups = OSAllocatedUnfairLock(initialState: 0)

        var cfg = ZeusConfig()
        cfg.interactionMode = .guide
        cfg.voiceSpeakBackEnabled = false

        let coordinator = LiveMultimodalCoordinator(
            backend: backend,
            capturer: MockV256Capturer(),
            inputDriver: DryRunInputDriver(),
            config: cfg,
            snapshotProvider: { _ in AccessibilitySnapshot(windowContext: WindowContextSnapshot(), elements: []) },
            closeButtonInspector: { _ in nil },
            onHangup: {
                hangups.withLock { $0 += 1 }
            }
        )

        try await coordinator.start()
        backend.emit(.inputTranscript("stop"))

        for _ in 0..<50 {
            if hangups.withLock({ $0 >= 1 }) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        await coordinator.stop()

        #expect(hangups.withLock { $0 } == 1)
    }
}

private final class MockV256LiveBackend: LiveMultimodalBackend, @unchecked Sendable {
    let backendName = "mock-v256"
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

private actor MockV256Capturer: ScreenCapturing {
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
