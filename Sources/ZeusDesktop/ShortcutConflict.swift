import Foundation
import ZeusCore

/// Skydive's helper app borrows Spotlight / previous-input-source shortcuts and warns when a
/// shortcut "is already in use". This checker reads `com.apple.symbolichotkeys` directly.
public enum ShortcutConflictChecker {
    public static let symbolichotkeysSuite = "com.apple.symbolichotkeys"

    /// Names for the macOS symbolic hotkeys most likely to collide with voice shortcuts.
    public static let knownNames: [Int: String] = [
        60: "Select the previous input source",
        61: "Select the next source in Input menu",
        64: "Spotlight search",
        65: "Spotlight Finder search",
        32: "Mission Control",
        34: "Mission Control (move left a space)",
        36: "Mission Control (move right a space)",
        37: "Show Desktop",
        62: "Show Notification Center",
        63: "Show Notification Center (2)",
        52: "Turn Dock hiding on/off",
        27: "Application windows",
        28: "Save picture of screen as a file",
        29: "Copy picture of screen to the clipboard",
        30: "Save picture of selected area as a file",
        31: "Copy picture of selected area to the clipboard",
        170: "Do Not Disturb",
        163: "Show/hide Spotlight",
    ]

    public static func normalizeKeyName(_ raw: String) -> String {
        ShortcutNormalizer.normalizeKeyName(raw)
    }

    /// Canonical chord form, matching `SafetyGate` ordering: cmd, ctrl, opt, shift, [fn], key.
    public static func normalizeShortcut(_ raw: String) -> String {
        ShortcutNormalizer.normalizeShortcut(raw)
    }

    public static func shortcutString(keyCode: Int, modifierMask: Int) -> String? {
        ShortcutNormalizer.shortcutString(keyCode: keyCode, modifierMask: modifierMask)
    }

    /// Parse the `AppleSymbolicHotKeys` dictionary shape (as stored in defaults).
    public static func parseSymbolicHotKeys(_ raw: [String: Any]) -> [SystemSymbolicHotkey] {
        var results: [SystemSymbolicHotkey] = []
        for (key, value) in raw {
            guard let symbolID = Int(key),
                  let entry = value as? [String: Any] else { continue }
            let enabled = (entry["enabled"] as? Int ?? 0) != 0 || (entry["enabled"] as? Bool ?? false)
            guard enabled,
                  let valueDict = entry["value"] as? [String: Any],
                  let parameters = valueDict["parameters"] as? [Any],
                  parameters.count == 3,
                  let keyCode = parameters[1] as? Int,
                  let mask = parameters[2] as? Int else { continue }
            guard let shortcut = shortcutString(keyCode: keyCode, modifierMask: mask) else { continue }
            results.append(SystemSymbolicHotkey(
                symbolID: symbolID,
                name: knownNames[symbolID] ?? "System shortcut #\(symbolID)",
                shortcut: normalizeShortcut(shortcut),
                enabled: true
            ))
        }
        return results.sorted { ($0.shortcut, $0.symbolID) < ($1.shortcut, $1.symbolID) }
    }

    public static func enabledSystemShortcuts(
        defaults: UserDefaults? = UserDefaults(suiteName: symbolichotkeysSuite)
    ) -> [SystemSymbolicHotkey] {
        guard let raw = defaults?.dictionary(forKey: "AppleSymbolicHotKeys") as? [String: Any] else {
            return []
        }
        return parseSymbolicHotKeys(raw)
    }

    public static func conflicts(
        voiceHotkey: String,
        commandHotkey: String,
        systemShortcuts: [SystemSymbolicHotkey]? = nil
    ) -> [ShortcutConflict] {
        let system = systemShortcuts ?? enabledSystemShortcuts()
        var conflicts: [ShortcutConflict] = []
        for (action, shortcut) in [("Voice", voiceHotkey), ("Command bar", commandHotkey)] {
            let normalized = normalizeShortcut(shortcut)
            guard !normalized.isEmpty else { continue }
            for item in system where item.enabled && item.shortcut == normalized {
                conflicts.append(ShortcutConflict(
                    shortcut: normalized,
                    zeusAction: action,
                    systemOwner: item.name,
                    symbolID: item.symbolID
                ))
            }
        }
        return conflicts
    }
}

/// Resolves the macOS Spotlight symbolic shortcut while avoiding Zeus's own
/// configured global hotkeys. When no safe chord exists (for example Spotlight
/// was borrowed for Zeus's command bar), callers fall back to opening
/// Spotlight.app directly.
public enum SpotlightShortcutResolver {
    public static let spotlightSymbolIDs = [64, 65, 163]
    /// Without 65, which searches in a Finder window instead of opening the panel.
    static let panelSymbolIDs = [64, 163]

    public static func preferredTokens(
        voiceHotkey: String,
        commandHotkey: String,
        systemShortcuts: [SystemSymbolicHotkey]? = nil,
        symbolIDs: [Int] = spotlightSymbolIDs
    ) -> [String]? {
        let system = systemShortcuts ?? ShortcutConflictChecker.enabledSystemShortcuts()
        let zeusChords: Set<String> = [
            ShortcutConflictChecker.normalizeShortcut(voiceHotkey),
            ShortcutConflictChecker.normalizeShortcut(commandHotkey),
        ].filter { !$0.isEmpty }.reduce(into: Set<String>()) { $0.insert($1) }

        for id in symbolIDs {
            guard let item = system.first(where: { $0.symbolID == id && $0.enabled }) else { continue }
            if zeusChords.contains(item.shortcut) { continue }
            return item.shortcut.split(separator: "+").map(String.init)
        }
        return nil
    }

    /// The shortcut that opens the Spotlight panel.
    public static func panelTokens(
        config: ZeusConfig = ConfigStore().load(),
        systemShortcuts: [SystemSymbolicHotkey]? = nil
    ) -> [String]? {
        preferredTokens(
            voiceHotkey: config.voiceHotkey,
            commandHotkey: config.commandHotkey,
            systemShortcuts: systemShortcuts,
            symbolIDs: panelSymbolIDs
        ) ?? (systemShortcuts == nil ? untouchedDefault(
            config: config,
            stored: UserDefaults(suiteName: ShortcutConflictChecker.symbolichotkeysSuite)?.dictionary(forKey: "AppleSymbolicHotKeys") ?? [:]
        ) : nil)
    }

    /// macOS stores a shortcut only once it has been changed, so a missing entry means Cmd+Space still works.
    static func untouchedDefault(config: ZeusConfig, stored: [String: Any]) -> [String]? {
        let shortcut = "cmd+space"
        guard stored["64"] == nil,
              ![config.voiceHotkey, config.commandHotkey].contains(where: { ShortcutConflictChecker.normalizeShortcut($0) == shortcut })
        else { return nil }
        return shortcut.split(separator: "+").map(String.init)
    }
}
