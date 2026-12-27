import ApplicationServices
import Foundation
import ZeusCore

/// Reads and presses the commands in an app's menu bar without opening a menu on the screen.
public enum AppMenuReader {
    private static let answerTimeout: Float = 0.3
    private static let maxDepth = 5
    private static let maxCommands = 600

    /// Stops at `limit`, so a slow app costs a moment at most; what was read by then is returned.
    public static func commands(pid: pid_t, within limit: Duration = .milliseconds(350)) -> [AppMenuCommand] {
        read(pid: pid, within: limit).map(\.command)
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

    /// Presses the one command `path` leads to. False when it is not there or cannot be used now.
    public static func press(_ path: String, pid: pid_t) -> Bool {
        let entries = read(pid: pid, within: .seconds(2))
        guard case let .found(command) = AppMenu.find(path, in: entries.map(\.command)),
              let entry = entries.first(where: { $0.command == command }) else { return false }
        return AXUIElementPerformAction(entry.element, kAXPressAction as CFString) == .success
    }

    private struct Entry { let command: AppMenuCommand; let element: AXUIElement }

    private static func read(pid: pid_t, within limit: Duration) -> [Entry] {
        guard pid > 0, AXIsProcessTrusted() else { return [] }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, answerTimeout)
        guard let bar = value(of: app, kAXMenuBarAttribute), CFGetTypeID(bar) == AXUIElementGetTypeID() else { return [] }
        let end = ContinuousClock.now + limit
        return entries(in: unsafeDowncast(bar, to: AXUIElement.self), path: [], depth: 0, until: end)
    }

    private static func entries(in parent: AXUIElement, path: [String], depth: Int, until end: ContinuousClock.Instant) -> [Entry] {
        guard depth <= maxDepth else { return [] }
        var found: [Entry] = []
        for item in children(of: parent) {
            guard ContinuousClock.now < end, found.count < maxCommands else { break }
            let title = (value(of: item, kAXTitleAttribute) as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty, !AppMenu.skippedMenus.contains(AppMenu.normalized(title)) else { continue }
            let itemPath = path + [title]
            if let menu = children(of: item).first {
                found += entries(in: menu, path: itemPath, depth: depth + 1, until: end)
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
