import AppKit
@preconcurrency import ApplicationServices
import Foundation
import Synchronization
import ZeusCore

public struct AccessibilitySnapshot: Sendable {
    public let windowContext: WindowContextSnapshot
    public let elements: [UIElementSummary]

    /// Local-only native evidence, keyed by the final Set-of-Marks ID. Never serialized.
    public let elementIdentities: [Int: AXClickTargetIdentity]

    public init(windowContext: WindowContextSnapshot, elements: [UIElementSummary],
                elementIdentities: [Int: AXClickTargetIdentity] = [:]) {
        self.windowContext = windowContext
        self.elements = elements
        self.elementIdentities = elementIdentities
    }
}

/// Transient hit-test evidence. Labels and titles may be private and must not be logged.
public struct AXClickTargetIdentity: Sendable {
    public let label: String?
    public let role: String?
    public let subrole: String?
    public let pid: pid_t?
    public let windowTitle: String?
    public let timedOut: Bool
    public let elementIdentityHash: Int?
    public let matchesFocusedWindow: Bool
    public let frame: CGRect?
    fileprivate var native: NativeHit?

    public init(label: String? = nil, role: String? = nil, subrole: String? = nil,
                pid: pid_t? = nil, windowTitle: String? = nil, timedOut: Bool = false,
                elementIdentityHash: Int? = nil, matchesFocusedWindow: Bool = false, frame: CGRect? = nil) {
        self.label = label
        self.role = role
        self.subrole = subrole
        self.pid = pid
        self.windowTitle = windowTitle
        self.timedOut = timedOut
        self.elementIdentityHash = elementIdentityHash
        self.matchesFocusedWindow = matchesFocusedWindow
        self.frame = frame
    }

    /// Presses this element itself, without the pointer. False when that is not possible and nothing was sent.
    public func press() -> Bool {
        // Asking Zeus's own windows from here would wait for this very process.
        guard let native, let pid, pid != ProcessInfo.processInfo.processIdentifier else { return false }
        return native.press()
    }

    /// False when the two hits are in different windows.
    public func isInSameWindow(as other: Self) -> Bool {
        if let native, let theirs = other.native { return native.matches(theirs, windowOnly: true) }
        return pid == other.pid && windowTitle == other.windowTitle
    }

    /// True when this hit is `control` itself or something without a function of its own inside it, such as its text.
    /// False when another control lies over it, also one of the same size.
    public func belongs(to control: UIElementSummary) -> Bool {
        guard let frame else { return false }
        let place = CGRect(x: control.frameX, y: control.frameY, width: control.frameWidth, height: control.frameHeight)
        guard place.insetBy(dx: -2, dy: -2).contains(frame) else { return false }
        guard let role, AccessibilityInspector.interactiveRoles.contains(role) else { return true }
        return abs(place.width - frame.width) <= 2 && abs(place.height - frame.height) <= 2
            && AccessibilityInspector.secureAwareRole(role: role, subrole: subrole ?? "") == control.role
            && hasName(of: control)
    }

    private func hasName(of control: UIElementSummary) -> Bool {
        let name = control.title.isEmpty ? control.label : control.title
        // A summary keeps only the start of a long name. Role and place have to match as well.
        let isCut = name.count == AccessibilityInspector.maxNameLength
        let start = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let label, isCut ? label.hasPrefix(start) : label == start { return true }
        // Switches and fields can be named by a text beside them, which a hit does not know.
        return control.title.isEmpty && (RowLabel.roles.contains(control.role) || control.role.hasPrefix("AXText"))
    }

    /// The hash is a prefilter. Live hits also require equality of both AX objects.
    public func isSameControl(as other: Self) -> Bool {
        guard !timedOut, !other.timedOut, matchesFocusedWindow, other.matchesFocusedWindow,
              let elementIdentityHash, elementIdentityHash == other.elementIdentityHash,
              let pid, pid > 0, pid == other.pid, let windowTitle, !windowTitle.isEmpty,
              windowTitle == other.windowTitle, let role, role == other.role,
              subrole == other.subrole else { return false }
        switch (native, other.native) {
        case let (lhs?, rhs?): return lhs.matches(rhs)
        case (nil, nil): return true // Explicitly injected identities.
        default: return false
        }
    }

    /// The same live control in the same focused window. Unlike `isSameControl` it also works in windows without a title.
    public func isSameElement(as other: Self) -> Bool {
        guard !timedOut, !other.timedOut, matchesFocusedWindow, other.matchesFocusedWindow,
              let elementIdentityHash, elementIdentityHash == other.elementIdentityHash, let pid, pid == other.pid else { return false }
        switch (native, other.native) {
        case let (lhs?, rhs?): return lhs.matches(rhs)
        case (nil, nil): return true // Explicitly injected identities.
        default: return false
        }
    }

    /// Keep non-Sendable AX references isolated and transient across the input lock.
    fileprivate final class NativeHit: Sendable {
        private let handles: Mutex<(element: AXUIElement, window: AXUIElement)>

        init(_ pair: sending (AXUIElement, AXUIElement)) { handles = Mutex(pair) }

        func press() -> Bool {
            handles.withLock { hit in
                guard AccessibilityInspector.supportsPressAction(hit.element) else { return false }
                let result = AXUIElementPerformAction(hit.element, kAXPressAction as CFString)
                // No answer in time, as when a dialog opens: it was sent, and a second press could undo it.
                return result == .success || result == .cannotComplete
            }
        }

        func matches(element: AXUIElement, window: AXUIElement) -> Bool {
            handles.withLock { CFEqual($0.element, element) && CFEqual($0.window, window) }
        }

        func matches(_ other: NativeHit, windowOnly: Bool = false) -> Bool {
            if self === other { return true }
            // Always acquire the two locks in the same order.
            if ObjectIdentifier(self) > ObjectIdentifier(other) { return other.matches(self, windowOnly: windowOnly) }
            return handles.withLock { a in
                other.handles.withLock { b in
                    (windowOnly || CFEqual(a.element, b.element)) && CFEqual(a.window, b.window)
                }
            }
        }
    }
}

/// The event that Calendar shows for editing.
public struct CalendarEventBox: Sendable, Equatable {
    public let title: String
    public let calendar: String

    public init(title: String, calendar: String) {
        self.title = title
        self.calendar = calendar
    }
}

public enum AccessibilityInspector {
    /// The screenshot blacklist must also govern Accessibility context. Otherwise
    /// a blacked-out app's window title or control text can still travel to the
    /// model as text even though its pixels never left ScreenCaptureKit.
    public static func privacyFilteredSnapshot(
        _ snapshot: AccessibilitySnapshot,
        blackoutBundleIDs: [String],
        incognitoShieldEnabled: Bool = true
    ) -> AccessibilitySnapshot {
        let bundleID = snapshot.windowContext.frontmostBundleID
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let windowTitle = snapshot.windowContext.windowTitle
        let appName = snapshot.windowContext.frontmostAppName

        // Vaults stay blocked even if the optional browser Incognito shield is turned off.
        if SafetyGate.isVaultWindow(windowTitle: windowTitle, appName: appName, bundleID: bundleID) {
            return AccessibilitySnapshot(windowContext: WindowContextSnapshot(), elements: [])
        }
        if incognitoShieldEnabled,
           SafetyGate.isPrivateBrowserWindow(windowTitle: windowTitle, bundleID: bundleID) {
            return AccessibilitySnapshot(windowContext: WindowContextSnapshot(), elements: [])
        }
        guard !bundleID.isEmpty else { return snapshot }
        let blocked = Set(blackoutBundleIDs.map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        })
        let ownBundleID = Bundle.main.bundleIdentifier?.lowercased()
        if blocked.contains(bundleID)
            || bundleID == zeusBundleIdentifier.lowercased()
            || (ownBundleID?.isEmpty == false && bundleID == ownBundleID) {
            return AccessibilitySnapshot(windowContext: WindowContextSnapshot(), elements: [])
        }
        return snapshot
    }

    fileprivate static let interactiveRoles: Set<String> = [
        "AXButton", "AXLink", "AXTextField", "AXSecureTextField", "AXTextArea",
        "AXMenuItem", "AXMenuBarItem", "AXCheckBox", "AXRadioButton", "AXTabButton",
        "AXPopUpButton", "AXComboBox", "AXSlider", "AXSwitch", "AXDisclosureTriangle",
        RowLabel.dateRole,
    ]

    private static let pressableRoles: Set<String> = [
        "AXButton", "AXRadioButton", "AXCheckBox", "AXMenuItem", "AXPopUpButton", "AXLink",
    ]

    private static let excludedChromeSubroles: Set<String> = [
        "AXCloseButton", "AXMinimizeButton", "AXZoomButton",
        "AXFullScreenButton", "AXToolbarButton",
    ]

    /// Attempts a cursor-free Accessibility `AXPress` at a logical screen coordinate
    /// (walking up to 3 parent levels to find the pressable control), returning `true` only if pressed.
    public static func performBackgroundPress(
        atLogicalPoint point: CGPoint,
        preferredLabel: String? = nil
    ) -> Bool {
        OwnWindowAccessibility.serve(at: point) { press(at: point, preferredLabel: preferredLabel) }
    }

    private static func press(at point: CGPoint, preferredLabel: String?) -> Bool {
        guard AXIsProcessTrusted() else { return false }
        let systemWide = AXUIElementCreateSystemWide()
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(systemWide, Float(point.x), Float(point.y), &hit) == .success,
              var current = hit else {
            return false
        }

        var candidates: [AXUIElement] = []
        for _ in 0..<4 {
            candidates.append(current)
            guard let parent = copyElement(current, attribute: kAXParentAttribute as String) else {
                break
            }
            current = parent
        }

        let normalizedPref = preferredLabel?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        // Prefer a pressable ancestor/element whose label matches `preferredLabel` if provided.
        if let normalizedPref, !normalizedPref.isEmpty {
            for candidate in candidates where supportsPressAction(candidate) {
                let title = (copyString(candidate, attribute: "AXTitle") ?? "").lowercased()
                let label = (copyString(candidate, attribute: "AXDescription") ?? "").lowercased()
                if title.contains(normalizedPref) || label.contains(normalizedPref) {
                    if AXUIElementPerformAction(candidate, kAXPressAction as CFString) == .success {
                        return true
                    }
                }
            }
        }

        // Otherwise press the first standard interactive control that supports AXPress.
        for candidate in candidates {
            let role = copyString(candidate, attribute: "AXRole") ?? ""
            if pressableRoles.contains(role) && supportsPressAction(candidate) {
                if AXUIElementPerformAction(candidate, kAXPressAction as CFString) == .success {
                    return true
                }
            }
        }

        // Last resort: any hit/parent supporting AXPress explicitly.
        for candidate in candidates where supportsPressAction(candidate) {
            if AXUIElementPerformAction(candidate, kAXPressAction as CFString) == .success {
                return true
            }
        }

        return false
    }

    /// Performs an O(1) accessibility hit-test at `logicalPoint` (walking up to 2 parents) to
    /// detect native macOS window Close chrome (`AXCloseButton`) before clicking.
    public static func closeButtonSubroleAt(logicalPoint: CGPoint) -> String? {
        OwnWindowAccessibility.serve(at: logicalPoint) { closeButtonSubrole(at: logicalPoint) }
    }

    private static func closeButtonSubrole(at logicalPoint: CGPoint) -> String? {
        guard AXIsProcessTrusted() else { return nil }
        let systemWide = AXUIElementCreateSystemWide()
        var hitRef: AXUIElement?
        guard AXUIElementCopyElementAtPosition(
            systemWide,
            Float(logicalPoint.x),
            Float(logicalPoint.y),
            &hitRef
        ) == .success, let hit = hitRef else {
            return nil
        }
        var current: AXUIElement? = hit
        for _ in 0..<2 {
            guard let node = current else { break }
            if copyString(node, attribute: kAXSubroleAttribute as String) == "AXCloseButton" {
                return "AXCloseButton"
            }
            current = copyElement(node, attribute: kAXParentAttribute as String)
        }
        return nil
    }

    /// Returns the nearest non-empty control label at the final logical click point.
    /// Secure-field values are never read.
    public static func actionLabelAt(logicalPoint: CGPoint) -> String? {
        OwnWindowAccessibility.serve(at: logicalPoint) {
            askAgain(while: { $0 == SafetyGate.unavailableControlLabel }) {
                let hit = actionHit(at: logicalPoint)
                if hit.timedOut { return SafetyGate.unavailableControlLabel }
                return hit.element.flatMap(actionLabel)
            }
        }
    }

    /// An app that is busy for a moment misses the 250 ms limit once; that alone must not end a task.
    /// For questions only, never for actions. The last answer stands, so a silent app still blocks the click.
    static func askAgain<Answer>(attempts: Int = 3, while isMissing: (Answer) -> Bool, _ ask: () -> Answer) -> Answer {
        for _ in 1..<max(attempts, 1) {
            let answer = ask()
            if !isMissing(answer) { return answer }
        }
        return ask()
    }

    /// Read the label and identity for a candidate Mail field from the same
    /// element, without consulting AXValue or doing another point lookup.
    public static func clickTargetIdentity(at point: CGPoint) -> AXClickTargetIdentity {
        clickTargetIdentity(at: point, attempts: 3)
    }

    private static func clickTargetIdentity(at point: CGPoint, attempts: Int) -> AXClickTargetIdentity {
        OwnWindowAccessibility.serve(at: point) {
            askAgain(attempts: attempts, while: \.timedOut) { targetIdentity(at: point) }
        }
    }

    private static func targetIdentity(at point: CGPoint) -> AXClickTargetIdentity {
        let hit = actionHit(at: point)
        guard let element = hit.element else { return AXClickTargetIdentity(timedOut: hit.timedOut) }
        let label = actionLabel(element)
        let role = copyStringResult(element, attribute: kAXRoleAttribute as String)
        let subrole = copyStringResult(element, attribute: kAXSubroleAttribute as String)
        var pid: pid_t = 0
        let pidStatus = AXUIElementGetPid(element, &pid)
        let window = copyElementResult(element, attribute: kAXWindowAttribute as String)
        let timedOut = label == SafetyGate.unavailableControlLabel
            || [role.status, subrole.status, pidStatus, window.status].contains(.cannotComplete)
        guard !timedOut, pidStatus == .success, pid > 0, let hitWindow = window.value,
              [.success, .attributeUnsupported, .noValue].contains(subrole.status) else {
            return AXClickTargetIdentity(label: label, timedOut: timedOut)
        }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        let focused = copyElementResult(app, attribute: kAXFocusedWindowAttribute as String)
        guard let focusedWindow = focused.value, CFEqual(hitWindow, focusedWindow) else {
            return AXClickTargetIdentity(label: label, timedOut: focused.status == .cannotComplete)
        }
        AXUIElementSetMessagingTimeout(hitWindow, 0.25)
        let title = copyStringResult(hitWindow, attribute: kAXTitleAttribute as String)
        var identity = AXClickTargetIdentity(
            label: label, role: role.value, subrole: subrole.value, pid: pid,
            windowTitle: title.value, timedOut: title.status == .cannotComplete,
            elementIdentityHash: Int(bitPattern: CFHash(element)), matchesFocusedWindow: true, frame: copyFrame(element)
        )
        identity.native = AXClickTargetIdentity.NativeHit((element, hitWindow))
        return identity
    }

    private static func actionHit(at point: CGPoint) -> (element: AXUIElement?, timedOut: Bool) {
        guard AXIsProcessTrusted() else { return (nil, false) }
        let systemWide = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWide, 0.25)
        var element: AXUIElement?
        let status = AXUIElementCopyElementAtPosition(systemWide, Float(point.x), Float(point.y), &element)
        return (status == .success ? element : nil, status == .cannotComplete)
    }

    private static func actionLabel(_ element: AXUIElement) -> String? {
        var current = element
        for _ in 0..<4 {
            AXUIElementSetMessagingTimeout(current, 0.25)
            for attribute in [kAXTitleAttribute, kAXDescriptionAttribute] {
                let result = copyStringResult(current, attribute: attribute as String)
                if result.status == .cannotComplete { return SafetyGate.unavailableControlLabel }
                if let label = result.value?
                    .trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty {
                    return label
                }
            }
            // AXValue can contain document text or a password. It is not a control label.
            let parentResult = copyElementResult(current, attribute: kAXParentAttribute as String)
            if parentResult.status == .cannotComplete { return SafetyGate.unavailableControlLabel }
            guard let parent = parentResult.value else { break }
            current = parent
        }
        return nil
    }

    /// Sets text into the currently focused non-secure Accessibility text field without synthesizing
    /// global keyboard events (`kAXSelectedTextAttribute` / `kAXValueAttribute`). Returns `true` only
    /// when `submit == false` and the focused AX element accepted the write cleanly. `expectedPID` is the
    /// app the caller checked; another one in front by now must not receive the text.
    public static func performBackgroundType(_ text: String, submit: Bool, expectedPID: Int32) -> Bool {
        // With Spotlight open, whoever opened it, the app beneath is still in front but has no focus.
        func isFree() -> Bool { KeyDestination.frontPID() == expectedPID && SpotlightPanel.isClosed() }
        guard !submit, !text.isEmpty, expectedPID > 0,
              isFree(), canInspect(pid: expectedPID) else { return false }
        let pid = expectedPID
        // Asking that app directly, not the whole system, so Zeus coming forward now is never the target.
        let target = AXUIElementCreateApplication(pid)
        var focusedRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(target, kAXFocusedUIElementAttribute as CFString, &focusedRef) == .success,
              let focusedRaw = focusedRef,
              CFGetTypeID(focusedRaw) == AXUIElementGetTypeID() else {
            return false
        }
        let focused = unsafeDowncast(focusedRaw, to: AXUIElement.self)
        let role = copyString(focused, attribute: kAXRoleAttribute as String) ?? ""
        let subrole = copyString(focused, attribute: kAXSubroleAttribute as String) ?? ""
        guard secureAwareRole(role: role, subrole: subrole) != secureTextFieldRole,
              role == "AXTextField" || role == "AXTextArea" || role == "AXSearchField" || role == "AXComboBox" else {
            return false
        }
        // Asking the app can take a while; the person may have moved on meanwhile.
        guard isFree() else { return false }
        // Fail closed if the existing control or a secure field must not receive unprompted AX writes.
        var settableSelected = DarwinBoolean(false)
        if AXUIElementIsAttributeSettable(focused, kAXSelectedTextAttribute as CFString, &settableSelected) == .success,
           settableSelected.boolValue,
           AXUIElementSetAttributeValue(focused, kAXSelectedTextAttribute as CFString, text as CFString) == .success {
            return true
        }
        var settableValue = DarwinBoolean(false)
        if AXUIElementIsAttributeSettable(focused, kAXValueAttribute as CFString, &settableValue) == .success,
           settableValue.boolValue,
           AXUIElementSetAttributeValue(focused, kAXValueAttribute as CFString, text as CFString) == .success {
            return true
        }
        return false
    }

    fileprivate static func supportsPressAction(_ element: AXUIElement) -> Bool {
        var namesRef: CFArray?
        guard AXUIElementCopyActionNames(element, &namesRef) == .success,
              let names = namesRef as? [String] else {
            return false
        }
        return names.contains(kAXPressAction as String)
    }

    static let secureTextFieldRole = "AXSecureTextField"

    /// macOS reports a password field as role `AXTextField` with *subrole* `AXSecureTextField`
    /// (`kAXSecureTextFieldSubrole`); the role alone never says "secure". Every consumer of a
    /// snapshot checks the role, so a secure subrole is promoted to the role here, once.
    static func secureAwareRole(role: String, subrole: String) -> String {
        role == secureTextFieldRole || subrole == secureTextFieldRole ? secureTextFieldRole : role
    }

    static func secureAwareRole(role: String, subrole: String, readTimedOut: Bool) -> String {
        readTimedOut ? secureTextFieldRole : secureAwareRole(role: role, subrole: subrole)
    }

    /// Quartz lists onscreen windows front to back. Preserve that order for equal scores.
    public static func resolveWindowNumber(
        ownerPID: Int32, windowTitle: String, windowBounds: CGRect?, windowInfoList: [[String: Any]]
    ) -> UInt32 {
        var best: (number: UInt32, exactTitle: Bool, distance: CGFloat)?
        for info in windowInfoList {
            guard (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == ownerPID,
                  (info[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                  let number = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value, number > 0 else { continue }

            let exactTitle = !windowTitle.isEmpty && info[kCGWindowName as String] as? String == windowTitle
            var distance = CGFloat.infinity
            if let target = windowBounds,
               let dict = info[kCGWindowBounds as String] as? [String: Any],
               let rect = CGRect(dictionaryRepresentation: dict as CFDictionary) {
                distance = abs(rect.minX - target.minX) + abs(rect.minY - target.minY)
                    + abs(rect.width - target.width) + abs(rect.height - target.height)
            }
            guard windowTitle.isEmpty || exactTitle || distance.isFinite else { continue }
            if let best {
                let improves = exactTitle == best.exactTitle ? distance < best.distance : exactTitle
                guard improves else { continue }
            }
            best = (number, exactTitle, distance)
        }
        return best?.number ?? 0
    }

    private static func liveWindowNumber(ownerPID: Int32, window: AXUIElement?, title: String) -> UInt32 {
        guard let rows = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID
        ) as? [[String: Any]] else { return 0 }
        return resolveWindowNumber(ownerPID: ownerPID, windowTitle: title,
                                   windowBounds: window.flatMap(copyFrame), windowInfoList: rows)
    }

    /// Builds the focused-field context. `focusedValue` is only called for a field that is not
    /// secure, so the contents of a password field are never read, let alone forwarded.
    static func windowContext(
        appName: String,
        bundleID: String,
        windowTitle: String,
        focusedRole: String,
        focusedSubrole: String,
        focusedElementLabel: String = "",
        frontmostPID: Int32 = 0,
        windowNumber: UInt32 = 0,
        focusedValue: () -> String?
    ) -> WindowContextSnapshot {
        let role = secureAwareRole(role: focusedRole, subrole: focusedSubrole)
        let isSecure = role == secureTextFieldRole
        var preview = ""
        if !isSecure, let raw = focusedValue() {
            let maxPreviewChars = (role == "AXTextArea") ? 3000 : 180
            // Skip Terminal's blank rows before bounding the work on scrollback.
            var end = raw.endIndex
            while end > raw.startIndex {
                let previous = raw.index(before: end)
                guard raw[previous].isWhitespace else { break }
                end = previous
            }
            let start = raw.index(end, offsetBy: -2 * maxPreviewChars, limitedBy: raw.startIndex) ?? raw.startIndex
            let normalized = String(raw[start..<end])
                // The sign itself must not pass for a line break.
                .replacingOccurrences(of: "↵", with: "⏎")
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
                .replacingOccurrences(of: "\n", with: WindowContextSnapshot.previewLineBreak)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let sanitized = SelfLearningStore.redactSecrets(normalized)
            preview = start > raw.startIndex || sanitized.count > maxPreviewChars
                ? "…" + String(sanitized.suffix(maxPreviewChars)) : sanitized
        }
        return WindowContextSnapshot(
            frontmostAppName: appName,
            frontmostBundleID: bundleID,
            windowTitle: windowTitle,
            focusedRole: role,
            isSecureTextFieldFocused: isSecure,
            focusedValuePreview: preview,
            focusedElementLabel: isSecure ? "" : focusedElementLabel,
            frontmostPID: frontmostPID,
            windowNumber: windowNumber
        )
    }

    private static func focusedElementLabel(from element: AXUIElement) -> String {
        let parts = ["AXDescription", "AXTitle", "AXRoleDescription", "AXIdentifier"]
            .compactMap { copyString(element, attribute: $0)?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !parts.isEmpty else { return "" }
        let joined = parts.joined(separator: " ")
        return joined.count > 180 ? String(joined.prefix(180)) : joined
    }

    /// Most windows have fewer controls than this.
    public static let defaultMaxElements = 60
    /// Apps answer slowly when first asked: in 20 ms System Settings gave none of its 31 controls, and Mail 5 of 41.
    public static let defaultTimeLimit = Duration.milliseconds(250)

    /// `sharesWebPages` lets a browser hand over the controls of its page; see `WebPageControls.endUse`.
    public static func captureSnapshot(
        geometry: DisplayGeometry,
        maxElements: Int = defaultMaxElements,
        sharesWebPages: Bool = false,
        timeLimit: Duration = defaultTimeLimit
    ) -> AccessibilitySnapshot {
        guard let targetApp = resolveTargetApplication() else {
            return AccessibilitySnapshot(windowContext: WindowContextSnapshot(), elements: [])
        }

        let appName = targetApp.localizedName ?? ""
        let bundleID = targetApp.bundleIdentifier ?? ""

        guard canInspect(pid: targetApp.processIdentifier) else {
            return AccessibilitySnapshot(
                windowContext: WindowContextSnapshot(
                    frontmostAppName: appName,
                    frontmostBundleID: bundleID,
                    frontmostPID: targetApp.processIdentifier
                ),
                elements: []
            )
        }

        let appElement = AXUIElementCreateApplication(targetApp.processIdentifier)
        AXUIElementSetMessagingTimeout(appElement, 0.25)
        // Prompt Chromium/Electron apps (T3 Code, VS Code, Chrome, Slack) to expose DOM accessibility nodes.
        _ = AXUIElementSetAttributeValue(appElement, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        let actualFocus = copyElement(appElement, attribute: "AXFocusedWindow")
        let focusedWindow = actualFocus ?? copyElement(appElement, attribute: "AXMainWindow")
            ?? copyElementArray(appElement, attribute: "AXWindows")?.first
        let windowTitle = focusedWindow.flatMap { copyString($0, attribute: "AXTitle") } ?? ""
        let focusedResult = copyElementResult(appElement, attribute: "AXFocusedUIElement")
        let focusedUI = focusedResult.value
        let focusedSecurity = focusedResult.status == .cannotComplete
            ? (secureTextFieldRole, "")
            : focusedUI.map(focusedRoleForSafety) ?? ("", "")
        let elementLabel = focusedResult.status == .cannotComplete
            ? ""
            : focusedUI.map(focusedElementLabel(from:)) ?? ""
        let context = windowContext(
            appName: appName,
            bundleID: bundleID,
            windowTitle: windowTitle,
            focusedRole: focusedSecurity.0,
            focusedSubrole: focusedSecurity.1,
            focusedElementLabel: elementLabel,
            frontmostPID: targetApp.processIdentifier,
            windowNumber: liveWindowNumber(ownerPID: targetApp.processIdentifier, window: focusedWindow, title: windowTitle),
            focusedValue: { focusedUI.flatMap { copyString($0, attribute: "AXValue") } }
        )

        let root = focusedWindow ?? appElement
        let page: [UIElementSummary]
        if maxElements > 0, WebPageControls.isBrowser(bundleID), let focusedWindow {
            if sharesWebPages { WebPageControls.wake(pid: targetApp.processIdentifier, bundleID: bundleID) }
            page = WebPageControls.visible(in: focusedWindow, geometry: geometry)
        } else {
            page = []
        }
        let collected = traverseInteractiveElements(
            root: root, geometry: geometry, maxElements: maxElements, timeLimit: timeLimit,
            mailWindow: bundleID == "com.apple.mail" ? actualFocus : nil
        )
        guard page.isEmpty else {
            let chosen = WebPageControls.choose(page: page, toolbar: collected.elements)
            return AccessibilitySnapshot(windowContext: context, elements: indexElements(readingOrder(chosen, rowTolerance: 8)))
        }

        return AccessibilitySnapshot(windowContext: context, elements: collected.elements,
                                     elementIdentities: collected.identities)
    }

    /// Lightweight window context (frontmost app, focused role, secure-field
    /// flag) for callers that only need SafetyGate classification, such as the
    /// Remote Desktop input driver. Avoids traversing the AX element tree.
    public static func captureWindowContext(
        includeFocusedValue: Bool = false,
        shortCircuitIfBundleDiffersFrom previousBundleID: String? = nil
    ) -> WindowContextSnapshot {
        guard let targetApp = resolveTargetApplication() else {
            return WindowContextSnapshot()
        }
        let appName = targetApp.localizedName ?? ""
        let bundleID = targetApp.bundleIdentifier ?? ""
        if let prev = previousBundleID, !prev.isEmpty, !bundleID.isEmpty, bundleID != prev {
            return WindowContextSnapshot(
                frontmostAppName: appName,
                frontmostBundleID: bundleID,
                frontmostPID: targetApp.processIdentifier
            )
        }
        guard canInspect(pid: targetApp.processIdentifier) else {
            return WindowContextSnapshot(
                frontmostAppName: appName,
                frontmostBundleID: bundleID,
                frontmostPID: targetApp.processIdentifier
            )
        }
        let appElement = AXUIElementCreateApplication(targetApp.processIdentifier)
        AXUIElementSetMessagingTimeout(appElement, 0.25)
        let focusedWindow = copyElement(appElement, attribute: "AXFocusedWindow")
        let windowTitle = focusedWindow.flatMap { copyString($0, attribute: "AXTitle") } ?? ""
        let focusedResult = copyElementResult(appElement, attribute: "AXFocusedUIElement")
        let focusedUI = focusedResult.value
        let focusedSecurity = focusedResult.status == .cannotComplete
            ? (secureTextFieldRole, "")
            : focusedUI.map(focusedRoleForSafety) ?? ("", "")
        let elementLabel = focusedResult.status == .cannotComplete
            ? ""
            : focusedUI.map(focusedElementLabel(from:)) ?? ""
        return windowContext(
            appName: appName,
            bundleID: bundleID,
            windowTitle: windowTitle,
            focusedRole: focusedSecurity.0,
            focusedSubrole: focusedSecurity.1,
            focusedElementLabel: elementLabel,
            frontmostPID: targetApp.processIdentifier,
            windowNumber: liveWindowNumber(ownerPID: targetApp.processIdentifier, window: focusedWindow, title: windowTitle),
            focusedValue: { includeFocusedValue ? focusedUI.flatMap { copyString($0, attribute: "AXValue") } : nil }
        )
    }

    /// With no other window open the target falls back to Zeus itself, which must not be inspected
    /// from a background thread and has nothing for a task to act on.
    static func canInspect(pid: Int32, isTrusted: Bool = AXIsProcessTrusted()) -> Bool {
        isTrusted && pid > 0 && pid != ProcessInfo.processInfo.processIdentifier
    }

    private static func resolveTargetApplication() -> NSRunningApplication? {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let front = NSWorkspace.shared.frontmostApplication
        let frontBundle = front?.bundleIdentifier?.lowercased()
        let isFrontZeus = front == nil ||
            front?.processIdentifier == ownPID ||
            frontBundle == zeusBundleIdentifier.lowercased() ||
            frontBundle == Bundle.main.bundleIdentifier?.lowercased()

        if !isFrontZeus {
            return front
        }

        // Zeus's HUD often takes temporary key focus when a user clicks Submit.
        // Fall back to the topmost non-Zeus layer-0 application window underneath.
        guard let windowList = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return front
        }

        for info in windowList {
            let layer = (info[kCGWindowLayer as String] as? Int) ?? -1
            let alpha = (info[kCGWindowAlpha as String] as? Double) ?? 1.0
            let ownerPID = (info[kCGWindowOwnerPID as String] as? pid_t) ?? 0
            guard layer == 0, alpha > 0.05, ownerPID > 0, ownerPID != ownPID else {
                continue
            }
            if let boundsDict = info[kCGWindowBounds as String] as? [String: Any],
               let width = (boundsDict["Width"] as? NSNumber)?.doubleValue,
               let height = (boundsDict["Height"] as? NSNumber)?.doubleValue,
               width < 80 || height < 60 {
                continue
            }
            if let runningApp = NSRunningApplication(processIdentifier: ownerPID) {
                let bID = runningApp.bundleIdentifier?.lowercased()
                if bID != zeusBundleIdentifier.lowercased() && bID != Bundle.main.bundleIdentifier?.lowercased() {
                    return runningApp
                }
            }
        }

        return front
    }

    /// Sorts collected UI elements into deterministic top-to-bottom, left-to-right reading order
    /// (clustering controls aligned on the same horizontal row within `rowTolerance` points)
    /// and assigns 1-based Set-of-Marks `elementID` indices (`1...N`).
    public static func sortAndIndexReadingOrder(
        _ elements: [UIElementSummary],
        rowTolerance: Double = 8.0
    ) -> [UIElementSummary] {
        indexElements(readingOrder(elements, rowTolerance: rowTolerance))
    }

    private static func readingOrder(_ elements: [UIElementSummary], rowTolerance: Double) -> [UIElementSummary] {
        let verticallyOrdered = elements.sorted { lhs, rhs in
            if lhs.logicalCenterY != rhs.logicalCenterY {
                return lhs.logicalCenterY < rhs.logicalCenterY
            }
            if lhs.frameY != rhs.frameY {
                return lhs.frameY < rhs.frameY
            }
            if lhs.frameX != rhs.frameX {
                return lhs.frameX < rhs.frameX
            }
            if lhs.logicalCenterX != rhs.logicalCenterX {
                return lhs.logicalCenterX < rhs.logicalCenterX
            }
            return tieBreakLessThan(lhs, rhs)
        }

        let tolerance = max(0.0, rowTolerance)
        var rows: [[UIElementSummary]] = []
        var currentRow: [UIElementSummary] = []
        var rowAnchorY = 0.0

        for element in verticallyOrdered {
            if currentRow.isEmpty {
                currentRow = [element]
                rowAnchorY = element.logicalCenterY
            } else if abs(element.logicalCenterY - rowAnchorY) <= tolerance {
                currentRow.append(element)
            } else {
                rows.append(currentRow)
                currentRow = [element]
                rowAnchorY = element.logicalCenterY
            }
        }
        if !currentRow.isEmpty {
            rows.append(currentRow)
        }

        return rows.flatMap { row in
            row.sorted { lhs, rhs in
                if lhs.frameX != rhs.frameX {
                    return lhs.frameX < rhs.frameX
                }
                if lhs.logicalCenterX != rhs.logicalCenterX {
                    return lhs.logicalCenterX < rhs.logicalCenterX
                }
                if lhs.frameY != rhs.frameY {
                    return lhs.frameY < rhs.frameY
                }
                if lhs.logicalCenterY != rhs.logicalCenterY {
                    return lhs.logicalCenterY < rhs.logicalCenterY
                }
                return tieBreakLessThan(lhs, rhs)
            }
        }
    }

    private static func indexElements(_ ordered: [UIElementSummary]) -> [UIElementSummary] {
        ordered.enumerated().map { index, el in
            UIElementSummary(
                elementID: index + 1,
                role: el.role,
                title: el.title,
                label: el.label,
                value: el.value,
                frameX: el.frameX,
                frameY: el.frameY,
                frameWidth: el.frameWidth,
                frameHeight: el.frameHeight,
                normalizedCenterX: el.normalizedCenterX,
                normalizedCenterY: el.normalizedCenterY,
                isOutOfView: el.isOutOfView
            )
        }
    }

    private static func tieBreakLessThan(_ lhs: UIElementSummary, _ rhs: UIElementSummary) -> Bool {
        if lhs.frameWidth != rhs.frameWidth { return lhs.frameWidth < rhs.frameWidth }
        if lhs.frameHeight != rhs.frameHeight { return lhs.frameHeight < rhs.frameHeight }
        if lhs.role != rhs.role { return lhs.role < rhs.role }
        if lhs.title != rhs.title { return lhs.title < rhs.title }
        if lhs.label != rhs.label { return lhs.label < rhs.label }
        return lhs.value < rhs.value
    }

    public static func resolveElementID(_ id: Int, in elements: [UIElementSummary]) -> UIElementSummary? {
        elements.first { $0.elementID == id }
    }

    public static func resolveSemanticQuery(_ query: String, in elements: [UIElementSummary]) -> UIElementSummary? {
        let lower = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return nil }

        if let exact = elements.first(where: {
            $0.title.lowercased() == lower || $0.label.lowercased() == lower
        }) {
            return exact
        }
        if let contains = elements.first(where: {
            $0.title.lowercased().contains(lower) ||
                $0.label.lowercased().contains(lower) ||
                $0.value.lowercased().contains(lower)
        }) {
            return contains
        }
        return nil
    }

    /// The plain text inside one part of an app's front window, in reading order. Meant for small windows such as Calculator's.
    public static func staticTexts(pid: Int32, underIdentifier prefix: String) -> [String] {
        guard canInspect(pid: pid) else { return [] }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(150))
        func children(_ element: AXUIElement, _ attribute: String) -> [AXUIElement] {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return [] }
            return value as? [AXUIElement] ?? []
        }
        func texts(_ element: AXUIElement, depth: Int, inside: Bool) -> [String] {
            guard depth < 14, ContinuousClock.now < deadline else { return [] }
            let isInside = inside || copyString(element, attribute: "AXIdentifier")?.hasPrefix(prefix) == true
            let own = isInside && copyString(element, attribute: "AXRole") == "AXStaticText"
                ? [copyString(element, attribute: "AXValue")].compactMap { $0 } : []
            return own + children(element, "AXChildren").flatMap { texts($0, depth: depth + 1, inside: isInside) }
        }
        guard let window = copyElement(app, attribute: "AXFocusedWindow") else { return [] }
        return texts(window, depth: 0, inside: false)
    }

    private static let mailFieldNames = [
        "Mail.toField": "To", "Mail.ccField": "Cc", "Mail.bccField": "Bcc", "Mail.subjectField": "Subject",
    ]

    /// Whether the window in front is one for writing a message, also when its fields cannot be read. Nil when Mail does not answer.
    public static func isMailComposeWindow(pid: Int32) -> Bool? {
        guard canInspect(pid: pid) else { return false }
        let app = AXUIElementCreateApplication(pid)
        let (window, status) = copyElementResult(app, attribute: "AXFocusedWindow")
        guard let window else { return status == .noValue ? false : nil }
        guard let parts = copyElementArray(window, attribute: "AXChildren") else { return nil }
        return parts.contains { copyString($0, attribute: "AXIdentifier").map { mailFieldNames[$0] != nil } ?? false }
    }

    /// The header of the Mail draft in front, or nil when no compose window is.
    public static func mailDraftFields(pid: Int32) -> MailDraftFields? {
        guard canInspect(pid: pid) else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        guard let window = copyElement(app, attribute: "AXFocusedWindow") else { return nil }
        var fields: [String: AXUIElement] = [:]
        for element in copyElementArray(window, attribute: "AXChildren") ?? [] {
            guard let name = copyString(element, attribute: "AXIdentifier").flatMap({ mailFieldNames[$0] }) else { continue }
            fields[name] = element
        }
        guard let to = fields["To"] else { return nil }
        // Nil when Mail did not answer in time: that does not mean the field is empty.
        func text(_ element: AXUIElement) -> String? {
            let (value, status) = copyStringResult(element, attribute: "AXValue")
            return status == .success || status == .noValue ? value ?? "" : nil
        }
        // Each finished recipient is a field of its own; the outer text holds only a placeholder for it.
        func recipients(_ field: AXUIElement) -> [String]? {
            var value: CFTypeRef?
            let status = AXUIElementCopyAttributeValue(field, "AXChildren" as CFString, &value)
            guard [.success, .noValue, .attributeUnsupported].contains(status), let typed = text(field) else { return nil }
            let finished = (value as? [AXUIElement] ?? []).map(text)
            guard !finished.contains(nil) else { return nil }
            return (finished.compactMap(\.self) + typed.split { $0 == "\u{FFFC}" || $0 == "," }.map(String.init))
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        }
        guard let toNames = recipients(to), let subject = fields["Subject"].map(text) ?? "" else { return nil }
        guard let ccNames = fields["Cc"].map(recipients) ?? [] else { return nil }
        guard let bccNames = fields["Bcc"].map(recipients) ?? [] else { return nil }
        return MailDraftFields(to: toNames, cc: ccNames, bcc: bccNames, subject: subject, attachments: mailAttachments(in: window))
    }

    /// What is attached to the draft, such as "report.csv, 2 KB". Nil when that cannot be told.
    private static func mailAttachments(in window: AXUIElement) -> [String]? {
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(300))
        var level = [window], body: AXUIElement?
        for _ in 0..<6 where body == nil {
            level = level.flatMap { copyElementArray($0, attribute: "AXChildren") ?? [] }
                .filter { ["AXGroup", "AXScrollArea", "AXWebArea"].contains(copyString($0, attribute: "AXRole") ?? "") }
            body = level.first { copyString($0, attribute: "AXRole") == "AXWebArea" }
        }
        guard let body else { return nil }
        var found: [String] = [], isComplete = true
        /// Nil when Mail did not answer, which does not mean that there is nothing.
        func parts(of element: AXUIElement) -> [AXUIElement]? {
            var value: CFTypeRef?
            let status = AXUIElementCopyAttributeValue(element, "AXChildren" as CFString, &value)
            return [.success, .noValue, .attributeUnsupported].contains(status) ? value as? [AXUIElement] ?? [] : nil
        }
        func look(at element: AXUIElement, depth: Int) {
            guard depth < 12, ContinuousClock.now < deadline else { isComplete = false; return }
            AXUIElementSetMessagingTimeout(element, 0.25)
            switch copyString(element, attribute: "AXRole") {
            case nil: isComplete = false
            case "AXButton":
                guard let name = copyString(element, attribute: "AXDescription") ?? copyString(element, attribute: "AXTitle") else { isComplete = false; return }
                found.append(name)
            case "AXImage":
                // A picture is shown itself, and not always with its name.
                let name = copyString(element, attribute: "AXDescription") ?? ""
                if name.contains(".") { found.append(name) } else { isComplete = false }
            case "AXStaticText": break
            default:
                guard let parts = parts(of: element) else { isComplete = false; return }
                parts.forEach { look(at: $0, depth: depth + 1) }
            }
        }
        look(at: body, depth: 0)
        return isComplete ? found : nil
    }

    /// Whether the window in front shows a file the person already has. TextEdit keeps an unnamed document in a folder of its own.
    public static func showsAFile(pid: pid_t) -> Bool {
        guard pid > 0, canInspect(pid: pid) else { return false }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        return copyElement(app, attribute: "AXFocusedWindow").flatMap { copyString($0, attribute: "AXDocument") }.map(isOwnFile) ?? false
    }

    static func isOwnFile(_ document: String) -> Bool {
        guard let url = URL(string: document), url.isFileURL else { return false }
        return !url.path.contains("/Autosave Information/")
    }

    /// The events or reminders that Calendar or Reminders shows, each with its date and time. Nil when it cannot be read.
    public static func shownEntries(bundleID: String) -> [String]? {
        guard let pid = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?.processIdentifier,
              canInspect(pid: pid) else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        let entryRole = bundleID == "com.apple.iCal" ? "AXStaticText" : "AXCell"
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(600))
        var found: [String] = []
        func look(at element: AXUIElement, depth: Int) {
            guard depth < 10, ContinuousClock.now < deadline else { return }
            if copyString(element, attribute: "AXRole") == entryRole {
                // Reminders lists its lists in cells too; only entries have a date or a state in front.
                if let text = copyString(element, attribute: "AXDescription"), !text.isEmpty { found.append(text) }
                return
            }
            (copyElementArray(element, attribute: "AXChildren") ?? []).forEach { look(at: $0, depth: depth + 1) }
        }
        (copyElementArray(app, attribute: "AXWindows") ?? []).forEach { look(at: $0, depth: 0) }
        return found
    }

    /// The text of the front window and its fields as "name: value", as a page with a form or its confirmation shows them.
    public static func windowText(pid: Int32) -> WindowText {
        guard canInspect(pid: pid) else { return WindowText() }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        guard let window = copyElement(app, attribute: "AXFocusedWindow") else { return WindowText() }
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(600))
        var result = WindowText(), texts: [String] = []
        func look(at element: AXUIElement, depth: Int, onPage: Bool) {
            guard depth < 40, ContinuousClock.now < deadline, texts.count < 600 else { return }
            let role = copyString(element, attribute: "AXRole") ?? ""
            let isPage = onPage || role == "AXWebArea"
            switch role {
            case "AXStaticText":
                if let text = copyString(element, attribute: "AXValue") ?? copyString(element, attribute: "AXDescription"), !text.isEmpty { texts.append(text) }
                return
            case secureTextFieldRole, "AXMenuBar", "AXToolbar": return
            // The address bar is not part of a form.
            case "AXTextField", "AXTextArea", "AXComboBox", "AXPopUpButton", "AXCheckBox", "AXRadioButton", "AXDateTimeArea", "AXIncrementor":
                guard isPage, copyString(element, attribute: "AXSubrole") != secureTextFieldRole else { return }
                let name = [copyString(element, attribute: "AXTitle"), copyString(element, attribute: "AXDescription"),
                            copyElement(element, attribute: "AXTitleUIElement").flatMap { copyString($0, attribute: "AXValue") }]
                    .compactMap { $0 }.first { !$0.isEmpty } ?? "field without a name"
                var value: CFTypeRef?
                AXUIElementCopyAttributeValue(element, "AXValue" as CFString, &value)
                let shown = RowLabel.fieldValue(value, role: role)
                result.fields.append("\(name.prefix(maxNameLength)): \(shown.isEmpty ? "empty" : String(shown.prefix(120)))")
                return
            default:
                (copyElementArray(element, attribute: "AXChildren") ?? []).forEach { look(at: $0, depth: depth + 1, onPage: isPage) }
            }
        }
        look(at: window, depth: 0, onPage: false)
        result.texts = texts
        return result
    }

    /// True while an event or reminder is open for editing, and its app has not saved the change yet.
    public static func hasUnsavedEdit(bundleID: String, pid: Int32) -> Bool {
        switch bundleID {
        case "com.apple.iCal": calendarEventBoxIsOpen(pid: pid)
        case "com.apple.reminders": isEditingInList(pid: pid)
        default: false
        }
    }

    /// What is typed there looks for something and enters nothing.
    public static func isInSearchField(pid: Int32) -> Bool {
        guard canInspect(pid: pid) else { return false }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        return copyElement(app, attribute: "AXFocusedUIElement").flatMap { copyString($0, attribute: "AXSubrole") } == "AXSearchField"
    }

    /// The text cursor is in a line of a list, and not in a search field.
    private static func isEditingInList(pid: Int32) -> Bool {
        guard canInspect(pid: pid) else { return false }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        guard var element = copyElement(app, attribute: "AXFocusedUIElement"),
              ["AXTextField", "AXTextArea"].contains(copyString(element, attribute: "AXRole") ?? "") else { return false }
        for _ in 0..<6 {
            guard let parent = copyElement(element, attribute: "AXParent") else { return false }
            // The details of a reminder open in a pop-up beside the list.
            if ["AXOutline", "AXTable", "AXPopover"].contains(copyString(parent, attribute: "AXRole") ?? "") { return true }
            element = parent
        }
        return false
    }

    /// True while Calendar shows an event that can be changed, where changes are not saved yet.
    /// Month and Week show it in a pop-up, Day beside the hours.
    private static func calendarEventBoxIsOpen(pid: Int32) -> Bool { calendarEventBox(pid: pid) != nil }

    /// Title and calendar of the event that Calendar shows for editing.
    public static func openCalendarEvent() -> CalendarEventBox? {
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.iCal").first.flatMap { calendarEventBox(pid: $0.processIdentifier) }
    }

    private static func calendarEventBox(pid: Int32) -> CalendarEventBox? {
        guard canInspect(pid: pid) else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        var level = copyElementArray(app, attribute: "AXWindows") ?? []
        for _ in 0..<3 {
            level = level.flatMap { copyElementArray($0, attribute: "AXChildren") ?? [] }
            // Only an event that can be changed has a choice of calendar.
            if let calendar = level.first(where: { copyString($0, attribute: "AXIdentifier") == "calendar-button" }) {
                let title = level.first { copyString($0, attribute: "AXIdentifier") == "title-field" }
                return CalendarEventBox(title: title.flatMap { copyString($0, attribute: "AXValue") } ?? "",
                                        calendar: copyString(calendar, attribute: "AXValue") ?? "")
            }
            // Events themselves sit in lists, which can be long.
            level = level.filter { ["AXPopover", "AXSplitGroup", "AXGroup"].contains(copyString($0, attribute: "AXRole") ?? "") }
        }
        return nil
    }

    // MARK: - Private AX Helpers

    static let maxNameLength = 80

    private static func makeSummary(
        id: Int, role: String, title: String, label: String, value: String, frame: CGRect, geometry: DisplayGeometry
    ) -> UIElementSummary {
        let normX = (((Double(frame.midX) - geometry.logicalOriginX) / max(1.0, geometry.logicalWidth)) * 1000.0).rounded()
        let normY = (((Double(frame.midY) - geometry.logicalOriginY) / max(1.0, geometry.logicalHeight)) * 1000.0).rounded()
        return UIElementSummary(
            elementID: id,
            role: role,
            title: String(title.prefix(maxNameLength)),
            label: String(label.prefix(maxNameLength)),
            value: role == secureTextFieldRole ? "" : String(value.prefix(40)),
            frameX: Double(frame.origin.x),
            frameY: Double(frame.origin.y),
            frameWidth: Double(frame.width),
            frameHeight: Double(frame.height),
            normalizedCenterX: min(max(normX, 0), 1000),
            normalizedCenterY: min(max(normY, 0), 1000)
        )
    }

    /// Nil for anything that cannot be used, and for a control without a name that is not a field.
    static func summary(of element: AXUIElement, id: Int, frame: CGRect, geometry: DisplayGeometry) -> UIElementSummary? {
        let role = copyString(element, attribute: "AXRole") ?? ""
        guard interactiveRoles.contains(role) else { return nil }
        let reportedRole = secureAwareRole(role: role, subrole: copyString(element, attribute: "AXSubrole") ?? "")
        let title = copyString(element, attribute: "AXTitle") ?? ""
        let label = copyString(element, attribute: "AXDescription") ?? ""
        let isField = ["AXTextField", "AXTextArea", "AXComboBox", "AXPopUpButton", secureTextFieldRole].contains(reportedRole)
        guard isField || !title.isEmpty || !label.isEmpty else { return nil }
        return makeSummary(id: id, role: reportedRole, title: title, label: label, value: copyValueState(element, role: reportedRole),
                           frame: frame, geometry: geometry)
    }

    private static func traverseInteractiveElements(
        root: AXUIElement,
        geometry: DisplayGeometry,
        maxElements: Int,
        timeLimit: Duration = defaultTimeLimit,
        mailWindow: AXUIElement? = nil
    ) -> (elements: [UIElementSummary], identities: [Int: AXClickTargetIdentity]) {
        guard maxElements > 0 else { return ([], [:]) }

        var collected: [UIElementSummary] = []
        var mailFields: [Int: AXUIElement] = [:]
        var queue = [Visit(element: root, group: 0, isInPopover: false)]
        var siblings: [Int: [AXUIElement]] = [:]
        var popoverItems: Set<Int> = []
        var head = 0
        var visited = 0
        let visitBudget = 240
        let deadline = ContinuousClock.now.advanced(by: timeLimit)
        let collectionCap = max(maxElements, min(visitBudget, maxElements * 2))

        while head < queue.count && collected.count < collectionCap && visited < visitBudget {
            if visited & 15 == 15 && ContinuousClock.now >= deadline {
                break
            }
            let visit = queue[head]
            let current = visit.element
            head += 1
            visited += 1

            let role = copyString(current, attribute: "AXRole") ?? ""
            let isInPopover = visit.isInPopover || role == "AXPopover"
            let isTokenGroup = mailWindow != nil && role == "AXGroup"
                && copyString(current, attribute: "AXSubrole") == "AXTokenField"
            if interactiveRoles.contains(role) || isTokenGroup {
                let subrole = isTokenGroup ? "AXTokenField" : (copyString(current, attribute: "AXSubrole") ?? "")
                if !excludedChromeSubroles.contains(subrole),
                   let frame = copyFrame(current),
                   frame.width >= 4, frame.height >= 4 {
                    let title = copyString(current, attribute: "AXTitle") ?? ""
                    var label = copyString(current, attribute: "AXDescription") ?? ""
                    // Mail names these fields only in separate texts, so To, Cc and Subject would all look the same.
                    if mailWindow != nil, title.isEmpty, label.isEmpty {
                        label = copyString(current, attribute: "AXIdentifier").flatMap { mailFieldNames[$0] } ?? ""
                    }
                    if title.isEmpty, label.isEmpty, RowLabel.roles.contains(role) {
                        label = rowLabel(role: role, frame: frame, siblings: siblings[visit.group] ?? [])
                    }
                    let reportedRole = secureAwareRole(role: role, subrole: subrole)
                    let value = copyValueState(current, role: reportedRole)

                    if !title.isEmpty || !label.isEmpty || role == "AXTextField" || role == "AXTextArea" || reportedRole == secureTextFieldRole {
                        // Preserve the tree node through sorting, even if labels and frames coincide.
                        let sourceIndex = collected.count
                        if mailWindow != nil, isTokenGroup || ["AXTextField", "AXTextArea", "AXComboBox"].contains(reportedRole) {
                            mailFields[sourceIndex] = current
                        }
                        if isInPopover { popoverItems.insert(sourceIndex) }
                        collected.append(makeSummary(
                            id: sourceIndex, role: reportedRole, title: title, label: label, value: value, frame: frame, geometry: geometry))
                    }
                }
            }

            if queue.count < visitBudget * 2,
               let children = copyElementArray(current, attribute: "AXChildren") {
                let visits = children.prefix(48).map { Visit(element: $0, group: visited, isInPopover: isInPopover) }
                siblings[visited] = visits.map(\.element)
                // An open panel is what the person sees in front, so it comes before the window behind it.
                if isInPopover { queue.insert(contentsOf: visits, at: head) } else { queue.append(contentsOf: visits) }
            }
        }

        let inOrder = readingOrder(collected, rowTolerance: 8)
        let kept = inOrder.filter { popoverItems.contains($0.elementID) } + inOrder.filter { !popoverItems.contains($0.elementID) }
        let ordered = readingOrder(Array(kept.prefix(maxElements)), rowTolerance: 8)
        let indexed = indexElements(ordered)
        var identities: [Int: AXClickTargetIdentity] = [:]
        if let mailWindow {
            for (original, field) in zip(ordered, indexed) {
                guard let node = mailFields[original.elementID] else { continue }
                // A center hit alone cannot establish identity: the control may already
                // have been replaced or obscured since the tree traversal.
                let point = CGPoint(x: field.logicalCenterX, y: field.logicalCenterY)
                let hit = clickTargetIdentity(at: point, attempts: 1)
                guard !hit.timedOut, hit.role == field.role,
                      hit.native?.matches(element: node, window: mailWindow) == true else { continue }
                identities[field.elementID] = hit
            }
        }
        return (indexed, identities)
    }

    private struct Visit {
        let element: AXUIElement
        /// Children of one element share a group.
        let group: Int
        let isInPopover: Bool
    }

    private static func rowLabel(role: String, frame: CGRect, siblings: [AXUIElement]) -> String {
        var texts: [RowLabel.Text] = []
        var switches: [CGRect] = []
        for sibling in siblings {
            let siblingRole = copyString(sibling, attribute: "AXRole") ?? ""
            guard siblingRole == "AXStaticText" || siblingRole == "AXCheckBox" || siblingRole == "AXSwitch",
                  let place = copyFrame(sibling) else { continue }
            if siblingRole == "AXStaticText" {
                texts.append(RowLabel.Text(value: copyString(sibling, attribute: "AXValue") ?? "", frame: place))
            } else {
                switches.append(place)
            }
        }
        guard role == RowLabel.dateRole else { return RowLabel.name(for: frame, among: texts) }
        return RowLabel.dateFieldName(for: frame, among: texts, switches: switches)
    }

    static func copyElement(_ element: AXUIElement, attribute: String) -> AXUIElement? {
        copyElementResult(element, attribute: attribute).value
    }

    private static func copyElementResult(_ element: AXUIElement, attribute: String) -> (value: AXUIElement?, status: AXError) {
        AXUIElementSetMessagingTimeout(element, 0.25)
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard status == .success, let value, CFGetTypeID(value) == AXUIElementGetTypeID() else {
            return (nil, status)
        }
        let child = unsafeDowncast(value, to: AXUIElement.self)
        AXUIElementSetMessagingTimeout(child, 0.25)
        return (child, status)
    }

    static func copyElementArray(_ element: AXUIElement, attribute: String) -> [AXUIElement]? {
        AXUIElementSetMessagingTimeout(element, 0.25)
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard status == .success, let array = value as? [AXUIElement] else {
            return nil
        }
        for child in array {
            AXUIElementSetMessagingTimeout(child, 0.25)
        }
        return array
    }

    static func copyString(_ element: AXUIElement, attribute: String) -> String? {
        copyStringResult(element, attribute: attribute).value
    }

    private static func copyStringResult(_ element: AXUIElement, attribute: String) -> (value: String?, status: AXError) {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard status == .success else { return (nil, status) }
        return (value as? String, status)
    }

    /// AX `.cannotComplete` commonly means the target app exceeded its messaging timeout.
    /// Treat an indeterminate focused role as secure so remote input fails closed.
    private static func focusedRoleForSafety(_ element: AXUIElement) -> (String, String) {
        func read(_ attribute: String) -> (String, AXError) {
            var value: CFTypeRef?
            let status = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
            return (value as? String ?? "", status)
        }
        let role = read(kAXRoleAttribute as String)
        let subrole = read(kAXSubroleAttribute as String)
        let timedOut = role.1 == .cannotComplete || subrole.1 == .cannotComplete
        return (secureAwareRole(role: role.0, subrole: subrole.0, readTimedOut: timedOut), subrole.0)
    }

    private static func copyValueState(_ element: AXUIElement, role: String) -> String {
        guard role != secureTextFieldRole else { return "" }
        var rawValue: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, "AXValue" as CFString, &rawValue) == .success, let rawValue {
            if role == RowLabel.dateRole, let date = rawValue as? Date {
                return RowLabel.shown(date)
            } else if let str = rawValue as? String {
                let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    return String(trimmed.prefix(40))
                }
            } else if let num = rawValue as? NSNumber,
                      role == "AXCheckBox" || role == "AXSwitch" || role == "AXRadioButton" {
                return num.intValue != 0 ? "checked" : "unchecked"
            }
        }
        var selectedRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, "AXSelected" as CFString, &selectedRef) == .success,
           let num = selectedRef as? NSNumber,
           num.intValue != 0 {
            return "selected"
        }
        return ""
    }

    static func copyFrame(_ element: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, "AXPosition" as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(element, "AXSize" as CFString, &sizeRef) == .success,
              let posRef, let sizeRef,
              CFGetTypeID(posRef) == AXValueGetTypeID(),
              CFGetTypeID(sizeRef) == AXValueGetTypeID() else {
            return nil
        }
        var point = CGPoint.zero
        var size = CGSize.zero
        let posVal = unsafeDowncast(posRef, to: AXValue.self)
        let sizeVal = unsafeDowncast(sizeRef, to: AXValue.self)
        guard AXValueGetValue(posVal, .cgPoint, &point),
              AXValueGetValue(sizeVal, .cgSize, &size) else {
            return nil
        }
        return CGRect(origin: point, size: size)
    }

    /// Queries Notification Center (`com.apple.notificationcenterui`) even though macOS never sets it frontmost.
    public static func captureNotificationCenterSnapshot(
        geometry: DisplayGeometry,
        maxElements: Int = 25
    ) -> AccessibilitySnapshot? {
        guard AXIsProcessTrusted(),
              let ncApp = NSRunningApplication.runningApplications(
                  withBundleIdentifier: "com.apple.notificationcenterui"
              ).first else {
            return nil
        }
        let appElement = AXUIElementCreateApplication(ncApp.processIdentifier)
        let windowCtx = WindowContextSnapshot(
            frontmostAppName: "Notification Center",
            frontmostBundleID: "com.apple.notificationcenterui",
            windowTitle: "Notification Center"
        )
        let collected = traverseInteractiveElements(
            root: appElement,
            geometry: geometry,
            maxElements: maxElements
        )
        guard !collected.elements.isEmpty else { return nil }
        return AccessibilitySnapshot(windowContext: windowCtx, elements: collected.elements)
    }

    /// Opens macOS Notification Center via the menu bar Clock/Notification Center control (zero AppleScript).
    public static func openNotificationCenter() -> Bool {
        guard AXIsProcessTrusted(),
              let controlCenter = NSRunningApplication.runningApplications(
                  withBundleIdentifier: "com.apple.controlcenter"
              ).first else {
            return false
        }
        let ccElement = AXUIElementCreateApplication(controlCenter.processIdentifier)
        guard let extras = copyElementArray(ccElement, attribute: "AXExtrasMenuBar")
                ?? copyElement(ccElement, attribute: "AXMenuBar").flatMap({ copyElementArray($0, attribute: "AXChildren") }) else {
            return false
        }
        for item in extras {
            let desc = (copyString(item, attribute: "AXDescription") ?? "").lowercased()
            let title = (copyString(item, attribute: "AXTitle") ?? "").lowercased()
            if desc.contains("clock") || desc.contains("notification") || title.contains("notification") {
                if AXUIElementPerformAction(item, kAXPressAction as CFString) == .success {
                    return true
                }
            }
        }
        return false
    }
}

public struct WindowGeometryEntry: Sendable, Equatable {
    public let appName: String
    public let bundleID: String
    public let windowTitle: String
    public let bounds: CGRect
    public let pid: Int32
    public let windowID: Int

    public init(appName: String, bundleID: String, windowTitle: String, bounds: CGRect, pid: Int32, windowID: Int) {
        self.appName = appName
        self.bundleID = bundleID
        self.windowTitle = windowTitle
        self.bounds = bounds
        self.pid = pid
        self.windowID = windowID
    }
}

/// Token-frugal spatial window-layout context inspired by OsmoDive `Glimpse.swift` `Place` (MIT).
/// Only injected into prompts when the user uses spatial/window words (e.g. "left", "behind", "which apps").
public enum WindowGeometryContext {
    public static func shouldInjectWindowList(forGoal goal: String) -> Bool {
        goal.range(
            of: #"(?i)\b(windows?|above|below|beneath|underneath|behind|beside|next to|on top|(top|bottom|left|right|upper|lower|other)[ -]?(hand )?(side|corner|half|one|app|window|screen)|on the (left|right)|to the (left|right)|(which|what) apps?|(apps?|everything|all) (that are |that is )?(open|running|visible)|open apps|on (my|the) screen|monitor|desktop)\b"#,
            options: .regularExpression
        ) != nil
    }

    /// Programs that are just quitting all have the number -1, so a number can come twice.
    static func byProcess<App>(_ apps: [(pid_t, App)]) -> [pid_t: App] {
        Dictionary(apps.filter { $0.0 > 0 }, uniquingKeysWith: { first, _ in first })
    }

    public static func enumerateVisibleWindows(
        blackoutBundleIDs: [String],
        incognitoShieldEnabled: Bool = true,
        limit: Int = 18
    ) -> [WindowGeometryEntry] {
        guard let infoList = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return []
        }

        let blocked = Set(blackoutBundleIDs.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let runningByPID = byProcess(NSWorkspace.shared.runningApplications.map { ($0.processIdentifier, $0) })

        var results: [WindowGeometryEntry] = []
        for row in infoList {
            if results.count >= limit { break }
            let layer = (row[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0
            guard layer == 0 else { continue }
            let pid = (row[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value ?? 0
            guard pid > 0, pid != ownPID else { continue }
            guard let boundsDict = row[kCGWindowBounds as String] as? [String: Any],
                  let rect = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
                  rect.width >= 40, rect.height >= 40 else {
                continue
            }

            let appName = (row[kCGWindowOwnerName as String] as? String) ?? ""
            let windowTitle = (row[kCGWindowName as String] as? String) ?? ""
            let bundleID = runningByPID[pid]?.bundleIdentifier ?? ""
            let lowerBundle = bundleID.lowercased()

            if blocked.contains(lowerBundle) || lowerBundle == zeusBundleIdentifier.lowercased() {
                continue
            }
            if SafetyGate.isVaultWindow(windowTitle: windowTitle, appName: appName, bundleID: bundleID) {
                continue
            }
            if incognitoShieldEnabled, SafetyGate.isPrivateBrowserWindow(windowTitle: windowTitle, bundleID: bundleID) {
                continue
            }

            let windowID = (row[kCGWindowNumber as String] as? NSNumber)?.intValue ?? 0
            results.append(WindowGeometryEntry(
                appName: appName,
                bundleID: bundleID,
                windowTitle: windowTitle,
                bounds: rect,
                pid: pid,
                windowID: windowID
            ))
        }
        return results
    }

    public static func formatPromptLines(
        _ entries: [WindowGeometryEntry],
        screenBounds: CGRect
    ) -> String {
        func px(_ v: CGFloat) -> String { String(Int(v.rounded())) }
        let rows = entries.enumerated().map { idx, entry in
            let name = entry.appName.replacingOccurrences(of: "\"", with: "'").prefix(40)
            return "\(idx + 1). \(name) [x:\(px(entry.bounds.minX)) y:\(px(entry.bounds.minY)) w:\(px(entry.bounds.width)) h:\(px(entry.bounds.height))]"
        }
        let screenStr = "x:\(px(screenBounds.minX)) y:\(px(screenBounds.minY)) w:\(px(screenBounds.width)) h:\(px(screenBounds.height))"
        if rows.isEmpty {
            return "Open windows (front-to-back, screen \(screenStr)): (none)"
        }
        return "Open windows (front-to-back, screen \(screenStr)):\n" + rows.joined(separator: "\n")
    }
}

/// Who a Mail draft is addressed to and what it is about, as Mail itself has it.
public struct WindowText: Sendable, Equatable {
    public var texts: [String]
    /// The fields of a form on a page, each as "name: value".
    public var fields: [String]

    public init(texts: [String] = [], fields: [String] = []) {
        self.texts = texts
        self.fields = fields
    }
}

public struct MailDraftFields: Sendable, Equatable {
    public let to: [String]
    public let cc: [String]
    public let bcc: [String]
    public let subject: String
    /// Such as "report.csv, 2 KB". Nil when they could not be read, which does not mean that there are none.
    public let attachments: [String]?

    public init(to: [String], cc: [String] = [], bcc: [String] = [], subject: String, attachments: [String]? = nil) {
        self.to = to
        self.cc = cc
        self.bcc = bcc
        self.subject = subject
        self.attachments = attachments
    }
}
