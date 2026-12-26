import CoreGraphics
import Foundation
import ZeusCore
import ZeusDesktop

/// Keeps the pages Zeus opens apart from the ones the person already had open: an address typed over the
/// person's tab would take their page away.
struct OwnPages {
    static let newTabDelay = Duration.milliseconds(300)

    /// Browsers that ran before the task, so their front tab is the person's.
    private let personsBrowsers: Set<String>
    /// Windows in which Zeus opened a tab. In any other window the front tab is the person's.
    private var ownTabWindows: Set<UInt32> = []
    /// A page or window was opened, and the next look tells in which window it is.
    private var awaited: AwaitedWindow?
    private var addressFieldChosenIn: String?

    private enum AwaitedWindow {
        /// A link opens in whichever browser the Mac uses for it.
        case inAnyBrowser
        case of(String)

        func isShown(by bundleID: String) -> Bool {
            switch self {
            case .inAnyBrowser: WebPageControls.isBrowser(bundleID)
            case let .of(browser): browser == bundleID
            }
        }
    }

    init(goal: String, runningBrowsers: Set<String>) {
        // "Go to example.com in this tab" asks for exactly that.
        let usesCurrentTab = goal.contains(/\b(?:this|current|same)\s+(?:browser\s+)?(?:tab|page|window|site)\b/.ignoresCase())
        personsBrowsers = usesCurrentTab ? [] : runningBrowsers
    }

    /// True when `text` would replace the page in the person's own tab.
    func needsNewTab(for text: String, in context: WindowContextSnapshot) -> Bool {
        let browser = context.frontmostBundleID
        guard personsBrowsers.contains(browser), awaited?.isShown(by: browser) != true, !ownTabWindows.contains(context.windowNumber) else { return false }
        return addressFieldChosenIn == browser
            || context.focusedElementLabel.contains(/address and search|smart search|address bar|search or enter address/.ignoresCase())
    }

    mutating func noteSent(_ action: DesktopAction, in context: WindowContextSnapshot) {
        let browser = context.frontmostBundleID
        if case .of = awaited, awaited?.isShown(by: browser) == false, KeyboardHome.isWork(action) { awaited = nil }
        switch action {
        case .openURL:
            awaited = .inAnyBrowser
        case let .hotkey(keys):
            let chord = Set(keys.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
                .map { ["command", "meta"].contains($0) ? "cmd" : $0 }
            switch Set(chord) {
            case ["cmd", "l"]: addressFieldChosenIn = browser
            case ["cmd", "t"]: noteNewTab(in: context.windowNumber)
            case ["cmd", "n"], ["cmd", "shift", "n"]:
                if WebPageControls.isBrowser(browser) { awaited = .of(browser) }
                addressFieldChosenIn = nil
            default: addressFieldChosenIn = nil
            }
        case .wait, .inspect, .zoomInspect, .annotate, .say: break
        default: addressFieldChosenIn = nil
        }
    }

    mutating func noteNewTab(in window: UInt32) {
        ownTabWindows.insert(window)
        addressFieldChosenIn = nil
    }

    /// `context` shows what Zeus's last action did.
    mutating func noteResult(_ context: WindowContextSnapshot) {
        guard awaited?.isShown(by: context.frontmostBundleID) == true else { return }
        awaited = nil
        ownTabWindows.insert(context.windowNumber)
    }
}
