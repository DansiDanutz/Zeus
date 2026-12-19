import AppKit
@preconcurrency import ApplicationServices
import AVFoundation
import CoreGraphics
import Foundation
import ZeusCore

public enum PermissionInspector {
    public static func currentStatus() -> PermissionStatus {
        let osVersion = ProcessInfo.processInfo.operatingSystemVersion
        let versionString = "\(osVersion.majorVersion).\(osVersion.minorVersion).\(osVersion.patchVersion)"
        let isMacOS27OrLater = osVersion.majorVersion >= 27

        let screenGranted = CGPreflightScreenCaptureAccess()
        let axGranted = AXIsProcessTrusted()

        let micState: PermissionCheckState
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            micState = .granted
        case .denied, .restricted:
            micState = .denied
        case .notDetermined:
            micState = .notDetermined
        @unknown default:
            micState = .notDetermined
        }

        return PermissionStatus(
            screenRecording: screenGranted ? .granted : .denied,
            accessibility: axGranted ? .granted : .denied,
            microphone: micState,
            fullDiskAccess: fullDiskAccessState(),
            macOSVersion: versionString,
            isMacOS27OrLater: isMacOS27OrLater
        )
    }

    /// Probe Full Disk Access by attempting to read TCC's database, which macOS protects behind
    /// the Full Disk Access TCC service. Returns `.notDetermined` when neither TCC database exists.
    public static func fullDiskAccessState() -> PermissionCheckState {
        let candidates = [
            FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support/com.apple.TCC/TCC.db").path,
            "/Library/Application Support/com.apple.TCC/TCC.db",
        ]
        var sawCandidate = false
        for path in candidates where FileManager.default.fileExists(atPath: path) {
            sawCandidate = true
            if FileManager.default.isReadableFile(atPath: path) {
                return .granted
            }
        }
        return sawCandidate ? .denied : .notDetermined
    }

    @discardableResult
    public static func requestScreenRecordingPrompt() -> Bool {
        CGRequestScreenCaptureAccess()
    }

    @discardableResult
    public static func requestAccessibilityPrompt() -> Bool {
        let key = "AXTrustedCheckOptionPrompt" as CFString
        let options = [key: kCFBooleanTrue] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    public static func requestMicrophonePermission() async -> Bool {
        await AVCaptureDevice.requestAccess(for: .audio)
    }

    public static func openScreenRecordingSettings() {
        openPrivacyURL("x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
    }

    public static func openAccessibilitySettings() {
        openPrivacyURL("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
    }

    public static func openMicrophoneSettings() {
        openPrivacyURL("x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
    }

    public static func openFullDiskAccessSettings() {
        openPrivacyURL("x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")
    }

    private static func openPrivacyURL(_ rawURL: String) {
        guard let url = URL(string: rawURL) else { return }
        DispatchQueue.main.async {
            NSWorkspace.shared.open(url)
        }
    }
}
