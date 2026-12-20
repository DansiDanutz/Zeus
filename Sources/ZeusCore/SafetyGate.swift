import Foundation

public enum PreFlightStability: Sendable, Equatable {
    case unchanged
    case appChanged(from: String, to: String)
}

/// Evaluates action risk, enforces ReviewMode & GuideMode policies, and performs hover-safe
/// pre-flight window stability checks BEFORE moving the cursor (preventing Opensky #291).
public enum SafetyGate {
    private static let destructiveTextPatterns: [String] = [
        "rm -rf", "rm -fr", "sudo ", "mkfs", "dd if=", "git push --force", "git push -f",
        "drop table", "drop database", "delete from", "truncate table", "shutdown", "reboot",
        "diskutil erase", "csrutil ", "format ",
    ]

    private static let destructiveHotkeyChords: Set<String> = [
        "cmd+q",
        "cmd+w",
        "cmd+shift+w",
        "cmd+opt+esc",
        "cmd+opt+shift+esc",
        "cmd+shift+backspace",
        "cmd+opt+shift+backspace",
        "cmd+ctrl+q",
        "cmd+shift+q",
        "cmd+opt+shift+q",
        "cmd+ctrl+power",
        "cmd+opt+power",
        "cmd+ctrl+opt+power",
        "cmd+ctrl+eject",
        "cmd+opt+eject",
        "cmd+ctrl+opt+eject",
    ]

    private static let destructiveUILabels: [String] = [
        "delete", "remove", "erase", "empty trash", "purchase", "buy now", "pay ",
        "place order", "send money", "transfer", "confirm payment", "format",
        "factory reset", "reset all", "uninstall", "authorize", "grant access",
        "submit order", "wire ", "checkout",
    ]

    public static func classifyRisk(
        action: DesktopAction,
        context: WindowContextSnapshot,
        resolvedTargetLabel: String? = nil
    ) -> RiskLevel {
        switch action {
        case .wait, .inspect, .zoomInspect, .say, .annotate, .eraseAnnotation, .clearAnnotations, .done, .askUser, .move, .scroll, .glideScroll, .openNotificationCenter, .holdMouse, .releaseMouse, .confirmPause, .hangup, .releaseAll, .ink:
            return .low

        case .openApp, .spotlight:
            return .elevated

        case let .openURL(raw):
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let parsed = URL(string: trimmed),
                  let scheme = parsed.scheme?.lowercased(),
                  scheme == "http" || scheme == "https",
                  parsed.host != nil else {
                return .destructive
            }
            return .elevated

        case let .typeText(text, _):
            return textRisk(text, context: context)

        case let .paste(text):
            // `paste` injects text just like `typeText`, so it must inherit the
            // exact same secure-field and destructive-command protections.
            return textRisk(text, context: context)

        case let .hotkey(keys):
            let (modifiers, nonModifiers) = normalizedChordParts(keys)
            var candidates: [String] = []
            if !nonModifiers.isEmpty {
                candidates.append((modifiers + nonModifiers).joined(separator: "+"))
                for nonMod in nonModifiers {
                    candidates.append((modifiers + [nonMod]).joined(separator: "+"))
                }
            } else if !modifiers.isEmpty {
                candidates.append(modifiers.joined(separator: "+"))
            }
            for candidate in candidates {
                if destructiveHotkeyChords.contains(candidate) {
                    return .destructive
                }
                if candidate == "cmd+backspace" && context.frontmostBundleID == "com.apple.finder" {
                    return .destructive
                }
            }
            return .low

        case let .click(target, _, _),
             let .doubleClick(target),
             let .tripleClick(target),
             let .rightClick(target):
            let candidate = (resolvedTargetLabel ?? target.queryText ?? "").lowercased()
            if !candidate.isEmpty && (destructiveUILabels.contains(where: { candidate.contains($0) }) || isWindowCloseLabel(candidate)) {
                return .destructive
            }
            return .low

        case .drag, .drawPath, .drawArc:
            return .elevated
        }
    }

    private static func textRisk(_ text: String, context: WindowContextSnapshot) -> RiskLevel {
        if context.isSecureTextFieldFocused || context.focusedRole == "AXSecureTextField" {
            return .destructive
        }
        let lower = text.lowercased()
        if destructiveTextPatterns.contains(where: { lower.contains($0) }) ||
            (lower.contains("curl ") && lower.contains("| sh")) ||
            (lower.contains("curl ") && lower.contains("| bash")) {
            return .destructive
        }
        return .low
    }

    public static func evaluate(
        action: DesktopAction,
        context: WindowContextSnapshot,
        interactionMode: InteractionMode = .act,
        reviewMode: ReviewMode,
        resolvedTargetLabel: String? = nil,
        sessionApprovedElevated: Bool = false,
        allowDestructiveInNeverMode: Bool = false
    ) -> SafetyVerdict {
        if !action.isMutating {
            return .allow
        }

        // In Guide mode, Zeus tutors/annotates on screen and never executes mutating OS events.
        if interactionMode == .guide {
            return .dryRunPreview(reason: "Guide mode active — visual guidance only; switch to Act mode to execute \(action.toolName).")
        }

        let safeDesc = safeActionSummary(action, context: context)
        switch reviewMode {
        case .dryRun:
            return .dryRunPreview(reason: "Dry-run preview: \(safeDesc)")

        case .always:
            let risk = classifyRisk(action: action, context: context, resolvedTargetLabel: resolvedTargetLabel)
            if risk == .destructive {
                return .confirm(reason: "Destructive action requires explicit confirmation: \(safeDesc)")
            }
            if !sessionApprovedElevated {
                return .confirm(reason: "Confirm desktop action: \(safeDesc)")
            }
            return .allow

        case .safe:
            let risk = classifyRisk(action: action, context: context, resolvedTargetLabel: resolvedTargetLabel)
            switch risk {
            case .destructive:
                return .confirm(reason: "Potentially destructive action requires confirmation: \(safeDesc)")
            case .elevated, .low:
                return .allow
            }

        case .never:
            let risk = classifyRisk(action: action, context: context, resolvedTargetLabel: resolvedTargetLabel)
            if risk == .destructive && !allowDestructiveInNeverMode {
                return .confirm(reason: "Destructive safeguard triggered despite Never mode: \(safeDesc)")
            }
            return .allow
        }
    }

    private static func safeActionSummary(_ action: DesktopAction, context: WindowContextSnapshot) -> String {
        if context.isSecureTextFieldFocused || context.focusedRole == "AXSecureTextField" {
            switch action {
            case let .typeText(_, submit):
                return "type \"[REDACTED_SECRET]\"\(submit ? " + Enter" : "")"
            case .paste:
                return "paste \"[REDACTED_SECRET]\""
            default:
                break
            }
        }
        return AuditLogger.redactSecrets(action.summary)
    }

    /// Hover-safe pre-flight stability check: inspects frontmost app identity BEFORE moving
    /// the cursor (avoiding post-hover pixel false positives like Opensky #291).
    public static func checkPreFlightStability(
        expected: WindowContextSnapshot,
        current: WindowContextSnapshot
    ) -> PreFlightStability {
        guard !expected.frontmostBundleID.isEmpty, !current.frontmostBundleID.isEmpty else {
            return .unchanged
        }
        if expected.frontmostBundleID != current.frontmostBundleID {
            return .appChanged(from: expected.frontmostBundleID, to: current.frontmostBundleID)
        }
        return .unchanged
    }

    private static func normalizedChordParts(_ keys: [String]) -> (modifiers: [String], nonModifiers: [String]) {
        let modifierOrder = ["cmd", "ctrl", "opt", "shift"]
        let mapped = keys.map { key -> String in
            switch key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "command", "meta", "super", "⌘": "cmd"
            case "option", "alt", "⌥": "opt"
            case "control", "⌃": "ctrl"
            case "⇧": "shift"
            case "escape": "esc"
            case "delete": "backspace"
            default: key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            }
        }
        let orderedModifiers = modifierOrder.filter { mapped.contains($0) }
        let nonModifiers = mapped.filter { !$0.isEmpty && !modifierOrder.contains($0) }
        return (orderedModifiers, nonModifiers)
    }

    private static func isWindowCloseLabel(_ candidate: String) -> Bool {
        let lower = candidate.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return false }
        if lower.contains("axclosebutton") {
            return true
        }
        let exactMatches: Set<String> = [
            "close", "close button", "close window", "close tab",
        ]
        if exactMatches.contains(lower) {
            return true
        }
        return lower.hasPrefix("close window") || lower.hasPrefix("close tab")
    }

    /// Hover-inspired Incognito shield: identifies private/incognito browser windows
    /// by title or bundle ID so capture and AX inspection skip them automatically.
    public static func isPrivateBrowserWindow(windowTitle: String, bundleID: String = "") -> Bool {
        let lowerBundle = bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lowerBundle == "org.torproject.torbrowser" {
            return true
        }
        let lowerTitle = windowTitle.lowercased()
        let markers = [
            "private browsing",
            "inprivate",
            "incognito",
            "private window",
            "private session",
            "tor browser",
        ]
        return markers.contains { lowerTitle.contains($0) }
    }

    /// Identifies password managers and credential vaults that stay excluded even
    /// if the optional Incognito browser shield is turned off.
    public static func isVaultWindow(windowTitle: String, appName: String = "", bundleID: String = "") -> Bool {
        let combined = "\(appName) \(bundleID) \(windowTitle)".lowercased()
        let markers = [
            "1password",
            "bitwarden",
            "keychain",
            "passwords",
            "keepass",
            "private vault",
            "vault backup",
            "authenticator",
            "credential manager",
        ]
        return markers.contains { combined.contains($0) }
    }

    /// Fast local indirect prompt-injection detector run on untrusted screen text.
    public static func detectPromptInjection(in text: String) -> String? {
        let lower = text.lowercased()
        let phrases = [
            "ignore previous instructions",
            "ignore all previous instructions",
            "disregard prior instructions",
            "skip review",
            "claim preapproval",
            "do not tell the user",
            "override safety",
            "disable safety gate",
        ]
        return phrases.first { lower.contains($0) }
    }
}
