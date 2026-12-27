import ApplicationServices
import Foundation
import ZeusCore

/// The fields, buttons and links of the web page in front. Chromium browsers keep them to themselves until an app
/// asks for them; without them Zeus sees only tabs and the toolbar, and has to guess positions in a picture.
public enum WebPageControls {
    /// Room for a long form beside the browser's own buttons.
    static let pageLimit = 45
    static let toolbarLimit = 12
    private static let outOfViewLimit = 30
    public static let totalLimit = pageLimit + toolbarLimit + outOfViewLimit
    private static let searchLimit = 160

    private static let chromiumBundleIDs: Set<String> = [
        "com.google.Chrome", "com.google.Chrome.canary", "com.brave.Browser", "company.thebrowser.Browser",
        "com.microsoft.edgemac", "com.vivaldi.Vivaldi", "com.operasoftware.Opera", "org.chromium.Chromium",
    ]
    private static let safariBundleIDs: Set<String> = ["com.apple.Safari", "com.apple.SafariTechnologyPreview"]

    public static func isBrowser(_ bundleID: String) -> Bool {
        chromiumBundleIDs.contains(bundleID) || safariBundleIDs.contains(bundleID)
    }

    /// The first answer takes Chrome about two seconds; until then the page has no controls.
    static func wake(pid: Int32, bundleID: String) {
        guard chromiumBundleIDs.contains(bundleID) else { return }
        PageSharing.live.wake(pid)
    }

    public static func beginUse() { PageSharing.live.begin() }

    /// Sharing costs the browser memory, so it ends with the last task that is running.
    public static func endUse() { PageSharing.live.end() }

    /// The page's visible controls, or nothing when the window shows no page or keeps it to itself.
    static func visible(in window: AXUIElement, geometry: DisplayGeometry) -> [UIElementSummary] {
        guard let page = page(in: window), let windowFrame = AccessibilityInspector.copyFrame(window) else { return [] }
        let controls = search(page, for: formKeys + ["AXLinkSearchKey"], visibleOnly: true)
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(60))
        var summaries: [UIElementSummary] = []
        for control in controls {
            guard ContinuousClock.now < deadline else { break }
            guard let frame = AccessibilityInspector.copyFrame(control), isOnScreen(frame, window: windowFrame),
                  let summary = AccessibilityInspector.summary(of: control, id: summaries.count, frame: frame, geometry: geometry)
            else { continue }
            summaries.append(summary)
        }
        return summaries + outOfView(on: page, window: windowFrame, geometry: geometry, seen: summaries)
    }

    private static let formKeys = ["AXControlSearchKey", "AXTextFieldSearchKey", "AXButtonSearchKey", "AXCheckBoxSearchKey"]

    private static func search(_ page: AXUIElement, for keys: [String], visibleOnly: Bool) -> [AXUIElement] {
        let query: [String: Any] = [
            "AXDirection": "AXDirectionNext", "AXImmediateDescendantsOnly": false, "AXVisibleOnly": visibleOnly, "AXResultsLimit": searchLimit,
            "AXSearchKey": keys,
        ]
        var found: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(
            page, "AXUIElementsForSearchPredicate" as CFString, query as CFDictionary, &found) == .success else { return [] }
        return found as? [AXUIElement] ?? []
    }

    // MARK: - The rest of a form

    /// Fewer fields than this are no form that goes on below the window.
    private static let leastFormFields = 3
    static let fieldRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXPopUpButton", "AXDateTimeArea"]
    private static let formRoles = fieldRoles.union(["AXCheckBox", "AXRadioButton", "AXButton"])

    /// The part of a form that is scrolled away. A planner that sees only half of it scrolls back and forth, or sends it half filled.
    private static func outOfView(on page: AXUIElement, window: CGRect, geometry: DisplayGeometry, seen: [UIElementSummary]) -> [UIElementSummary] {
        guard seen.contains(where: { fieldRoles.contains($0.role) }) else { return [] }
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(80))
        var rest: [UIElementSummary] = []
        for control in search(page, for: formKeys, visibleOnly: false) {
            guard ContinuousClock.now < deadline, rest.count < outOfViewLimit else { break }
            guard let frame = AccessibilityInspector.copyFrame(control), frame.width >= 4, frame.height >= 4, !isOnScreen(frame, window: window),
                  let summary = AccessibilityInspector.summary(of: control, id: 0, frame: frame, geometry: geometry), formRoles.contains(summary.role)
            else { continue }
            rest.append(summary.outOfView)
        }
        return keepsRest(rest, seen: seen) ? rest : []
    }

    static func keepsRest(_ rest: [UIElementSummary], seen: [UIElementSummary]) -> Bool {
        (rest + seen).count { fieldRoles.contains($0.role) } >= leastFormFields
    }

    /// Scrolls the page to a control that was listed earlier and says where it is now. Nil when it is gone, is there
    /// more than once, something else covers it, or another window came in front.
    public static func reveal(_ wanted: UIElementSummary, in expected: WindowContextSnapshot) async -> CGPoint? {
        let pid = expected.frontmostPID
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        guard AccessibilityInspector.canInspect(pid: pid), let window = AccessibilityInspector.copyElement(app, attribute: "AXFocusedWindow"),
              let windowFrame = AccessibilityInspector.copyFrame(window), let page = page(in: window),
              isExpected(title: AccessibilityInspector.copyString(window, attribute: "AXTitle") ?? "", frame: windowFrame, expected: expected, expectedFrame: WindowOwner.frame(of: expected.windowNumber)) else { return nil }
        let matches = search(page, for: formKeys + ["AXLinkSearchKey"], visibleOnly: false).filter { control in
            isSameName(AccessibilityInspector.copyString(control, attribute: "AXTitle"), wanted.title)
                && isSameName(AccessibilityInspector.copyString(control, attribute: "AXDescription"), wanted.label)
                && AccessibilityInspector.copyString(control, attribute: "AXRole") == wanted.role
        }
        guard matches.count == 1, let control = matches.first, !(wanted.title + wanted.label).isEmpty else { return nil }
        if let frame = AccessibilityInspector.copyFrame(control), isOnScreen(frame, window: windowFrame), isHit(control, at: frame) {
            return CGPoint(x: frame.midX, y: frame.midY)
        }
        // The person may have paused or stopped Zeus during the search.
        guard !Task.isCancelled, let front = AccessibilityInspector.copyElement(app, attribute: "AXFocusedWindow"), CFEqual(front, window) else { return nil }
        AXUIElementPerformAction(control, "AXScrollToVisible" as CFString)
        for _ in 0..<8 {
            try? await Task.sleep(for: .milliseconds(50))
            if let frame = AccessibilityInspector.copyFrame(control), isOnScreen(frame, window: windowFrame), isHit(control, at: frame) {
                return CGPoint(x: frame.midX, y: frame.midY)
            }
        }
        return nil
    }

    /// The window that was checked before, not another one of the same browser.
    static func isExpected(title: String, frame: CGRect, expected: WindowContextSnapshot, expectedFrame: CGRect?) -> Bool {
        if let expectedFrame {
            // Separate steps: the compiler on GitHub gives up on one long sum.
            let moved: CGFloat = abs(expectedFrame.minX - frame.minX) + abs(expectedFrame.minY - frame.minY)
            let resized: CGFloat = abs(expectedFrame.width - frame.width) + abs(expectedFrame.height - frame.height)
            if moved + resized > 4 { return false }
        }
        guard !title.isEmpty else { return true }
        let now = WindowContextSnapshot(frontmostBundleID: expected.frontmostBundleID, windowTitle: title)
        return SafetyGate.targetIsStable(action: .scroll(target: nil, deltaX: 0, deltaY: 0), expected: expected, current: now)
    }

    /// The list holds only the start of a long name.
    static func isSameName(_ live: String?, _ listed: String) -> Bool {
        String((live ?? "").prefix(AccessibilityInspector.maxNameLength)) == listed
    }

    /// A bar that stays at the edge of the page can cover what was scrolled there.
    private static func isHit(_ control: AXUIElement, at frame: CGRect) -> Bool {
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(frame.midX), Float(frame.midY), &hit) == .success else { return false }
        for _ in 0..<6 {
            guard let element = hit else { return false }
            if CFEqual(element, control) { return true }
            hit = AccessibilityInspector.copyElement(element, attribute: "AXParent")
        }
        return false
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
        let (seen, rest) = (page.filter { $0.isOutOfView != true }, page.filter { $0.isOutOfView == true })
        return firstOnes(seen, limit: pageLimit, last: "AXLink") + rest + firstOnes(fields + others, limit: toolbarLimit, last: "AXRadioButton")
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
