import ApplicationServices
import Foundation
import os
import ZeusCore

/// The items of an open menu. `names` leaves out the titles of the person's windows.
public struct OpenMenu: Sendable {
    public let items: [UIElementSummary]
    public let names: [String]
    public init(items: [UIElementSummary], names: [String]) { self.items = items; self.names = names }
}

/// Reads and presses the commands in an app's menu bar without opening a menu on the screen.
public enum AppMenuReader {
    private static let answerTimeout: Float = 0.3
    private static let maxDepth = 5
    private static let maxCommands = 600
    private static let maxCommandsToChooseFrom = 4_000

    /// Stops at `limit`, so a slow app costs a moment at most; what was read by then is returned.
    public static func commands(pid: pid_t, within limit: Duration = .milliseconds(350)) -> [AppMenuCommand] {
        read(pid: pid, within: limit).entries.map(\.command)
    }

    /// Every command there is; nil when there was no time to read them all.
    public static func allCommands(pid: pid_t) -> [AppMenuCommand]? {
        let result = read(pid: pid, within: .seconds(2), atMost: maxCommandsToChooseFrom)
        return result.isComplete ? result.entries.map(\.command) : nil
    }

    /// The titles in the menu bar with their places, so that a click beside one can be put right.
    public static func titles(pid: pid_t) -> [UIElementSummary] {
        guard pid > 0, AXIsProcessTrusted() else { return [] }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, answerTimeout)
        guard let bar = value(of: app, kAXMenuBarAttribute), CFGetTypeID(bar) == AXUIElementGetTypeID() else { return [] }
        return children(of: unsafeDowncast(bar, to: AXUIElement.self)).compactMap { item in
            guard let title = value(of: item, kAXTitleAttribute) as? String, !title.isEmpty,
                  let frame = AccessibilityInspector.copyFrame(item) else { return nil }
            return UIElementSummary(elementID: 0, role: "AXMenuBarItem", title: title, frameX: frame.minX, frameY: frame.minY,
                                    frameWidth: frame.width, frameHeight: frame.height, normalizedCenterX: 0, normalizedCenterY: 0)
        }
    }

    /// Presses the command with exactly this path, as it was found and checked before. False when it is no longer there
    /// or cannot be used now. `isStopped` is asked last.
    public static func press(_ path: String, pid: pid_t, isStopped: () -> Bool = { false }) -> Bool {
        // Reading takes a moment. A command such as Delete belongs to the window that was checked, not to one that came forward since.
        let window = frontWindow(pid: pid)
        let (entries, isComplete) = read(pid: pid, within: .seconds(2), atMost: maxCommandsToChooseFrom)
        guard isComplete, let command = AppMenu.exact(path, in: entries.map(\.command)),
              let entry = entries.first(where: { $0.command == command }) else { return false }
        // The person may have stopped Zeus while the menus were read.
        guard isSame(window, frontWindow(pid: pid)), !Task.isCancelled, !isStopped() else { return false }
        return AXUIElementPerformAction(entry.element, kAXPressAction as CFString) == .success
    }

    struct FrontWindow { let element: AXUIElement?, title: String }

    private static func frontWindow(pid: pid_t) -> FrontWindow {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, answerTimeout)
        let window = AccessibilityInspector.copyElement(app, attribute: kAXFocusedWindowAttribute as String)
        return FrontWindow(element: window, title: window.flatMap { AccessibilityInspector.copyString($0, attribute: kAXTitleAttribute as String) } ?? "")
    }

    static func isSame(_ one: FrontWindow, _ other: FrontWindow) -> Bool {
        guard one.title == other.title else { return false }
        guard let first = one.element, let second = other.element else { return one.element == nil && other.element == nil }
        return CFEqual(first, second)
    }

    /// Does the slow reading away from the caller, so that an actor can still be told to stop. Cancelling the task that
    /// waits, as when the person takes over, prevents the press as well.
    public static func pressUnlessCancelled(
        _ path: String, pid: pid_t, isStopped: @escaping @Sendable () -> Bool,
        with press: @escaping @Sendable (String, pid_t, () -> Bool) -> Bool = { press($0, pid: $1, isStopped: $2) }
    ) async -> Bool {
        let isCancelled = OSAllocatedUnfairLock(initialState: false)
        return await withTaskCancellationHandler {
            await Task.detached(priority: .userInitiated) {
                press(path, pid) { isStopped() || isCancelled.withLock { $0 } }
            }.value
        } onCancel: { isCancelled.withLock { $0 = true } }
    }

    /// The menu that is open on the screen now; nil when none is.
    public static func openMenu(pid: pid_t) -> OpenMenu? {
        guard pid > 0, AXIsProcessTrusted() else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, answerTimeout)
        guard let bar = value(of: app, kAXMenuBarAttribute), CFGetTypeID(bar) == AXUIElementGetTypeID(),
              let open = children(of: unsafeDowncast(bar, to: AXUIElement.self)).first(where: isSelected) else { return nil }
        let end = ContinuousClock.now + .milliseconds(350)
        var items: [UIElementSummary] = [], names: [String] = []
        var path = [value(of: open, kAXTitleAttribute) as? String ?? ""], next: AXUIElement? = open
        while let parent = next, path.count <= maxDepth {
            next = nil
            for item in children(of: parent).first.map(children(of:)) ?? [] {
                // From a part of the menu nobody can tell what is missing.
                guard ContinuousClock.now < end else { return nil }
                guard let frame = AccessibilityInspector.copyFrame(item), frame.height > 0 else { continue }
                let title = (value(of: item, kAXTitleAttribute) as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                items.append(UIElementSummary(elementID: 0, role: "AXMenuItem", title: title, frameX: frame.minX, frameY: frame.minY,
                                              frameWidth: frame.width, frameHeight: frame.height, normalizedCenterX: 0, normalizedCenterY: 0))
                if !title.isEmpty, !AppMenu.isWindowTitle(command(item, path: path + [title])) { names.append(title) }
                if next == nil, isSelected(item), !children(of: item).isEmpty { next = item }
            }
            if let next { path.append(value(of: next, kAXTitleAttribute) as? String ?? "") }
        }
        return items.isEmpty ? nil : OpenMenu(items: items, names: names)
    }

    private static func isSelected(_ element: AXUIElement) -> Bool { value(of: element, kAXSelectedAttribute) as? Bool ?? false }

    private struct Entry { let command: AppMenuCommand; let element: AXUIElement }

    private static func read(pid: pid_t, within limit: Duration, atMost most: Int = maxCommands) -> (entries: [Entry], isComplete: Bool) {
        guard pid > 0, AXIsProcessTrusted() else { return ([], true) }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, answerTimeout)
        guard let bar = value(of: app, kAXMenuBarAttribute), CFGetTypeID(bar) == AXUIElementGetTypeID() else { return ([], true) }
        let end = ContinuousClock.now + limit
        let found = entries(in: unsafeDowncast(bar, to: AXUIElement.self), path: [], depth: 0, until: end, atMost: most)
        return (Array(found.prefix(most)), ContinuousClock.now < end && found.count < most)
    }

    private static func entries(in parent: AXUIElement, path: [String], depth: Int, until end: ContinuousClock.Instant, atMost most: Int) -> [Entry] {
        guard depth <= maxDepth else { return [] }
        var found: [Entry] = []
        for item in children(of: parent) {
            guard ContinuousClock.now < end, found.count < most else { break }
            let title = (value(of: item, kAXTitleAttribute) as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty, !AppMenu.skippedMenus.contains(AppMenu.normalized(title)) else { continue }
            let itemPath = path + [title]
            if let menu = children(of: item).first {
                found += entries(in: menu, path: itemPath, depth: depth + 1, until: end, atMost: most)
            } else if !path.isEmpty {
                let command = command(item, path: itemPath)
                if !AppMenu.isWindowTitle(command) { found.append(Entry(command: command, element: item)) }
            }
        }
        return found
    }

    private static func command(_ item: AXUIElement, path: [String]) -> AppMenuCommand {
        let character = value(of: item, kAXMenuItemCmdCharAttribute) as? String ?? ""
        let virtualKey = value(of: item, kAXMenuItemCmdVirtualKeyAttribute) as? Int
        let modifiers = value(of: item, kAXMenuItemCmdModifiersAttribute) as? Int ?? 0
        let keys = character.isEmpty && virtualKey == nil ? nil : AppMenu.keys(character: character, virtualKey: virtualKey, modifiers: modifiers)
        return AppMenuCommand(path: path, keys: keys, isEnabled: value(of: item, kAXEnabledAttribute) as? Bool ?? true)
    }

    private static func children(of element: AXUIElement) -> [AXUIElement] {
        value(of: element, kAXChildrenAttribute) as? [AXUIElement] ?? []
    }

    private static func value(of element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success ? value : nil
    }
}
