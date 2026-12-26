import ApplicationServices
import Foundation
import Synchronization
import ZeusCore

/// The fields, buttons and links of the web page in front. Chromium browsers keep them to themselves until an app
/// asks for them; without them Zeus sees only tabs and the toolbar, and has to guess positions in a picture.
public enum WebPageControls {
    /// Room for a long form beside the browser's own buttons.
    static let pageLimit = 45
    static let toolbarLimit = 12
    public static let totalLimit = pageLimit + toolbarLimit
    private static let searchLimit = 160

    private static let chromiumBundleIDs: Set<String> = [
        "com.google.Chrome", "com.google.Chrome.canary", "com.brave.Browser", "company.thebrowser.Browser",
        "com.microsoft.edgemac", "com.vivaldi.Vivaldi", "com.operasoftware.Opera", "org.chromium.Chromium",
    ]
    private static let safariBundleIDs: Set<String> = ["com.apple.Safari", "com.apple.SafariTechnologyPreview"]
    private static let sharingAttribute = "AXEnhancedUserInterface"
    /// Browsers that share their page only because Zeus asked.
    private static let sharing = Mutex((users: 0, woken: Set<Int32>()))

    public static func isBrowser(_ bundleID: String) -> Bool {
        chromiumBundleIDs.contains(bundleID) || safariBundleIDs.contains(bundleID)
    }

    /// The first answer takes Chrome about two seconds; until then the page has no controls.
    static func wake(_ app: AXUIElement, pid: Int32, bundleID: String) {
        guard chromiumBundleIDs.contains(bundleID) else { return }
        var current: CFTypeRef?
        AXUIElementCopyAttributeValue(app, sharingAttribute as CFString, &current)
        guard (current as? NSNumber)?.boolValue != true else { return }
        // Chrome reports an error here even when it does what it was asked.
        _ = AXUIElementSetAttributeValue(app, sharingAttribute as CFString, kCFBooleanTrue)
        sharing.withLock { _ = $0.woken.insert(pid) }
    }

    public static func beginUse() { sharing.withLock { $0.users += 1 } }

    /// Sharing costs the browser memory, so it ends with the last task that is running.
    public static func endUse() {
        let pids = sharing.withLock { state -> Set<Int32> in
            state.users = max(0, state.users - 1)
            return state.users == 0 ? state.woken : []
        }
        for pid in pids where rests(pid) { sharing.withLock { _ = $0.woken.remove(pid) } }
    }

    /// False when the browser still shares its page, so that the next task tries again.
    private static func rests(_ pid: Int32) -> Bool {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        _ = AXUIElementSetAttributeValue(app, sharingAttribute as CFString, kCFBooleanFalse)
        var current: CFTypeRef?
        AXUIElementCopyAttributeValue(app, sharingAttribute as CFString, &current)
        return (current as? NSNumber)?.boolValue != true
    }

    /// The page's visible controls, or nothing when the window shows no page or keeps it to itself.
    static func visible(in window: AXUIElement, geometry: DisplayGeometry) -> [UIElementSummary] {
        guard let page = page(in: window), let windowFrame = AccessibilityInspector.copyFrame(window) else { return [] }
        let query: [String: Any] = [
            "AXDirection": "AXDirectionNext", "AXImmediateDescendantsOnly": false, "AXVisibleOnly": true, "AXResultsLimit": searchLimit,
            "AXSearchKey": ["AXControlSearchKey", "AXTextFieldSearchKey", "AXButtonSearchKey", "AXCheckBoxSearchKey", "AXLinkSearchKey"],
        ]
        var found: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(
            page, "AXUIElementsForSearchPredicate" as CFString, query as CFDictionary, &found) == .success,
            let controls = found as? [AXUIElement] else { return [] }
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(60))
        var summaries: [UIElementSummary] = []
        for control in controls {
            guard ContinuousClock.now < deadline else { break }
            guard let frame = AccessibilityInspector.copyFrame(control), isOnScreen(frame, window: windowFrame),
                  let summary = AccessibilityInspector.summary(of: control, id: summaries.count, frame: frame, geometry: geometry)
            else { continue }
            summaries.append(summary)
        }
        return summaries
    }

    /// Parts of a page that are scrolled away have a place, but nothing can be clicked there.
    static func isOnScreen(_ frame: CGRect, window: CGRect) -> Bool {
        frame.width >= 4 && frame.height >= 4 && window.contains(CGPoint(x: frame.midX, y: frame.midY))
    }

    /// Fields and buttons matter more than links, of which a page can have hundreds. Of the browser's own
    /// controls the address field matters most, and a long row of tabs least.
    static func choose(page: [UIElementSummary], toolbar: [UIElementSummary]) -> [UIElementSummary] {
        func firstOnes(_ elements: [UIElementSummary], limit: Int, last role: String) -> [UIElementSummary] {
            Array((elements.filter { $0.role != role } + elements.filter { $0.role == role }).prefix(limit))
        }
        let isSame = { (one: UIElementSummary, other: UIElementSummary) in
            one.role == other.role && one.logicalCenterX == other.logicalCenterX && one.logicalCenterY == other.logicalCenterY
        }
        let own = toolbar.filter { control in !page.contains { isSame($0, control) } }
        let fields = own.filter { $0.role == "AXTextField" }
        let others = own.filter { $0.role != "AXTextField" }
        return firstOnes(page, limit: pageLimit, last: "AXLink") + firstOnes(fields + others, limit: toolbarLimit, last: "AXRadioButton")
    }

    private static func page(in window: AXUIElement) -> AXUIElement? {
        var queue = [window]
        var head = 0
        while head < queue.count, head < 200 {
            let element = queue[head]
            head += 1
            let role = AccessibilityInspector.copyString(element, attribute: "AXRole") ?? ""
            if role == "AXWebArea" { return element }
            guard ["AXWindow", "AXGroup", "AXSplitGroup", "AXTabGroup", "AXScrollArea", "AXUnknown"].contains(role) else { continue }
            queue += AccessibilityInspector.copyElementArray(element, attribute: "AXChildren") ?? []
        }
        return nil
    }
}
