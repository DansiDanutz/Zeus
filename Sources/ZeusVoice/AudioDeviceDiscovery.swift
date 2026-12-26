import AVFoundation
import CoreAudio
import Foundation
import os

public struct AudioInputDevice: Identifiable, Codable, Sendable, Equatable, Hashable {
    public let id: UInt32
    public let uid: String
    public let name: String

    public init(id: UInt32, uid: String, name: String) {
        self.id = id
        self.uid = uid
        self.name = name
    }
}

/// Enumerates physical & virtual macOS microphone inputs via CoreAudio without opening an audio unit
/// (modeled after Freefall's `CoreAudioInputs`), plus safe default-device inspection.
public enum AudioDeviceDiscovery {
    public static func inputDevices() -> [AudioInputDevice] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size
        ) == noErr, size > 0 else {
            return []
        }

        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var ids = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size,
            &ids
        ) == noErr else {
            return []
        }

        return ids.compactMap { deviceID in
            guard inputChannelCount(for: deviceID) > 0,
                  let uid = stringProperty(deviceID, selector: kAudioDevicePropertyDeviceUID),
                  let name = stringProperty(deviceID, selector: kAudioObjectPropertyName),
                  !uid.isEmpty else {
                return nil
            }
            return AudioInputDevice(id: deviceID, uid: uid, name: name)
        }
    }

    public static func defaultInputDeviceUID() -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID: AudioDeviceID = 0
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size,
            &deviceID
        ) == noErr, deviceID != kAudioObjectUnknown else {
            return nil
        }
        return stringProperty(deviceID, selector: kAudioDevicePropertyDeviceUID)
    }

    public static func deviceID(forUID uid: String) -> AudioDeviceID? {
        let trimmed = uid.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return inputDevices().first(where: { $0.uid == trimmed })?.id
    }

    /// With echo cancellation the unit holds two devices: the speaker in 0 and the microphone in 1.
    /// Setting 0 then succeeds, but moves the speaker and leaves the default microphone listening.
    static func microphoneElement(voiceProcessing: Bool) -> AudioUnitElement { voiceProcessing ? 1 : 0 }

    /// Call after `configureVoiceProcessing`, which changes where the microphone is held.
    public static func applyInputDevice(uid: String?, to engine: AVAudioEngine) {
        guard let uid = uid?.trimmingCharacters(in: .whitespacesAndNewlines),
              !uid.isEmpty,
              var targetID = deviceID(forUID: uid),
              let audioUnit = engine.inputNode.audioUnit else {
            return
        }
        let status = AudioUnitSetProperty(
            audioUnit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            microphoneElement(voiceProcessing: engine.inputNode.isVoiceProcessingEnabled),
            &targetID,
            UInt32(MemoryLayout<AudioDeviceID>.size)
        )
        if status != noErr {
            Logger(subsystem: "com.danslab.zeus", category: "audio-devices")
                .error("Could not use the chosen microphone (error \(status)); the default one is listening.")
        }
    }

    /// Configures Apple hardware Voice Processing I/O (echo cancellation) on an `AVAudioEngine`
    /// while validating the resulting bus format so invalid configurations never trigger a loop.
    @discardableResult
    public static func configureVoiceProcessing(enabled: Bool, on engine: AVAudioEngine) -> Bool {
        if engine.isRunning {
            engine.stop()
        }
        let inputNode = engine.inputNode
        if inputNode.isVoiceProcessingEnabled != enabled {
            do {
                try inputNode.setVoiceProcessingEnabled(enabled)
            } catch {
                return false
            }
        }
        let fmt = inputNode.outputFormat(forBus: 0)
        if enabled && (fmt.sampleRate <= 0 || fmt.channelCount == 0) {
            try? inputNode.setVoiceProcessingEnabled(false)
            return false
        }
        return inputNode.isVoiceProcessingEnabled == enabled
    }

    private static func inputChannelCount(for deviceID: AudioDeviceID) -> Int {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr,
              size > 0 else {
            return 0
        }
        let raw = UnsafeMutableRawPointer.allocate(
            byteCount: Int(size),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, raw) == noErr else {
            return 0
        }
        let bufferList = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return bufferList.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    private static func stringProperty(
        _ deviceID: AudioDeviceID,
        selector: AudioObjectPropertySelector
    ) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &value) == noErr,
              let retained = value?.takeRetainedValue() else {
            return nil
        }
        return retained as String
    }
}
