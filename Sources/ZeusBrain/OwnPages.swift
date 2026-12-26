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
    private var hasOwnTab: Set<String> = []
    private var addressFieldChosenIn: String?

    init(goal: String, runningBrowsers: Set<String>) {
        // "Go to example.com in this tab" asks for exactly that.
        let usesCurrentTab = goal.contains(/\b(?:this|current|same)\s+(?:browser\s+)?(?:tab|page|window|site)\b/.ignoresCase())
        personsBrowsers = usesCurrentTab ? [] : runningBrowsers
    }

    /// True when `text` would replace the page in the person's own tab.
    func needsNewTab(for text: String, in context: WindowContextSnapshot) -> Bool {
        let browser = context.frontmostBundleID
        guard personsBrowsers.contains(browser), !hasOwnTab.contains(browser) else { return false }
        return addressFieldChosenIn == browser
            || context.focusedElementLabel.contains(/address and search|smart search|address bar|search or enter address/.ignoresCase())
    }

    mutating func noteSent(_ action: DesktopAction, in browser: String) {
        switch action {
        case .openURL:
            hasOwnTab.formUnion(personsBrowsers)
        case let .hotkey(keys):
            let chord = Set(keys.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
                .map { ["command", "meta"].contains($0) ? "cmd" : $0 }
            switch Set(chord) {
            case ["cmd", "l"]: addressFieldChosenIn = browser
            case ["cmd", "t"], ["cmd", "n"], ["cmd", "shift", "n"]: noteNewTab(in: browser)
            default: addressFieldChosenIn = nil
            }
        case .wait, .inspect, .zoomInspect, .annotate, .say: break
        default: addressFieldChosenIn = nil
        }
    }

    mutating func noteNewTab(in browser: String) {
        hasOwnTab.insert(browser)
        addressFieldChosenIn = nil
    }
}
