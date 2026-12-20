import CoreAudio
import Foundation

/// Detects when another macOS app (Zoom, FaceTime, Superwhisper, Voice Memos, browser call, etc.)
/// is actively recording from the microphone so Zeus can auto-yield hands-free listening.
/// Reads zero audio samples — only inspects CoreAudio process running-input metadata.
public enum OtherMicMonitor {
    /// Apple system apps that represent real user voice calls or recording sessions.
    public static let activeAppleVoiceBundleIDs: Set<String> = [
        "com.apple.FaceTime",
        "com.apple.avconferenced",
        "com.apple.VoiceMemos",
        "com.apple.QuickTimePlayerX",
        "com.apple.PhotoBooth",
        "com.apple.WebKit.GPU",
    ]

    /// Pure classification helper for deterministic testing.
    public static func isExternalRecordingApp(
        bundleID: String,
        ownBundleID: String? = Bundle.main.bundleIdentifier
    ) -> Bool {
        let trimmed = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if let own = ownBundleID?.trimmingCharacters(in: .whitespacesAndNewlines),
           !own.isEmpty,
           trimmed.caseInsensitiveCompare(own) == .orderedSame {
            return false
        }
        if trimmed.lowercased() == "dev.danslab.zeus" {
            return false
        }
        if trimmed.hasPrefix("com.apple.") {
            return activeAppleVoiceBundleIDs.contains(trimmed)
        }
        return true
    }

    /// Returns the bundle identifier of another process actively using microphone input, or `nil`.
    public static func activeExternalRecordingBundleID(
        ownBundleID: String? = Bundle.main.bundleIdentifier
    ) -> String? {
        var listAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &listAddr, 0, nil, &size) == noErr,
              size > 0 else {
            return nil
        }

        let count = Int(size) / MemoryLayout<AudioObjectID>.size
        var processIDs = [AudioObjectID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(system, &listAddr, 0, nil, &size, &processIDs) == noErr else {
            return nil
        }

        for objectID in processIDs {
            var runningAddr = AudioObjectPropertyAddress(
                mSelector: kAudioProcessPropertyIsRunningInput,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var isRunning: UInt32 = 0
            var runningSize = UInt32(MemoryLayout<UInt32>.size)
            guard AudioObjectGetPropertyData(objectID, &runningAddr, 0, nil, &runningSize, &isRunning) == noErr,
                  isRunning != 0 else {
                continue
            }

            var bundleAddr = AudioObjectPropertyAddress(
                mSelector: kAudioProcessPropertyBundleID,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var cfBundle: Unmanaged<CFString>?
            var bundleSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            guard AudioObjectGetPropertyData(objectID, &bundleAddr, 0, nil, &bundleSize, &cfBundle) == noErr,
                  let bundleID = cfBundle?.takeRetainedValue() as String? else {
                continue
            }
            if isExternalRecordingApp(bundleID: bundleID, ownBundleID: ownBundleID) {
                return bundleID
            }
        }
        return nil
    }
}
