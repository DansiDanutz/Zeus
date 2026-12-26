import ZeusCore
import ZeusDesktop

/// The window that shows what Zeus's last action did, such as the page it opened. Only the first change after the
/// action is taken for its result: a window that comes later may be one the person opened.
struct AwaitedResult {
    let before: WindowContextSnapshot
    /// A takeover by the person since then leaves open who opened what.
    let takeoverEpoch: UInt64
    /// False when the action cannot open a window, so that a new one must be the person's.
    let mayOpenWindow: Bool
    let sentAt = ContinuousClock.now
    private var windowNumber: UInt32?

    init(before: WindowContextSnapshot, takeoverEpoch: UInt64, mayOpenWindow: Bool = true) {
        self.before = before
        self.takeoverEpoch = takeoverEpoch
        self.mayOpenWindow = mayOpenWindow
    }

    /// In a browser, typing and clicking change a page or open one in the same window. A link can open a window of its
    /// own, but nothing tells that from one the person opens, so it is left open.
    static func mayOpenWindow(_ action: DesktopAction, in bundleID: String) -> Bool {
        guard WebPageControls.isBrowser(bundleID) else { return true }
        switch action {
        case .typeText, .paste, .scroll, .click, .doubleClick, .tripleClick, .rightClick, .drag: return false
        case let .hotkey(keys):
            let chord = Set(keys.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
            return !chord.isSubset(of: ["cmd", "command", "meta", "l", "t", "tab", "return", "enter"])
        default: return true
        }
    }

    mutating func isShown(in context: WindowContextSnapshot, takeoverEpoch: UInt64) -> Bool {
        guard takeoverEpoch == self.takeoverEpoch, context.windowNumber > 0 else { return false }
        if let windowNumber { return windowNumber == context.windowNumber }
        guard mayOpenWindow || context.windowNumber == before.windowNumber else { return false }
        if context.windowNumber != before.windowNumber || context.windowTitle != before.windowTitle {
            windowNumber = context.windowNumber
        }
        return true
    }
}
