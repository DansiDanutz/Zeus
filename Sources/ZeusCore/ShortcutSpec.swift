import Foundation

/// A macOS symbolic hotkey parsed from `com.apple.symbolichotkeys`.
public struct SystemSymbolicHotkey: Codable, Sendable, Equatable {
    public let symbolID: Int
    public let name: String
    public let shortcut: String
    public let enabled: Bool

    public init(symbolID: Int, name: String, shortcut: String, enabled: Bool) {
        self.symbolID = symbolID
        self.name = name
        self.shortcut = shortcut
        self.enabled = enabled
    }
}

public struct ShortcutConflict: Codable, Sendable, Equatable {
    public let shortcut: String
    public let zeusAction: String
    public let systemOwner: String
    public let symbolID: Int

    public init(shortcut: String, zeusAction: String, systemOwner: String, symbolID: Int) {
        self.shortcut = shortcut
        self.zeusAction = zeusAction
        self.systemOwner = systemOwner
        self.symbolID = symbolID
    }

    public var message: String {
        "\(zeusAction) shortcut \(shortcut) conflicts with macOS \(systemOwner) (symbolic hotkey #\(symbolID)). Change one in System Settings → Keyboard → Keyboard Shortcuts."
    }
}

/// Canonical shortcut parsing shared by conflict detection, the app's in-process
/// hotkey fallback, and the Carbon hotkeys registered by the XPC helper.
public enum ShortcutNormalizer {
    public static let modifierOrder = ["cmd", "ctrl", "opt", "shift"]

    public static let keyCodeNames: [Int: String] = [
        0: "a", 1: "s", 2: "d", 3: "f", 4: "h", 5: "g", 6: "z", 7: "x", 8: "c", 9: "v",
        11: "b", 12: "q", 13: "w", 14: "e", 15: "r", 16: "y", 17: "t", 18: "1", 19: "2",
        20: "3", 21: "4", 22: "6", 23: "5", 24: "=", 25: "9", 26: "7", 27: "-", 28: "8",
        29: "0", 30: "]", 31: "o", 32: "u", 33: "[", 34: "i", 35: "p", 36: "return",
        37: "l", 38: "j", 39: "'", 40: "k", 41: ";", 42: "\\", 43: ",", 44: "/", 45: "n",
        46: "m", 47: ".", 48: "tab", 49: "space", 50: "`", 51: "delete", 53: "escape",
        96: "f5", 97: "f6", 98: "f7", 99: "f3", 100: "f8", 101: "f9", 103: "f11",
        105: "f13", 107: "f14", 109: "f10", 111: "f12", 113: "f15", 115: "home",
        116: "pageup", 117: "forwarddelete", 118: "f4", 119: "end", 120: "f2",
        121: "pagedown", 122: "f1", 123: "left", 124: "right", 125: "down", 126: "up",
    ]

    public static let keyCodesByName: [String: Int] = Dictionary(
        uniqueKeysWithValues: keyCodeNames.map { ($0.value, $0.key) }
    )

    public static func normalizeKeyName(_ raw: String) -> String {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "command", "cmd", "meta", "super", "⌘": return "cmd"
        case "control", "ctrl", "⌃": return "ctrl"
        case "option", "opt", "alt", "⌥": return "opt"
        case "shift", "⇧": return "shift"
        case "fn", "function", "globe": return "fn"
        case "escape", "esc": return "escape"
        case "return", "enter": return "return"
        case "delete", "backspace": return "delete"
        case " ", "spacebar": return "space"
        default: return raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
    }

    /// Canonical chord form, matching `SafetyGate` ordering: cmd, ctrl, opt, shift, [fn], key.
    public static func normalizeShortcut(_ raw: String) -> String {
        let parts = raw
            .split(whereSeparator: { $0 == "+" })
            .map { normalizeKeyName(String($0)) }
            .filter { !$0.isEmpty }
        guard !parts.isEmpty else { return "" }
        let modifiers = parts.dropLast().filter { ["cmd", "ctrl", "opt", "shift", "fn"].contains($0) }
        let ordered = modifierOrder.filter(modifiers.contains) + (modifiers.contains("fn") ? ["fn"] : [])
        let key = parts.last ?? ""
        return (ordered + [key]).joined(separator: "+")
    }

    public static func shortcutString(keyCode: Int, modifierMask: Int) -> String? {
        guard let key = keyCodeNames[keyCode] else { return nil }
        var modifiers: [String] = []
        if modifierMask & (1 << 20) != 0 { modifiers.append("cmd") }
        if modifierMask & (1 << 18) != 0 { modifiers.append("ctrl") }
        if modifierMask & (1 << 19) != 0 { modifiers.append("opt") }
        if modifierMask & (1 << 17) != 0 { modifiers.append("shift") }
        return (modifiers + [key]).joined(separator: "+")
    }
}

/// A parsed global shortcut ready for Carbon `RegisterEventHotKey` or for
/// matching in-process `NSEvent` monitors.
public struct ShortcutSpec: Sendable, Equatable {
    public static let carbonCommand: UInt32 = 0x0100
    public static let carbonShift: UInt32 = 0x0200
    public static let carbonOption: UInt32 = 0x0800
    public static let carbonControl: UInt32 = 0x1000

    public let key: String
    public let keyCode: UInt32
    public let carbonModifiers: UInt32
    public let normalized: String
    public let display: String

    public init?(shortcut raw: String) {
        let normalized = ShortcutNormalizer.normalizeShortcut(raw)
        guard !normalized.isEmpty else { return nil }
        let parts = normalized.split(separator: "+").map(String.init)
        guard let key = parts.last, let code = ShortcutNormalizer.keyCodesByName[key] else {
            return nil
        }
        let modifiers = Set(parts.dropLast())
        // Carbon global hotkeys do not support the fn/globe modifier; rejecting it
        // is safer than silently stripping fn and hijacking the bare key.
        guard !modifiers.contains("fn") else { return nil }
        // Require at least one real modifier unless the chord is a function key,
        // so a bare "space"/"a" can never become a system-wide key hijack.
        if modifiers.isEmpty && !Self.functionKeyNames.contains(key) {
            return nil
        }
        var mask: UInt32 = 0
        if modifiers.contains("cmd") { mask |= Self.carbonCommand }
        if modifiers.contains("ctrl") { mask |= Self.carbonControl }
        if modifiers.contains("opt") { mask |= Self.carbonOption }
        if modifiers.contains("shift") { mask |= Self.carbonShift }
        self.key = key
        self.keyCode = UInt32(code)
        self.carbonModifiers = mask
        self.normalized = normalized
        self.display = Self.displayString(modifiers: modifiers, key: key)
    }

    public func matches(keyCode: UInt32, carbonModifiers: UInt32) -> Bool {
        self.keyCode == keyCode && self.carbonModifiers == carbonModifiers
    }

    private static let functionKeyNames: Set<String> = Set(
        (1...20).map { "f\($0)" }
    )

    /// Human-friendly chord label for Settings and menus (⌃Space, ⌥Space, ⌘K…).
    public var displaySymbol: String {
        var prefix = ""
        if carbonModifiers & Self.carbonControl != 0 { prefix += "⌃" }
        if carbonModifiers & Self.carbonOption != 0 { prefix += "⌥" }
        if carbonModifiers & Self.carbonShift != 0 { prefix += "⇧" }
        if carbonModifiers & Self.carbonCommand != 0 { prefix += "⌘" }
        return prefix + Self.displayKeyName(key)
    }

    private static func displayString(modifiers: Set<String>, key: String) -> String {
        var parts: [String] = []
        if modifiers.contains("cmd") { parts.append("⌘") }
        if modifiers.contains("ctrl") { parts.append("⌃") }
        if modifiers.contains("opt") { parts.append("⌥") }
        if modifiers.contains("shift") { parts.append("⇧") }
        parts.append(displayKeyName(key))
        return parts.joined()
    }

    private static func displayKeyName(_ key: String) -> String {
        switch key {
        case "space": return "Space"
        case "return": return "↩"
        case "escape": return "Esc"
        case "delete": return "⌫"
        case "tab": return "⇥"
        case "left": return "←"
        case "right": return "→"
        case "up": return "↑"
        case "down": return "↓"
        case "pageup": return "⇞"
        case "pagedown": return "⇟"
        case "home": return "↖"
        case "end": return "↘"
        case "forwarddelete": return "⌦"
        default:
            if key.count == 1 { return key.uppercased() }
            return key.capitalized
        }
    }
}
