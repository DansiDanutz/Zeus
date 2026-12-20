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

    /// Non-call background audio helpers / virtual taps that hold CoreAudio input
    /// continuously without representing an active user microphone call.
    public static let ignoredSystemAudioTokens: [String] = [
        "system-audio",
        "audio-spectrum",
        "audiotap",
        "blackhole",
        "soundflower",
        "loopback",
        "backgroundmusic",
        "krisp.audio",
        "coreaudiod",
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
        let lower = trimmed.lowercased()
        if lower == "dev.danslab.zeus" {
            return false
        }
        if ignoredSystemAudioTokens.contains(where: { lower.contains($0) }) {
            return false
        }
        if trimmed.hasPrefix("com.apple.") {
            return activeAppleVoiceBundleIDs.contains(trimmed)
        }
        return true
    }

    /// Returns all bundle identifiers of other processes actively using microphone input.
    public static func activeExternalRecordingBundleIDs(
        ownBundleID: String? = Bundle.main.bundleIdentifier
    ) -> Set<String> {
        var listAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &listAddr, 0, nil, &size) == noErr,
              size > 0 else {
            return []
        }

        let count = Int(size) / MemoryLayout<AudioObjectID>.size
        var processIDs = [AudioObjectID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(system, &listAddr, 0, nil, &size, &processIDs) == noErr else {
            return []
        }

        var result: Set<String> = []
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
                result.insert(bundleID)
            }
        }
        return result
    }

    /// Returns the bundle identifier of another process actively using microphone input, or `nil`.
    public static func activeExternalRecordingBundleID(
        ownBundleID: String? = Bundle.main.bundleIdentifier
    ) -> String? {
        activeExternalRecordingBundleIDs(ownBundleID: ownBundleID).sorted().first
    }
}

/// Tracks external recording apps across successive polls so pre-existing
/// processes do not immediately cancel voice, while any app that releases
/// the microphone and later starts a new call triggers auto-yield.
public struct ExternalMicYieldTracker: Sendable, Equatable {
    public private(set) var baseline: Set<String>

    public init(initialActive: Set<String>) {
        self.baseline = initialActive
    }

    public mutating func poll(currentActive: Set<String>) -> String? {
        baseline.formIntersection(currentActive)
        return currentActive.subtracting(baseline).sorted().first
    }
}
