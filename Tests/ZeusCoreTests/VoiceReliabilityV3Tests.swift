import AVFoundation
import Foundation
import Testing
import ZeusCore
@testable import ZeusVoice

@Suite
struct VoiceReliabilityV3Tests {
    @Test
    func resamplingPreservesSignalAndRMSUsesSampleEnergy() throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let input = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4_800))
        #expect(AudioRecorder.computeRMS(buffer: input) == 0)
        let samples = try #require(input.floatChannelData?[0])
        input.frameLength = 4_800
        for index in 0..<4_800 {
            samples[index] = index < 2_400 ? -0.125 : 0.125
        }
        #expect(abs(AudioRecorder.computeRMS(buffer: input) - 0.75) < 0.001)
        let resampler = try PCMResampler(inputFormat: format, sampleRate: 16_000)
        let output = try #require(resampler.convert(input))
        #expect(output.format.sampleRate == 16_000)
        #expect(output.format.channelCount == 1)
        #expect(output.format.commonFormat == .pcmFormatInt16)
        // The first conversion can retain frames in the converter's priming buffer.
        #expect(output.frameLength > 1_200)
        let steadyOutput = try #require(resampler.convert(input))
        #expect((1_590...1_616).contains(Int(steadyOutput.frameLength)))
        let pcm = try #require(output.int16ChannelData?[0])
        #expect(abs(Int(pcm[400]) + 4_096) < 40)
        #expect(abs(Int(pcm[1_200]) - 4_096) < 40)
        #expect(AudioRecorder.computeRMS(buffer: output) == 0)
    }

    @Test
    func roomFloorLearnsWeightedBucketsAndExpiresOldQuietSamples() {
        var floor = AdaptiveRoomNoiseFloor()
        floor.observe(rms: 0.01, durationMs: 25)
        floor.observe(rms: 0.03, durationMs: 25)
        for _ in 0..<2 { floor.observe(rms: 0.04, durationMs: 50) }
        #expect(!floor.isLearned)
        #expect(floor.effectiveStartThreshold(base: 0.01) == 0.01)
        floor.observe(rms: 0.5, durationMs: 50)
        #expect(floor.isLearned)
        #expect(abs(floor.floorRMS - 0.02) < 0.0001)
        #expect(abs(floor.effectiveStartThreshold(base: 0.01) - 0.06) < 0.0001)
        #expect(abs(floor.effectiveContinueThreshold(base: 0.01) - 0.05) < 0.0001)
        for _ in 0..<60 { floor.observe(rms: 0.04, durationMs: 50) }
        #expect(abs(floor.floorRMS - 0.04) < 0.0001)
        floor.reset()
        #expect(floor == AdaptiveRoomNoiseFloor())
    }

    @Test
    func vadHonorsCooldownOnsetAndTrailingSilenceBoundaries() {
        var vad = VADStateMachine(config: VADConfig(
            speechMinDurationMs: 100, maxOnsetGapMs: 50,
            endSilenceDurationMs: 100, echoCooldownMs: 200
        ))
        vad.setSpeakerActive(true, elapsedMs: 0)
        vad.setSpeakerActive(false, elapsedMs: 100)
        let cooldownFrame = vad.processFrame(rms: 0.045, durationMs: 50, totalElapsedMs: 299)
        #expect(cooldownFrame == .none)
        #expect(vad.phase == .idle)
        let boundaryFrame = vad.processFrame(rms: 0.045, durationMs: 50, totalElapsedMs: 300)
        #expect(boundaryFrame == .none)
        #expect(vad.phase == .pendingSpeech)
        let briefGap = vad.processFrame(rms: 0, durationMs: 50, totalElapsedMs: 350)
        #expect(briefGap == .none)
        let onset = vad.processFrame(rms: 0.045, durationMs: 50, totalElapsedMs: 400) == .speechStarted(bargeIn: false)
        #expect(onset)
        let quietFrame = vad.processFrame(rms: 0, durationMs: 50, totalElapsedMs: 450)
        #expect(quietFrame == .none)
        #expect(vad.phase == .trailingSilence)
        let continuation = vad.processFrame(rms: 0.02, durationMs: 50, totalElapsedMs: 500)
        #expect(continuation == .none)
        #expect(vad.phase == .activeSpeech)
        let end = vad.processFrame(rms: 0, durationMs: 100, totalElapsedMs: 600)
        #expect(end == .utteranceEnded)
        #expect(vad.phase == .idle)
    }

    @Test(arguments: [
        VoiceTranscriber.TranscriptionEngine.parakeet, .whisperServer, .whisperCLI, .appleSpeech,
    ])
    func transcriptionFallsThroughUnavailableAndBlankBackends(
        expected: VoiceTranscriber.TranscriptionEngine
    ) async throws {
        let outcome = try await VoiceTranscriber.selectTranscript(
            preferParakeet: expected != .whisperServer,
            parakeet: { expected == .parakeet ? "  open free form  " : " \n" },
            whisperServer: { expected == .whisperServer ? "open free form" : nil },
            whisperCLI: { expected == .whisperCLI ? "open free form" : "" },
            appleSpeech: { "open free form" }
        )
        #expect(outcome.engine == expected)
        #expect(outcome.text == "open Freeform")
    }

    @Test
    func workerProtocolAndSilentWAV() throws {
        #expect(ParakeetTranscriber.parseResponseLine("worker startup") == .ignored)
        #expect(ParakeetTranscriber.parseResponseLine(#"{"id":-1}"#) == .ignored)
        #expect(ParakeetTranscriber.parseResponseLine(#"{"id":4294967296}"#) == .ignored)
        #expect(ParakeetTranscriber.parseResponseLine(#"{"id":7,"text":null}"#) == .result(id: 7, text: nil))
        #expect(VoiceTranscriber.cleanWhisperOutput(" [BLANK_AUDIO] hello [BLANK_AUDIO] ") == "hello")
        #expect(VoiceTranscriber.cleanWhisperOutput(" [BLANK_AUDIO] ").isEmpty)
        #expect(ParakeetTranscriber.packFrame(id: 7, samples: [1]).suffix(4) == Data([0, 0, 128, 63]))
        let wav = VoiceTranscriber.makeSilentWarmupWAV(durationMs: 10, sampleRate: 16_000)
        #expect(wav.count == 1_644)
        #expect(wav.prefix(4) == Data("RIFF".utf8))
        #expect(wav.dropFirst(44) == Data(repeating: 0, count: 1_600))
    }

    @Test
    func speakerSanitizesMarkupAndTruncatesAtWordOrGraphemeBoundary() {
        let text = "# **Read** [the docs](https://example.test)\n> Then run `zeus`\n```\nhello\n```"
        #expect(VoiceSpeaker.sanitizeForSpeech(text) == "Read the docs Then run zeus hello")
        #expect(VoiceSpeaker.sanitizeForSpeech("hello world again", maxChars: 13) == "hello world…")
        #expect(VoiceSpeaker.sanitizeForSpeech("👩🏽‍💻🙂hello", maxChars: 2) == "👩🏽‍💻🙂…")
        #expect(VoiceSpeaker.sanitizeForSpeech("hello", maxChars: 0).isEmpty)
    }

    @Test
    func speakerPlansColdWarmAndLegacyEngineRoutes() {
        let ready = VoiceReadiness(fishS2: true, kokoro: true, chatterbox: false, cloudKey: true)
        let cold = VoiceSpeaker.makePlan(engine: .fishS2Local, readiness: ready, fishS2Warmed: false)
        #expect(cold.routes == [.kokoroLocal, .fishS2Local])
        #expect(cold.warmsFishS2)
        let warm = VoiceSpeaker.makePlan(engine: .fishS2Local, readiness: ready, fishS2Warmed: true)
        #expect(warm.routes == [.fishS2Local, .kokoroLocal])
        #expect(!warm.warmsFishS2)
        for engine in [VoiceEngineKind.systemApple, .kokoroLocal, .chatterboxLocal] {
            #expect(VoiceSpeaker.makePlan(engine: engine, readiness: ready, fishS2Warmed: false).routes == [.kokoroLocal])
        }
        for engine in [VoiceEngineKind.fishStudioCloud, .fishRealtimeCloud, .fishLive3Agent] {
            #expect(VoiceSpeaker.makePlan(engine: engine, readiness: ready, fishS2Warmed: false).routes == [.fishCloud, .kokoroLocal])
        }
    }

    @MainActor
    @Test
    func stoppingIdleSpeakerAndRecognizerIsRepeatable() {
        let speaker = VoiceSpeaker()
        let recognizer = LiveSpeechRecognizer()
        var states: [Bool] = []
        speaker.onSpeakingStateChanged = { states.append($0) }
        for _ in 0..<2 {
            speaker.stop()
            recognizer.stop()
            #expect(!speaker.isSpeaking)
            #expect(!recognizer.isListening)
        }
        #expect(states == [false, false])
        let session = UUID()
        #expect(LiveSpeechRecognizer.shouldAttemptRouteRecovery(isListening: true, expectedSession: session, currentSession: session))
        #expect(!LiveSpeechRecognizer.shouldAttemptRouteRecovery(isListening: false, expectedSession: session, currentSession: session))
        #expect(!LiveSpeechRecognizer.shouldAttemptRouteRecovery(isListening: true, expectedSession: session, currentSession: UUID()))
    }

    @Test
    func endpointHoldsAreRelativeToLastSpeechAndIgnoreDuplicatePartials() {
        var endpoint = LiveSpeechEndpointTracker(shortCommandHold: 0.5, completeHold: 1, incompleteHold: 2)
        endpoint.noteSpeech(at: 0)
        #expect(!endpoint.shouldFinalize(at: 10))
        let shortPartial = endpoint.update(partial: " stop ", at: 10)
        #expect(shortPartial)
        let duplicate = endpoint.update(partial: "stop", at: 10.25)
        #expect(!duplicate)
        #expect(endpoint.shouldFinalize(at: 10.5))
        endpoint.noteSpeech(at: 11)
        #expect(!endpoint.shouldFinalize(at: 11.25))
        #expect(endpoint.shouldFinalize(at: 11.5))
        let incompletePartial = endpoint.update(partial: "open...", at: 12)
        #expect(incompletePartial)
        #expect(!endpoint.shouldFinalize(at: 13.75))
        #expect(endpoint.shouldFinalize(at: 14))
        let completePartial = endpoint.update(partial: "Open the window in the kitchen", at: 14)
        #expect(completePartial)
        #expect(!endpoint.shouldFinalize(at: 14.75))
        #expect(endpoint.shouldFinalize(at: 15))
    }

    @Test(arguments: ["let's talk", "let’s talk", "lets talk"])
    func routerNormalizesApostrophesAndNoiseTags(_ text: String) {
        #expect(VoiceIntentRouter.classify(
            "[BLANK_AUDIO] \(text) (cough) *click*",
            isRunning: true, isPaused: true, hasPendingConfirmation: true
        ) == .startTalk)
    }

    @Test
    func routerConfirmationPrecedesTaskControls() {
        func classify(_ text: String, running: Bool = true, paused: Bool = false, confirming: Bool = false) -> VoiceIntent {
            VoiceIntentRouter.classify(text, isRunning: running, isPaused: paused, hasPendingConfirmation: confirming)
        }
        #expect(classify("stop", confirming: true) == .denyConfirmation)
        #expect(classify("stop", paused: true) == .emergencyStop)
        #expect(classify("stop", running: false) == .command("stop"))
        #expect(classify("pause") == .pause)
        #expect(classify("pause", paused: true) == .command("pause"))
        #expect(classify("continue", paused: true) == .resume)
        #expect(classify("allow once", confirming: true) == .approveOnce)
        #expect(classify("allow all", confirming: true) == .approveSession)
        #expect(classify("[SILENCE] !") == .ignore)
    }
}

extension VoiceReliabilityV3Tests {
    @Test
    func fishTTSRequestUsesFixedEndpointAndOmitsBlankReference() throws {
        let request = try FishAudioTTSClient.buildRequest(
            text: "  say hello ", apiKey: " test-key ", model: " ", referenceID: " ", format: "pcm"
        )
        #expect(request.url?.absoluteString == "https://api.fish.audio/v1/tts")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer test-key")
        #expect(request.value(forHTTPHeaderField: "model") == "s2-pro")
        let data = try #require(request.httpBody)
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: String])
        #expect(json == ["text": "say hello", "format": "pcm", "latency": "balanced"])
        do {
            _ = try FishAudioTTSClient.buildRequest(text: " ", apiKey: "key")
            Issue.record("Expected empty text to be rejected")
        } catch FishAudioTTSError.emptyText {}
        do {
            _ = try FishAudioTTSClient.buildRequest(text: "hello", apiKey: " ")
            Issue.record("Expected a blank API key to be rejected")
        } catch FishAudioTTSError.missingAPIKey {}
    }

    @Test
    func fishRealtimeSerializesTranscriptionOnlySessionAndDecodesErrors() throws {
        let model = "variant&voice=custom"
        let url = FishRealtimeClient.endpointURL(model: model)
        #expect(url.scheme == "wss")
        #expect(url.host == "api.fish.audio")
        #expect(url.path == "/v1/realtime")
        #expect(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems == [
            URLQueryItem(name: "model", value: model),
        ])
        let frame = try FishRealtimeClient.makeSessionUpdateJSON(
            instructions: "Say \"hi\"", voiceReferenceID: " voice-id ", createResponse: false
        )
        let json = try #require(JSONSerialization.jsonObject(with: Data(frame.utf8)) as? [String: Any])
        let session = try #require(json["session"] as? [String: Any])
        let audio = try #require(session["audio"] as? [String: [String: Any]])
        #expect(json["type"] as? String == "session.update")
        #expect(session["instructions"] as? String == "Say \"hi\"")
        #expect(session["output_modalities"] as? [String] == ["text"])
        #expect(audio["output"]?["voice"] as? String == "voice-id")
        #expect((audio["input"]?["turn_detection"] as? [String: Any])?["create_response"] as? Bool == false)
        #expect(FishRealtimeClient.parseServerEvent(from: #"{"type":"error","error":{"message":"rate limited"}}"#) == .error("rate limited"))
        #expect(FishRealtimeClient.parseServerEvent(from: #"{"type":"error"}"#) == .error("Unknown realtime error"))
        #expect(FishRealtimeClient.parseServerEvent(from: #"{"type":"response.audio.delta","delta":"?"}"#) == .ignored("response.audio.delta"))
    }

    @Test
    func fishAgentValidatesEndpointsAndSerializesPrivacySettings() throws {
        #expect(try FishAgentClient.validateBaseURL(" https://api.fish.audio/v1 ").host == "api.fish.audio")
        #expect(try FishAgentClient.validateBaseURL("http://127.0.0.1:8080").port == 8080)
        #expect(try FishAgentClient.validateTransportURL("wss://project.livekit.cloud").scheme == "wss")
        for raw in ["https://api.fish.audio.example.test", "https://user@api.fish.audio", "http://127.0.0.1"] {
            #expect(throws: FishAgentError.invalidBaseURL(raw)) { try FishAgentClient.validateBaseURL(raw) }
        }
        for raw in ["ws://project.livekit.cloud", "wss://livekit.cloud.example.test", "wss://user@api.fish.audio"] {
            #expect(throws: FishAgentError.untrustedTransportURL(raw)) { try FishAgentClient.validateTransportURL(raw) }
        }
        let payload = FishAgentClient.makePrivateAgentPayload(
            voiceID: "voice", toolIDs: ["lookup"], systemPrompt: "Keep it brief", speakingLanguage: "ro"
        )
        let wire = try JSONSerialization.data(withJSONObject: payload)
        let json = try #require(JSONSerialization.jsonObject(with: wire) as? [String: Any])
        let config = try #require(json["config"] as? [String: [String: Any]])
        #expect(json["public_enabled"] as? Bool == false)
        #expect(config["conversation"]?["record_audio"] as? Bool == false)
        #expect(config["voice"]?["speaking_language"] as? String == "ro")
        #expect(config["voice"]?["voice_id"] as? String == "voice")
        #expect(config["prompt"]?["system_prompt"] as? String == "Keep it brief")
        #expect(config["tools"]?["tool_ids"] as? [String] == ["lookup"])
    }

    @Test
    func fishHTTPFailuresAreClassifiedWithoutTransport() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FishFailureProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let agent = FishAgentClient(session: session)
        await #expect(throws: FishAgentError.httpError(429, String(repeating: "x", count: 512))) {
            try await agent.verifyAgent(apiKey: "key", agentID: "test-agent")
        }
        let tts = FishAudioTTSClient(session: session)
        do {
            _ = try await tts.synthesize(text: "hello", apiKey: "key")
            Issue.record("Expected a Fish TTS HTTP error")
        } catch FishAudioTTSError.httpError(let status, let body) {
            #expect(status == 429)
            #expect(body == String(repeating: "x", count: 240))
        }
    }
}

private final class FishFailureProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: 429, httpVersion: nil, headerFields: nil) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(repeating: 120, count: 600))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

extension VoiceReliabilityV3Tests {
    @Test
    func adaptiveVADRejectsSteadyRoomNoiseAndEndsOnReturnToFloor() {
        var vad = VADStateMachine(config: VADConfig(
            speechMinDurationMs: 100, endSilenceDurationMs: 100, adaptiveNoiseFloor: true
        ))
        for frame in 1...4 {
            let learningFrame = vad.processFrame(rms: 0.03, durationMs: 50, totalElapsedMs: frame * 50)
            #expect(learningFrame == .none)
        }
        let belowAdaptiveThreshold = vad.processFrame(rms: 0.08, durationMs: 50, totalElapsedMs: 250)
        #expect(belowAdaptiveThreshold == .none)
        #expect(vad.phase == .idle)
        let firstSpeechFrame = vad.processFrame(rms: 0.12, durationMs: 50, totalElapsedMs: 300)
        #expect(firstSpeechFrame == .none)
        let speechOnset = vad.processFrame(rms: 0.12, durationMs: 50, totalElapsedMs: 350) == .speechStarted(bargeIn: false)
        #expect(speechOnset)
        let firstQuietFrame = vad.processFrame(rms: 0.03, durationMs: 50, totalElapsedMs: 400)
        #expect(firstQuietFrame == .none)
        let trailingEnd = vad.processFrame(rms: 0.03, durationMs: 50, totalElapsedMs: 450)
        #expect(trailingEnd == .utteranceEnded)
    }

    @Test
    func mlxSnapshotResolutionSkipsIncompleteSnapshots() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let snapshots = root.appendingPathComponent("hub/models--example--voice/snapshots")
        let complete = snapshots.appendingPathComponent("complete")
        let partial = snapshots.appendingPathComponent("partial")
        try fm.createDirectory(at: complete, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: partial, withIntermediateDirectories: true)
        #expect(LocalMLXVoiceBackend.resolveLocalSnapshotPath(
            for: "example/voice", environment: [:], candidateRoots: [root.path]
        ) == nil)
        try Data("{}".utf8).write(to: complete.appendingPathComponent("config.json"))
        let resolved = try #require(LocalMLXVoiceBackend.resolveLocalSnapshotPath(
            for: "example/voice", environment: [:], candidateRoots: [root.path]
        ))
        #expect(URL(fileURLWithPath: resolved).pathComponents.suffix(4) == complete.pathComponents.suffix(4))
    }
}

extension VoiceReliabilityV3Tests {
    @Test
    func realtimeEchoGateReleasesAtCooldownBoundary() {
        let gate = EchoGate(config: VADConfig(bargeInThreshold: 0.25, echoCooldownMs: 200))
        let start = ContinuousClock.now
        #expect(!gate.suppresses(level: 0, at: start))
        gate.setSpeakerActive(true, at: start)
        #expect(gate.suppresses(level: 0.24, at: start))
        #expect(!gate.suppresses(level: 0.25, at: start))
        let end = start.advanced(by: .seconds(1))
        gate.setSpeakerActive(false, at: end)
        #expect(gate.suppresses(level: 0, at: end.advanced(by: .milliseconds(199))))
        #expect(!gate.suppresses(level: 0, at: end.advanced(by: .milliseconds(200))))
    }
}
