import Foundation
import Testing
import ZeusCore

@testable import ZeusVoice

@Suite("VoiceEngine")
struct VoiceEngineTests {
    // MARK: - Config

    @Test("ZeusConfig round-trips the v1.0.0 voice, speed and fallback fields")
    func configRoundTrip() throws {
        let config = ZeusConfig(
            voiceEngine: .kokoroLocal,
            speedProfile: .fastest,
            autoFallbackEnabled: false,
            fallbackChain: [ModelFallbackTarget(id: "one", provider: .ollama, model: "qwen3:8b", enabled: false)]
        )

        let decoded = try JSONDecoder().decode(ZeusConfig.self, from: JSONEncoder().encode(config))

        #expect(decoded == config)
        #expect(decoded.voiceEngine == .kokoroLocal)
        #expect(decoded.speedProfile == .fastest)
        #expect(!decoded.autoFallbackEnabled)
        #expect(decoded.fallbackChain.map(\.id) == ["one"])
    }

    @Test("ZeusConfig decodes legacy v0.4.0 JSON with v1.0.0 defaults")
    func configLegacyDecode() throws {
        let legacy = #"""
        {"provider":"deepseek","model":"deepseek-flash","interactionMode":"act",
         "voiceHotkey":"ctrl+space","maxSteps":12,"voiceSpeakBackEnabled":true}
        """#

        let decoded = try JSONDecoder().decode(ZeusConfig.self, from: Data(legacy.utf8))

        #expect(decoded.maxSteps == 12)
        #expect(decoded.voiceSpeakBackEnabled)
        #expect(decoded.voiceEngine == .fishS2Local)
        #expect(decoded.speedProfile == .balanced)
        #expect(decoded.autoFallbackEnabled)
        #expect(decoded.fallbackChain == ModelFallbackTarget.defaults)
    }

    // MARK: - Text

    @Test("splitIntoSentences keeps punctuation and does not split decimals or domains")
    func sentenceSplitting() {
        let parts = VoiceSpeaker.splitIntoSentences(
            "The total came to 3.14 dollars on example.com today. Should I send the receipt now? "
                + "Everything else is already finished!"
        )

        #expect(parts == [
            "The total came to 3.14 dollars on example.com today.",
            "Should I send the receipt now?",
            "Everything else is already finished!",
        ])
    }

    @Test("splitIntoSentences merges tiny fragments with a neighbor")
    func sentenceMerging() {
        #expect(VoiceSpeaker.splitIntoSentences("Done. I opened the calculator for you.")
            == ["Done. I opened the calculator for you."])
        #expect(VoiceSpeaker.splitIntoSentences("I opened the calculator for you. Done.")
            == ["I opened the calculator for you. Done."])
        #expect(VoiceSpeaker.splitIntoSentences("Ok.") == ["Ok."])
        #expect(VoiceSpeaker.splitIntoSentences("  \n ").isEmpty)
    }

    @Test("Speech text is stripped of markdown and capped")
    func sanitizing() {
        let clean = VoiceSpeaker.sanitizeForSpeech("## Done\n> Saw [the docs](https://example.com) in `Safari`")
        let long = VoiceSpeaker.splitIntoSentences(String(repeating: "A fairly long sentence here. ", count: 200))

        #expect(clean == "Done Saw the docs in Safari")
        #expect(long.joined(separator: " ").count <= 1601)
        #expect(VoiceSpeaker.sanitizeForSpeech("anything", maxChars: 0).isEmpty)
    }

    // MARK: - Intents

    @Test(
        "VoiceIntentRouter classifies reflexes while a task runs",
        arguments: [
            ("stop", false, VoiceIntent.emergencyStop),
            ("Pause.", false, .pause),
            ("resume", true, .resume),
        ]
    )
    func runningReflexes(transcript: String, isPaused: Bool, expected: VoiceIntent) {
        let intent = VoiceIntentRouter.classify(
            transcript, isRunning: true, isPaused: isPaused, hasPendingConfirmation: false
        )

        #expect(intent == expected)
    }

    @Test(
        "VoiceIntentRouter answers pending confirmations",
        arguments: [
            ("yes", VoiceIntent.approveOnce),
            ("Allow.", .approveOnce),
            ("allow all", .approveSession),
            ("no", .denyConfirmation),
        ]
    )
    func confirmations(transcript: String, expected: VoiceIntent) {
        let intent = VoiceIntentRouter.classify(
            transcript, isRunning: true, isPaused: false, hasPendingConfirmation: true
        )

        #expect(intent == expected)
    }

    @Test(
        "VoiceIntentRouter ignores Whisper blanks and routes modes and commands",
        arguments: [
            ("[BLANK_AUDIO]", VoiceIntent.ignore),
            ("(music)", .ignore),
            (" . ", .ignore),
            ("switch to guide mode", .switchMode(.guide)),
            ("act mode", .switchMode(.act)),
            ("open the calculator", .command("open the calculator")),
        ]
    )
    func idleRouting(transcript: String, expected: VoiceIntent) {
        let intent = VoiceIntentRouter.classify(
            transcript, isRunning: false, isPaused: false, hasPendingConfirmation: false
        )

        #expect(intent == expected)
    }

    // MARK: - VAD

    /// Feeds 10 ms frames and returns every non-trivial action with its timestamp.
    private func feed(
        _ machine: inout VADStateMachine,
        clock: inout Int,
        rms: Float,
        milliseconds: Int
    ) -> [(at: Int, action: VADAction)] {
        var actions: [(at: Int, action: VADAction)] = []
        for _ in 0..<(milliseconds / 10) {
            clock += 10
            let action = machine.processFrame(rms: rms, durationMs: 10, totalElapsedMs: clock)
            if action != .none { actions.append((clock, action)) }
        }
        return actions
    }

    @Test("VAD starts after 220ms of speech, holds soft speech, and cuts after 1350ms of silence")
    func vadTimeline() {
        var machine = VADStateMachine()
        var clock = 0

        #expect(feed(&machine, clock: &clock, rms: 0.01, milliseconds: 500).isEmpty)
        #expect(machine.phase == .idle)

        #expect(feed(&machine, clock: &clock, rms: 0.1, milliseconds: 210).isEmpty)
        #expect(machine.phase == .pendingSpeech)
        let start = feed(&machine, clock: &clock, rms: 0.1, milliseconds: 10)
        #expect(start.map(\.action) == [.speechStarted(bargeIn: false)])
        #expect(start.map(\.at) == [720])
        #expect(machine.isSpeaking)

        // Hysteresis keeps mid-sentence soft audio (0.03 < start 0.045, >= continue 0.020) alive.
        #expect(feed(&machine, clock: &clock, rms: 0.03, milliseconds: 800).isEmpty)
        #expect(machine.phase == .activeSpeech)

        #expect(feed(&machine, clock: &clock, rms: 0.01, milliseconds: 1340).isEmpty)
        #expect(machine.phase == .trailingSilence)
        let end = feed(&machine, clock: &clock, rms: 0.01, milliseconds: 10)
        #expect(end.map(\.action) == [.utteranceEnded])
        #expect(end.map(\.at) == [2870])
        #expect(!machine.isSpeaking)
    }

    @Test("VAD requires continuous speech and resets on a gap")
    func vadGapResetsOnset() {
        var machine = VADStateMachine()
        var clock = 0

        _ = feed(&machine, clock: &clock, rms: 0.1, milliseconds: 200)
        _ = feed(&machine, clock: &clock, rms: 0.01, milliseconds: 10)

        #expect(feed(&machine, clock: &clock, rms: 0.1, milliseconds: 200).isEmpty)
    }

    @Test("VAD ends an utterance at the maximum duration")
    func vadMaxDuration() {
        var machine = VADStateMachine()
        var clock = 0

        let actions = feed(&machine, clock: &clock, rms: 0.3, milliseconds: 25_000)

        #expect(actions.map(\.action) == [.speechStarted(bargeIn: false), .utteranceEnded])
        #expect(actions.last?.at == 25_000)
    }

    @Test("VAD suppresses speaker echo but accepts a loud barge-in")
    func vadEchoGate() {
        var machine = VADStateMachine()
        var clock = 0
        machine.setSpeakerActive(true, elapsedMs: clock)

        #expect(feed(&machine, clock: &clock, rms: 0.2, milliseconds: 1000).isEmpty)

        let actions = feed(&machine, clock: &clock, rms: 0.3, milliseconds: 120)
        #expect(actions.map(\.action) == [.speechStarted(bargeIn: true)])
        #expect(actions.map(\.at) == [1120])
    }

    @Test("VAD holds the barge-in threshold for 500ms after the speaker stops")
    func vadCooldown() {
        var machine = VADStateMachine()
        var clock = 0
        machine.setSpeakerActive(true, elapsedMs: clock)
        _ = feed(&machine, clock: &clock, rms: 0.0, milliseconds: 100)
        machine.setSpeakerActive(false, elapsedMs: clock)

        #expect(machine.lastSpeakerEndedMs == 100)
        #expect(feed(&machine, clock: &clock, rms: 0.15, milliseconds: 490).isEmpty)
        #expect(machine.phase == .idle)

        let actions = feed(&machine, clock: &clock, rms: 0.15, milliseconds: 230)
        #expect(actions.map(\.action) == [.speechStarted(bargeIn: false)])
        #expect(actions.map(\.at) == [810])
    }

    @Test("Pre-roll keeps just enough of the newest audio")
    func preRoll() {
        var buffer = PreRollBuffer<Int>(capacityMs: 300)

        for index in 1...10 {
            buffer.append(index, durationMs: 100)
        }

        #expect(buffer.drain() == [8, 9, 10])
        #expect(buffer.drain().isEmpty)
    }

    // MARK: - Routing

    private let allReady = VoiceReadiness(fishS2: true, kokoro: true, chatterbox: true, cloudKey: true)

    @Test("Cold Fish S2 answers with Kokoro first and warms Fish; warm Fish is used directly")
    func warmHandoff() {
        let cold = VoiceSpeaker.makePlan(engine: .fishS2Local, readiness: allReady, fishS2Warmed: false)
        let warm = VoiceSpeaker.makePlan(engine: .fishS2Local, readiness: allReady, fishS2Warmed: true)

        #expect(cold == VoicePlan(routes: [.kokoroLocal, .fishS2Local], warmsFishS2: true))
        #expect(warm == VoicePlan(routes: [.fishS2Local, .kokoroLocal], warmsFishS2: false))
    }

    @Test("Routes skip unavailable engines and never include a system voice")
    func routeFallbacks() {
        let noKey = VoiceReadiness(fishS2: false, kokoro: true, chatterbox: false, cloudKey: false)
        let nothing = VoiceReadiness(fishS2: false, kokoro: false, chatterbox: false, cloudKey: false)

        #expect(VoiceSpeaker.makePlan(engine: .fishStudioCloud, readiness: noKey, fishS2Warmed: false).routes == [.kokoroLocal])
        #expect(VoiceSpeaker.makePlan(engine: .fishStudioCloud, readiness: allReady, fishS2Warmed: false).routes == [.fishCloud, .kokoroLocal])
        #expect(VoiceSpeaker.makePlan(engine: .systemApple, readiness: allReady, fishS2Warmed: false).routes == [.kokoroLocal])
        #expect(VoiceSpeaker.makePlan(engine: .chatterboxLocal, readiness: nothing, fishS2Warmed: false).routes.isEmpty)
    }

    @Test("previewSpeak aligns .systemApple with Kokoro routing and reports missing cloud keys")
    @MainActor
    func previewErrors() async {
        let speaker = VoiceSpeaker()

        let system = await speaker.previewSpeak("Testing.", config: ZeusConfig(voiceEngine: .systemApple), fishAPIKey: nil)
        await speaker.shutdown()
        let cloud = await speaker.previewSpeak("Testing.", config: ZeusConfig(voiceEngine: .fishStudioCloud), fishAPIKey: " ")

        #expect(system.error?.contains("disabled") != true)
        #expect(cloud.error == FishAudioTTSError.missingAPIKey.localizedDescription)
        #expect(!speaker.isSpeaking)
    }

    // MARK: - Fish Studio HTTP

    @Test("FishAudioTTSClient builds an authorized JSON request")
    func ttsRequest() throws {
        let request = try FishAudioTTSClient.buildRequest(
            text: " Hello ", apiKey: " test-key ", model: "s2-pro", referenceID: "voice-1"
        )
        let httpBody = try #require(request.httpBody)
        let body = try #require(try JSONSerialization.jsonObject(with: httpBody) as? [String: Any])

        #expect(request.url?.absoluteString == "https://api.fish.audio/v1/tts")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer test-key")
        #expect(request.value(forHTTPHeaderField: "model") == "s2-pro")
        #expect(body["text"] as? String == "Hello")
        #expect(body["reference_id"] as? String == "voice-1")
    }

    @Test("FishAudioTTSClient rejects a missing key and empty text")
    func ttsValidation() {
        #expect(throws: FishAudioTTSError.self) {
            try FishAudioTTSClient.buildRequest(text: "Hello", apiKey: "  ")
        }
        #expect(throws: FishAudioTTSError.self) {
            try FishAudioTTSClient.buildRequest(text: "  ", apiKey: "test-key")
        }
    }

    // MARK: - Fish Realtime

    @Test("Realtime endpoint targets the mini model on api.fish.audio")
    func realtimeEndpoint() {
        #expect(FishRealtimeClient.endpointURL().absoluteString
            == "wss://api.fish.audio/v1/realtime?model=realtime-1-mini")
        #expect(FishRealtimeClient.endpointURL(model: "other").query == "model=other")
    }

    @Test("Realtime session.update uses the GA schema and optional voice")
    func realtimeSessionUpdate() throws {
        func session(voice: String?) throws -> [String: Any] {
            let text = try FishRealtimeClient.makeSessionUpdateJSON(instructions: "Be brief.", voiceReferenceID: voice)
            let json = try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
            #expect(json["type"] as? String == "session.update")
            return try #require(json["session"] as? [String: Any])
        }

        let withVoice = try session(voice: " voice-9 ")
        let audio = try #require(withVoice["audio"] as? [String: Any])
        let input = try #require(audio["input"] as? [String: Any])
        let output = try #require(audio["output"] as? [String: Any])
        let turns = try #require(input["turn_detection"] as? [String: Any])

        #expect(withVoice["type"] as? String == "realtime")
        #expect(withVoice["instructions"] as? String == "Be brief.")
        #expect(turns["type"] as? String == "server_vad")
        #expect(output["voice"] as? String == "voice-9")

        let withoutVoice = try session(voice: "  ")
        let plainAudio = try #require(withoutVoice["audio"] as? [String: Any])
        #expect((plainAudio["output"] as? [String: Any])?["voice"] == nil)
    }

    @Test(
        "Realtime server events parse",
        arguments: [
            (#"{"type":"session.created"}"#, FishRealtimeServerEvent.sessionUpdated),
            (#"{"type":"session.updated"}"#, .sessionUpdated),
            (#"{"type":"input_audio_buffer.speech_started"}"#, .speechStarted),
            (#"{"type":"input_audio_buffer.speech_stopped"}"#, .speechStopped),
            (#"{"type":"conversation.item.input_audio_transcription.completed","transcript":"hi"}"#, .userTranscript("hi")),
            (#"{"type":"response.output_audio.delta","delta":"AQI="}"#, .audioDelta(Data([1, 2]))),
            (#"{"type":"response.audio.delta","delta":"AQI="}"#, .audioDelta(Data([1, 2]))),
            (#"{"type":"response.audio.delta","delta":"!!"}"#, .ignored("response.audio.delta")),
            (#"{"type":"response.output_audio_transcript.delta","delta":"a"}"#, .assistantTextDelta("a")),
            (#"{"type":"response.audio_transcript.delta","delta":"b"}"#, .assistantTextDelta("b")),
            (#"{"type":"response.text.delta","delta":"c"}"#, .assistantTextDelta("c")),
            (#"{"type":"response.done"}"#, .responseDone),
            (#"{"type":"error","error":{"message":"bad"}}"#, .error("bad")),
            (#"{"type":"error"}"#, .error("Unknown realtime error")),
            (#"{"type":"rate_limits.updated"}"#, .ignored("rate_limits.updated")),
            ("not json", .ignored("unparseable")),
        ]
    )
    func realtimeEvents(json: String, expected: FishRealtimeServerEvent) {
        #expect(FishRealtimeClient.parseServerEvent(from: json) == expected)
    }

    @Test("Realtime prompt frames create a user item then request a response")
    func realtimePromptFrames() throws {
        let frames = try FishRealtimeClient.makeAssistantPromptFrames("Task \"done\"")
        let types = try frames.map { frame in
            (try JSONSerialization.jsonObject(with: Data(frame.utf8)) as? [String: Any])?["type"] as? String
        }

        #expect(types == ["conversation.item.create", "response.create"])
        #expect(frames[0].contains(#"Task \"done\""#))
    }

    @Test("Realtime PCM16 converts to 24kHz Float32")
    func realtimePlaybackBuffer() throws {
        let buffer = try #require(
            FishRealtimeClient.makePlaybackBuffer(pcm16: Data([0x00, 0x40, 0x00, 0x80, 0x7F]))
        )
        let samples = try #require(buffer.floatChannelData?[0])

        #expect(buffer.format.sampleRate == 24_000)
        #expect(buffer.frameLength == 2)
        #expect(samples[0] == 0.5)
        #expect(samples[1] == -1.0)
        #expect(FishRealtimeClient.makePlaybackBuffer(pcm16: Data()) == nil)
    }

    @Test("Realtime echo gate mutes quiet input while Zeus is audible")
    func realtimeEchoGate() {
        let gate = EchoGate()
        let now = ContinuousClock.now

        #expect(!gate.suppresses(level: 0.1, at: now))
        gate.setSpeakerActive(true, at: now)
        #expect(gate.suppresses(level: 0.1, at: now))
        #expect(!gate.suppresses(level: 0.3, at: now))
        gate.setSpeakerActive(false, at: now)
        #expect(gate.suppresses(level: 0.1, at: now + .milliseconds(499)))
        #expect(!gate.suppresses(level: 0.1, at: now + .milliseconds(500)))
    }

    @Test("Realtime connect refuses an empty key without touching the network")
    func realtimeMissingKey() async {
        let client = FishRealtimeClient()

        await #expect(throws: FishRealtimeClientError.self) {
            try await client.connect(apiKey: "   ", instructions: "x")
        }
        client.interruptOutput()
        client.disconnect()
    }

    // MARK: - MLX worker protocol

    /// A stand-in for zeus_tts_worker.py that needs no models.
    private static let fakeWorker = #"""
    import json, os, sys
    print(json.dumps({"event": "ready"}), flush=True)
    for line in sys.stdin:
        req = json.loads(line)
        cmd, rid = req["cmd"], req.get("id")
        def emit(**kw):
            print(json.dumps(dict(id=rid, **kw)), flush=True)
        if cmd == "quit":
            break
        if req["model"] == "crash":
            sys.exit(1)
        if req["model"] == "broken":
            emit(event="error", error="no such model")
        elif cmd == "warmup":
            emit(event="warmed")
        else:
            for i in range(2):
                path = os.path.join(req["out_dir"], "zeus-tts-%s-%03d.wav" % (rid, i))
                open(path, "wb").close()
                emit(event="chunk", wav=path)
            emit(event="done", chunks=2)
    """#

    private func withFakeWorker(_ body: (LocalMLXVoiceBackend) async throws -> Void) async throws {
        let script = FileManager.default.temporaryDirectory
            .appendingPathComponent("zeus-fake-worker-\(UUID().uuidString).py")
        try Self.fakeWorker.write(to: script, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: script) }
        let backend = LocalMLXVoiceBackend(pythonPath: "/usr/bin/python3", workerScriptPath: script.path)
        do {
            try await body(backend)
        } catch {
            await backend.shutdown()
            throw error
        }
        await backend.shutdown()
    }

    private func collect(_ backend: LocalMLXVoiceBackend, model: String) async throws -> [URL] {
        var urls: [URL] = []
        for try await url in await backend.synthesizeStream(
            modelID: model, text: "hello", voice: "af_heart", speed: 1
        ) {
            urls.append(url)
        }
        return urls
    }

    @Test("MLX backend warms one model at a time and streams chunks in order")
    func mlxProtocol() async throws {
        try await withFakeWorker { backend in
            try await backend.warmup(modelID: "alpha")
            #expect(await backend.isModelWarmed("alpha"))

            let urls = try await collect(backend, model: "beta")
            defer { urls.forEach { try? FileManager.default.removeItem(at: $0) } }

            #expect(urls.map { $0.lastPathComponent.suffix(7) } == ["000.wav", "001.wav"])
            #expect(await backend.isModelWarmed("beta"))
            #expect(!(await backend.isModelWarmed("alpha")))
        }
    }

    @Test("MLX backend surfaces worker errors and recovers after a crash")
    func mlxErrors() async throws {
        try await withFakeWorker { backend in
            await #expect(throws: LocalMLXVoiceError.self) { try await backend.warmup(modelID: "broken") }
            await #expect(throws: LocalMLXVoiceError.self) { _ = try await collect(backend, model: "crash") }

            try await backend.warmup(modelID: "alpha")
            #expect(await backend.isModelWarmed("alpha"))

            await backend.shutdown()
            #expect(!(await backend.isModelWarmed("alpha")))
        }
    }

    // MARK: - Turn Coalescing & Whisper Order

    @Test("VoiceTurnAssembler merges incomplete mid-thought voice fragments into one command")
    func turnAssemblerCoalesces() {
        var assembler = VoiceTurnAssembler(holdWaitSeconds: 1.8)
        let now = Date()

        let first = assembler.ingest("Can you write me?", now: now)
        #expect(first == .hold(buffered: "Can you write me?", waitSeconds: 1.8))

        let second = assembler.ingest("something in the", now: now.addingTimeInterval(0.9))
        #expect(second == .hold(buffered: "Can you write me something in the", waitSeconds: 1.8))

        let third = assembler.ingest("T3 Code window right now", now: now.addingTimeInterval(1.5))
        #expect(third == .dispatch("Can you write me something in the T3 Code window right now"))
    }

    @Test("VoiceTurnAssembler dispatches complete commands and running reflexes immediately")
    func turnAssemblerImmediateDispatch() {
        var assembler = VoiceTurnAssembler()
        #expect(assembler.ingest("Open Safari") == .dispatch("Open Safari"))
        #expect(assembler.ingest("stop", isRunning: true) == .dispatch("stop"))
        #expect(VoiceTurnAssembler.looksIncomplete("Can you write me"))
        #expect(!VoiceTurnAssembler.looksIncomplete("Help me"))
    }

    @Test("VoiceTranscriber prioritizes large-v3-turbo model across directories")
    func whisperModelPriority() {
        let models = VoiceTranscriber.locateWhisperModels()
        if let turbo = models.firstIndex(where: { $0.contains("large-v3-turbo") }),
           let base = models.firstIndex(where: { $0.contains("ggml-base") }) {
            #expect(turbo < base)
        }
        #expect(VoiceTranscriber.defaultVocabularyPrompt.contains("Zeus"))
        #expect(VoiceTranscriber.defaultVocabularyPrompt.contains("T3 Code"))
    }
}
