import AppKit

/// The app the keys being sent are meant for. Long text takes seconds to type, and an app that comes
/// forward meanwhile would receive the rest of it.
public enum KeyDestination {
    /// Set around a driver call by whoever checked the app; without it, the app in front at the start counts.
    @TaskLocal public static var pid: Int32?

    /// Replaced in tests, which cannot switch the real front app.
    @TaskLocal static var frontPID: @Sendable () -> Int32? = { NSWorkspace.shared.frontmostApplication?.processIdentifier }

    static func current() -> Int32? { pid ?? frontPID() }
}
