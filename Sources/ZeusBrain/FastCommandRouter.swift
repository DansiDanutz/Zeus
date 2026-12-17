import AppKit
import Foundation
import ZeusCore
import ZeusDesktop

/// Deterministic single-intent local command router (Opensky/Freefall parity) that executes
/// trivial commands like app switching, scrolling, clipboard shortcuts, or overlay clears
/// in 0 ms without a VLM round-trip, while strictly preserving `SafetyGate` evaluation.
public enum FastCommandRouter {
    public static func match(
        goal: String,
        interactionMode: InteractionMode,
        appExists: (String) -> Bool = Self.defaultAppExists
    ) -> DesktopAction? {
        guard interactionMode == .act else { return nil }

        let trimmed = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 96 else { return nil }

        // Reject compound / multi-step instructions so only single trivial intents bypass the VLM.
        if trimmed.contains("\n") || trimmed.contains("\r") ||
            trimmed.contains(",") || trimmed.contains(";") ||
            trimmed.contains("&") || trimmed.contains("->") {
            return nil
        }

        let strippedPunctuation = trimmed
            .trimmingCharacters(in: CharacterSet(charactersIn: ".!?"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = strippedPunctuation
            .lowercased()
            .components(separatedBy: CharacterSet.whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")

        guard !normalized.isEmpty else { return nil }
        if normalized.contains(" and ") || normalized.contains(" then ") {
            return nil
        }

        // App launching / switching ("open <App>", "launch <App>", "switch to <App>")
        for prefix in ["open ", "launch ", "switch to "] {
            if normalized.hasPrefix(prefix) {
                let rawArg = extractSuffix(preservingCaseFrom: strippedPunctuation, prefixWordCount: prefix.split(separator: " ").count)
                let cleanArg = rawArg.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
                let words = cleanArg.split(whereSeparator: \.isWhitespace)
                guard !cleanArg.isEmpty,
                      (1...3).contains(words.count),
                      !cleanArg.contains("://"),
                      !cleanArg.contains("/"),
                      !cleanArg.contains("\\"),
                      !cleanArg.contains(":"),
                      appExists(cleanArg) else {
                    return nil
                }
                return .openApp(name: cleanArg)
            }
        }

        switch normalized {
        case "scroll down", "page down":
            return .scroll(target: nil, deltaX: 0, deltaY: -360)
        case "scroll down more", "scroll down a lot":
            return .scroll(target: nil, deltaX: 0, deltaY: -720)
        case "scroll up", "page up":
            return .scroll(target: nil, deltaX: 0, deltaY: 360)
        case "scroll up more", "scroll up a lot":
            return .scroll(target: nil, deltaX: 0, deltaY: 720)
        case "scroll left":
            return .scroll(target: nil, deltaX: 300, deltaY: 0)
        case "scroll right":
            return .scroll(target: nil, deltaX: -300, deltaY: 0)
        case "copy", "copy that":
            return .hotkey(keys: ["cmd", "c"])
        case "paste":
            return .hotkey(keys: ["cmd", "v"])
        case "undo":
            return .hotkey(keys: ["cmd", "z"])
        case "redo":
            return .hotkey(keys: ["cmd", "shift", "z"])
        case "select all":
            return .hotkey(keys: ["cmd", "a"])
        case "press enter", "hit enter", "press return", "hit return":
            return .hotkey(keys: ["return"])
        case "press escape", "hit escape", "press esc", "hit esc":
            return .hotkey(keys: ["escape"])
        case "clear annotations", "clear highlights", "clear overlay":
            return .clearAnnotations
        default:
            return nil
        }
    }

    public static func defaultAppExists(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if CoreGraphicsInputDriver.locateApplicationURL(named: trimmed) != nil {
            return true
        }
        return NSWorkspace.shared.runningApplications.contains {
            ($0.localizedName ?? "").caseInsensitiveCompare(trimmed) == .orderedSame ||
                ($0.bundleIdentifier ?? "").caseInsensitiveCompare(trimmed) == .orderedSame
        }
    }

    private static func extractSuffix(preservingCaseFrom original: String, prefixWordCount: Int) -> String {
        let tokens = original.split(whereSeparator: \.isWhitespace)
        guard tokens.count > prefixWordCount else { return "" }
        return tokens.dropFirst(prefixWordCount).joined(separator: " ")
    }
}
