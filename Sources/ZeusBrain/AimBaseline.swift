import CoreGraphics
import Foundation
import ZeusCore

/// Where the screen and the window were when Zeus looked. A place in that picture means nothing once one of them has changed.
struct AimBaseline: Sendable {
    let display: DisplayGeometry?
    let windowNumber: UInt32
    let windowOrigin: CGPoint?
    private static let tolerance = 1.5

    /// Nil when the place still holds.
    func change(display now: DisplayGeometry?, windowFrame: (UInt32) -> CGRect?) -> String? {
        if let display, let now, !Self.isSame(display, now) { return "The screen was rearranged or scaled differently meanwhile." }
        guard let windowOrigin, let origin = windowFrame(windowNumber)?.origin else { return nil }
        return abs(origin.x - windowOrigin.x) > Self.tolerance || abs(origin.y - windowOrigin.y) > Self.tolerance ? "The window was moved meanwhile." : nil
    }

    private static func isSame(_ one: DisplayGeometry, _ other: DisplayGeometry) -> Bool {
        one.displayID == other.displayID && one.logicalOriginX == other.logicalOriginX && one.logicalOriginY == other.logicalOriginY
            && one.logicalWidth == other.logicalWidth && one.logicalHeight == other.logicalHeight && one.backingScaleFactor == other.backingScaleFactor
    }

    /// Whether the control under the pointer is still the one that was meant. A clock in its name may go on, but "Page 2" is not "Page 3".
    static func isSameLabel(_ meant: String, _ now: String) -> Bool {
        meant == now || ClockText.removed(from: meant) == ClockText.removed(from: now) && ClockText.removed(from: meant).contains(where: \.isLetter)
    }
}

/// Times and durations in the names of controls, which change by themselves.
enum ClockText {
    static func removed(from text: String) -> String {
        text.replacing(/(?i)\b\d{1,2}(?::\d{2}){1,2}(?:[.,]\d+)?\b|\b\d+\s*(?:seconds?|secs?|s|minutes?|mins?|m|hours?|hrs?|h)\b/, with: "")
    }
}
