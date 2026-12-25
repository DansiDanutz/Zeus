import AppKit

/// Synthetic keys go to whichever app is active. Observation looks past Zeus's own window to the app
/// beneath it, so Zeus being active has to be checked separately before typing.
public enum KeyboardFocus {
    static let reactivationTimeoutMs = 600
    static let pollMs = 30

    /// The parts of the desktop the check depends on.
    struct Desktop: Sendable {
        let ownPID: Int32
        let activePID: @Sendable () -> Int32?
        let pidBeneathZeus: @Sendable () -> Int32?
        let activate: @Sendable (Int32) async -> Bool

        static func live(blackoutBundleIDs: [String], incognitoShieldEnabled: Bool) -> Desktop {
            Desktop(
                ownPID: ProcessInfo.processInfo.processIdentifier,
                activePID: { NSWorkspace.shared.frontmostApplication?.processIdentifier },
                pidBeneathZeus: {
                    // The filter blanks protected windows, so Zeus never picks one to type into.
                    AccessibilityInspector.privacyFilteredSnapshot(
                        AccessibilitySnapshot(
                            windowContext: AccessibilityInspector.captureWindowContext(includeFocusedValue: false),
                            elements: []
                        ),
                        blackoutBundleIDs: blackoutBundleIDs,
                        incognitoShieldEnabled: incognitoShieldEnabled
                    ).windowContext.frontmostPID
                },
                activate: { pid in
                    await MainActor.run {
                        // Leave focus alone if the user moved on, or is writing to Zeus right now.
                        guard NSApplication.shared.isActive, !isUserWritingToZeus,
                              let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else { return false }
                        NSApplication.shared.yieldActivation(to: app)
                        return app.activate()
                    }
                }
            )
        }

        @MainActor private static var isUserWritingToZeus: Bool {
            guard let editor = NSApplication.shared.keyWindow?.firstResponder as? NSTextView else { return false }
            return editor.isEditable && !editor.string.isEmpty
        }
    }

    /// Gives focus back to `pid` when Zeus itself is active, or to the app beneath Zeus when `pid`
    /// is unknown. Returns false if the keys would not reach that app.
    public static func ensureKeysReach(
        pid: Int32, blackoutBundleIDs: [String], incognitoShieldEnabled: Bool
    ) async -> Bool {
        await ensureKeysReach(
            pid: pid,
            desktop: .live(blackoutBundleIDs: blackoutBundleIDs, incognitoShieldEnabled: incognitoShieldEnabled)
        )
    }

    static func ensureKeysReach(pid: Int32, desktop: Desktop) async -> Bool {
        let isKnown = pid > 0 && pid != desktop.ownPID
        let active = desktop.activePID()
        guard active == desktop.ownPID else { return !isKnown || active == pid }
        guard let target = isKnown ? pid : desktop.pidBeneathZeus(), target > 0, target != desktop.ownPID,
              await desktop.activate(target) else { return false }
        for _ in 0..<(reactivationTimeoutMs / pollMs) {
            if desktop.activePID() == target { return true }
            do { try await Task.sleep(for: .milliseconds(pollMs)) } catch { return false }
        }
        return desktop.activePID() == target
    }
}
