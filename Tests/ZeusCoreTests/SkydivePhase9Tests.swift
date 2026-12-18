import Foundation
import Testing
import ZeusBrain
import ZeusCore
import ZeusVoice

@Suite("SkydivePhase9")
struct SkydivePhase9Tests {
    @Test("Codex CLI arguments isolate config/rules and suppress interactive approval prompts")
    func codexFastConfigIsolation() {
        let args = CLISubscriptionHelpers.codexArguments(framePath: "/tmp/f.jpg", model: "gpt-6-luna")
        #expect(args.contains("--ignore-user-config"))
        #expect(args.contains("--ignore-rules"))
        #expect(args.contains("approval_policy=\"never\""))
        #expect(!args.contains("skip_host_skill_discovery"))
    }

    @Test("Streaming system prompts include wick-tip and 0..1000 ruler guidance within 1500 char budget")
    func streamingPromptWickAndRulerBudget() {
        for mode in [InteractionMode.act, InteractionMode.guide] {
            let prompt = PlannerPrompt.streamingSystemPrompt(interactionMode: mode)
            #expect(prompt.count < 1500)
            #expect(prompt.contains("0..1000 4-edge ruler"))
            #expect(prompt.contains("extreme wick tips"))
        }
    }

    @Test("LiveSpeechRecognizer preserves skydiveFast 0.42s short hold before and after stop()")
    @MainActor
    func liveSpeechRecognizerRetainsSkydiveFast() {
        let recognizer = LiveSpeechRecognizer()
        #expect(abs(recognizer.currentEndpointShortHoldSeconds - 0.42) < 0.0001)
        recognizer.stop()
        #expect(abs(recognizer.currentEndpointShortHoldSeconds - 0.42) < 0.0001)
    }

    @Test("EvalOptions parses --audio-hw flag and AudioHardwareProbeResult round-trips JSON")
    func evalOptionsAndAudioHardwareProbeCodable() throws {
        let parsed = EvalOptions.parse(["--live", "--audio-hw", "--provider", "chatgpt", "--model", "gpt-6-luna", "--json"])
        #expect(parsed.live == true)
        #expect(parsed.audioHardware == true)
        #expect(parsed.provider == .chatgptCLI)
        #expect(parsed.model == "gpt-6-luna")
        #expect(parsed.json == true)

        let probe = AudioRecorder.AudioHardwareProbeResult(
            inputDeviceCount: 2,
            defaultInputName: "MacBook Pro Microphone",
            sampleRate: 48_000,
            channelCount: 1,
            vpioRequested: true,
            vpioActive: true,
            callbacksReceived: 8,
            peakRMS: 0.015,
            durationMs: 362.5,
            errorMessage: nil
        )
        let encoded = try JSONEncoder().encode(probe)
        let decoded = try JSONDecoder().decode(AudioRecorder.AudioHardwareProbeResult.self, from: encoded)
        #expect(decoded == probe)
    }
}
