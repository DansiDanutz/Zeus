import AVFoundation
import CoreAudio
import Foundation
import Testing
@testable import ZeusVoice

@Suite("The chosen microphone")
struct ChosenMicrophoneTests {
    @Test func echoCancellationKeepsTheMicrophoneInTheSecondElement() {
        #expect(AudioDeviceDiscovery.microphoneElement(voiceProcessing: true) == 1)
        #expect(AudioDeviceDiscovery.microphoneElement(voiceProcessing: false) == 0)
    }

    /// Needs a real second microphone, so it runs only when asked. Nothing is recorded: the engine is never started.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["ZEUS_AUDIO_HARDWARE_TESTS"] == "1"), arguments: [false, true])
    func theChosenMicrophoneIsUsedAndTheSpeakerIsLeftAlone(echoCancellation: Bool) throws {
        let fallback = AudioDeviceDiscovery.defaultInputDeviceUID()
        let chosen = try #require(AudioDeviceDiscovery.inputDevices().first { $0.uid != fallback })
        let engine = AVAudioEngine()
        #expect(AudioDeviceDiscovery.configureVoiceProcessing(enabled: echoCancellation, on: engine))
        let speaker = try device(of: engine, element: 0)

        AudioDeviceDiscovery.applyInputDevice(uid: chosen.uid, to: engine)

        #expect(try device(of: engine, element: 1) == chosen.id)
        if echoCancellation { #expect(try device(of: engine, element: 0) == speaker) }
    }

    private func device(of engine: AVAudioEngine, element: AudioUnitElement) throws -> AudioDeviceID {
        let unit = try #require(engine.inputNode.audioUnit)
        var id: AudioDeviceID = 0
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        #expect(AudioUnitGetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, element, &id, &size) == noErr)
        return id
    }
}
