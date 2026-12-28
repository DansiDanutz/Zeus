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

    /// Whether the control under the pointer is still the one that was meant. A counter or a clock in its name may go on.
    static func isSameLabel(_ meant: String, _ now: String) -> Bool {
        func plain(_ text: String) -> String { text.lowercased().filter { !$0.isNumber && !$0.isWhitespace && !":.,".contains($0) } }
        return meant == now || !plain(meant).isEmpty && plain(meant) == plain(now)
    }
}
