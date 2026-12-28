import AppKit
import CoreGraphics
import ZeusCore

/// The windows and pages Zeus worked in. In an app that was already open, only these may be closed afterwards:
/// the person can open windows and tabs there at the same time.
public struct WorkedWindows: Sendable, Equatable {
    private var numbers: Set<UInt32> = []
    /// Tabs have no number of their own, so they are told apart by title within a window.
    private var pages: [UInt32: Set<String>] = [:]

    public init() {}

    public mutating func note(_ context: WindowContextSnapshot) {
        guard context.windowNumber > 0 else { return }
        note(number: context.windowNumber)
        guard !context.windowTitle.isEmpty else { return }
        pages[context.windowNumber, default: []].insert(context.windowTitle)
    }

    public mutating func note(number: UInt32) {
        guard number > 0 else { return }
        numbers.insert(number)
    }

    public func contains(number: UInt32) -> Bool { numbers.contains(number) }

    /// Another window can have the same title, such as "Untitled", so only the number counts.
    func contains(_ window: DesktopWindowSnapshot) -> Bool { numbers.contains(window.windowNumber) }

    func contains(_ tab: DesktopBrowserTabSnapshot) -> Bool {
        let title = DesktopBrowserTabSnapshot.normalizeTitle(tab.title)
        return pages[tab.windowNumber, default: []].contains { DesktopCleanupPlan.windowTitlesMatch(cgName: title, axTitle: $0) }
    }
}

/// The app whose window is on top at a point of the screen.
public struct WindowOwner: Sendable, Equatable {
    public let bundleID: String
    public let name: String
    public let windowNumber: UInt32

    public init(bundleID: String, name: String, windowNumber: UInt32) {
        self.bundleID = bundleID
        self.name = name
        self.windowNumber = windowNumber
    }

    /// The app a click would reach instead of the one in front. Nil when it reaches that one, one of its menus,
    /// the Dock, the menu bar or a panel, or when that cannot be told.
    public static func behind(front pid: Int32, at point: CGPoint) -> WindowOwner? {
        guard let main = NSScreen.screens.first, let screen = NSScreen.screens.first(where: { flipped($0.frame, in: main).contains(point) }),
              flipped(screen.visibleFrame, in: main).contains(point) else { return nil }
        let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first?.processIdentifier
        guard let other = pidBehind(front: pid, at: point, rows: rows, screen: screen.frame.size, desktop: finder),
              let app = NSRunningApplication(processIdentifier: other), app.activationPolicy == .regular,
              let bundleID = app.bundleIdentifier else { return nil }
        return WindowOwner(bundleID: bundleID, name: app.localizedName ?? bundleID, windowNumber: 0)
    }

    /// A list goes on below its window, so a control in it can be where no screen is.
    public static func isOffScreen(_ point: CGPoint) -> Bool {
        guard let main = NSScreen.screens.first else { return false }
        return !NSScreen.screens.contains { flipped($0.frame, in: main).contains(point) }
    }

    public static func frame(of windowNumber: UInt32) -> CGRect? {
        guard windowNumber > 0, let rows = CGWindowListCopyWindowInfo([.optionIncludingWindow], windowNumber) as? [[String: Any]],
              let bounds = rows.first?[kCGWindowBounds as String] as? NSDictionary else { return nil }
        return CGRect(dictionaryRepresentation: bounds)
    }

    static func pidBehind(front pid: Int32, at point: CGPoint, rows: [[String: Any]], screen: CGSize, desktop: Int32? = nil) -> Int32? {
        for row in rows {
            guard let layer = (row[kCGWindowLayer as String] as? NSNumber)?.intValue, layer >= 0,
                  (row[kCGWindowAlpha as String] as? NSNumber)?.doubleValue != 0,
                  let bounds = row[kCGWindowBounds as String] as? NSDictionary, let frame = CGRect(dictionaryRepresentation: bounds),
                  frame.contains(point), let owner = (row[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value else { continue }
            if layer == 0 { return owner == pid ? nil : owner }
            // The Dock and drawing layers cover the whole screen and let clicks through. Menus and panels do not.
            if frame.width < screen.width || frame.height < screen.height { return nil }
        }
        // Only the desktop is left, and a click there brings the Finder to the front.
        return rows.isEmpty || desktop == pid ? nil : desktop
    }

    /// Windows and clicks count from the top, screens from the bottom.
    private static func flipped(_ rect: CGRect, in main: NSScreen) -> CGRect {
        CGRect(x: rect.minX, y: main.frame.maxY - rect.maxY, width: rect.width, height: rect.height)
    }

    public static func at(_ point: CGPoint) -> WindowOwner? {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        let rows = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] ?? []
        // The list runs from front to back. Other layers hold the menu bar, the Dock and overlays.
        for row in rows where (row[kCGWindowLayer as String] as? NSNumber)?.intValue == 0 {
            guard let bounds = row[kCGWindowBounds as String] as? NSDictionary, let frame = CGRect(dictionaryRepresentation: bounds),
                  frame.contains(point), let pid = (row[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value else { continue }
            guard let app = NSRunningApplication(processIdentifier: pid), let bundleID = app.bundleIdentifier else { return nil }
            return WindowOwner(bundleID: bundleID, name: app.localizedName ?? bundleID,
                               windowNumber: (row[kCGWindowNumber as String] as? NSNumber)?.uint32Value ?? 0)
        }
        return nil
    }

    /// Every window there is, also hidden and minimized ones.
    public static func openWindows() -> Set<UInt32> {
        let rows = CGWindowListCopyWindowInfo([.excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return Set(rows.compactMap { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value })
    }

    public static func secondsSinceLastPress() -> Double {
        [CGEventType.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
            .map { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) }.min() ?? 0
    }

    /// The windows of one app that are on the screen, without tooltips and similar small helpers.
    public static func visibleWindows(of pid: Int32) -> Set<UInt32> {
        let smallestWindow = CGSize(width: 200, height: 150)
        let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return Set(rows.compactMap { row -> UInt32? in
            guard (row[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid,
                  (row[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                  let bounds = row[kCGWindowBounds as String] as? [String: Any],
                  let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary),
                  frame.width >= smallestWindow.width, frame.height >= smallestWindow.height else { return nil }
            return (row[kCGWindowNumber as String] as? NSNumber)?.uint32Value
        })
    }

    /// App and title of every window that can be seen, at least in part.
    public static func windowsInSight() -> [WindowContextSnapshot] {
        uncovered(CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? [])
    }

    public static let screenshotRefusal = "A protected window can be seen, and a screenshot would show it. Hide it first."

    /// True when the keys take a screenshot that would show a password manager, a private browser window or a hidden app.
    public static func screenshotShowsProtected(
        _ action: DesktopAction, blackoutBundleIDs: [String], incognitoShieldEnabled: Bool,
        windows: () -> [WindowContextSnapshot] = { WindowOwner.windowsInSight() }
    ) -> Bool {
        SafetyGate.takesScreenshot(action) && windows().contains {
            SafetyGate.isProtectedWindow($0, blackoutBundleIDs: blackoutBundleIDs, incognitoShieldEnabled: incognitoShieldEnabled)
        }
    }

    static func uncovered(_ rows: [[String: Any]]) -> [WindowContextSnapshot] {
        var inFront: [CGRect] = []
        return rows.compactMap { row in
            guard (row[kCGWindowLayer as String] as? NSNumber)?.intValue == 0, (row[kCGWindowAlpha as String] as? NSNumber)?.doubleValue != 0,
                  let bounds = row[kCGWindowBounds as String] as? NSDictionary, let frame = CGRect(dictionaryRepresentation: bounds),
                  !inFront.contains(where: { $0.contains(frame) }) else { return nil }
            // What is behind a see-through window can still be read.
            if (row[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1 >= 1 { inFront.append(frame) }
            let app = (row[kCGWindowOwnerPID as String] as? NSNumber).flatMap { NSRunningApplication(processIdentifier: $0.int32Value) }
            return WindowContextSnapshot(frontmostAppName: row[kCGWindowOwnerName as String] as? String ?? "",
                                         frontmostBundleID: app?.bundleIdentifier ?? "", windowTitle: row[kCGWindowName as String] as? String ?? "")
        }
    }

    public static func runningBrowsers() -> Set<String> {
        Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier)).intersection(DesktopCleanupPlan.browserBundleIDs)
    }
}
