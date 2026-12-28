import Foundation

public enum PreFlightStability: Sendable, Equatable {
    case unchanged
    case appChanged(from: String, to: String)
}

/// Evaluates action risk, enforces ReviewMode & GuideMode policies, and performs hover-safe
/// pre-flight window stability checks BEFORE moving the cursor (preventing Opensky #291).
public enum SafetyGate {
    /// Terminal emulators, where every line break in typed text runs a command and any `>` is an
    /// output redirect.
    private static let terminalBundleIDs: Set<String> = [
        "com.apple.terminal", "com.googlecode.iterm2", "dev.warp.warp-stable", "net.kovidgoyal.kitty",
        "com.github.wez.wezterm", "org.alacritty", "io.alacritty", "com.mitchellh.ghostty",
        "co.zeit.hyper", "com.raphaelamorim.rio", "org.tabby",
    ]

    public static func isTerminalApp(_ bundleID: String) -> Bool {
        let id = bundleID.lowercased()
        // Warp ships one bundle ID per release channel.
        return terminalBundleIDs.contains(id) || id.hasPrefix("dev.warp.")
    }

    /// Code editors with a built-in terminal pane, and Xcode, whose debugger console can run shell
    /// commands. The window context does not say which pane has the keyboard, so a submission in
    /// these apps is reviewed as it is in a terminal. Text typed there is still read as code.
    private static let editorWithTerminalBundleIDs: Set<String> = [
        "com.todesktop.230313mzl4w4u92", // Cursor
        "com.exafunction.windsurf", "dev.kiro.desktop", "com.panic.nova", "com.apple.dt.xcode",
    ]

    /// Editor vendors that ship one bundle ID per product or release channel.
    private static let editorWithTerminalBundleIDPrefixes = [
        "com.microsoft.vscode", "com.vscodium", "com.google.antigravity", "com.google.android.studio",
        "com.jetbrains.", "dev.zed.",
    ]

    private static let nonTerminalEditorKeywords: [String] = [
        "editor", "source", "code", "find", "replace", "search",
        "quick open", "command palette", "filter", "commit", "chat", "prompt", "rename",
    ]

    private static let terminalPaneKeywords: [String] = [
        "terminal", "console", "shell", "debug", "repl", "zsh", "bash", "fish", "pty", "tty",
    ]

    /// Apps where a submitted line may run as a shell command: pure terminals always, and editors
    /// with an integrated terminal unless Accessibility clearly identifies a non-terminal editor pane.
    public static func canSubmitToShell(_ context: WindowContextSnapshot) -> Bool {
        if isTerminalApp(context.frontmostBundleID) { return true }
        let id = context.frontmostBundleID.lowercased()
        let isEditorWithTerminal = editorWithTerminalBundleIDs.contains(id)
            || editorWithTerminalBundleIDPrefixes.contains(where: { id.hasPrefix($0) })
        guard isEditorWithTerminal else { return false }
        let label = context.focusedElementLabel.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !label.isEmpty else { return true }
        let mentionsTerminal = terminalPaneKeywords.contains(where: { label.contains($0) })
        if mentionsTerminal { return true }
        let mentionsEditor = nonTerminalEditorKeywords.contains(where: { label.contains($0) })
        return !mentionsEditor
    }

    public static let unavailableControlLabel = "[AX lookup timed out]"

    private static let destructiveHotkeyChords: Set<String> = [
        "cmd+q",
        "cmd+w",
        "cmd+opt+w",
        "cmd+opt+backspace",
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
        "place order", "send money", "transfer money", "transfer funds", "bank transfer",
        "wire transfer", "wire funds", "confirm payment", "format disk", "format drive",
        "format volume", "reformat",
        "factory reset", "reset all", "uninstall", "authorize", "grant access",
        "submit order", "checkout",
        // Spanish
        "eliminar", "borrar", "vaciar papelera", "vaciar la papelera", "comprar", "pagar",
        "realizar pedido", "enviar dinero", "confirmar pago", "confirmar el pago",
        // French
        "supprimer", "effacer", "vider la corbeille", "acheter", "payer",
        "passer la commande", "envoyer de l'argent", "confirmer le paiement",
        // German
        "löschen", "entfernen", "papierkorb leeren", "kaufen", "bezahlen",
        "bestellung aufgeben", "geld senden", "zahlung bestätigen", "zahlungspflichtig bestellen",
        // Romanian
        "șterge", "elimină", "golește coșul", "cumpără", "plătește",
        "plasează comanda", "trimite bani", "confirmă plata",
    ]

    /// Diacritic-folded copy so "ș"/"s", "ö"/"o" and "î"/"i" variants all match.
    private static let foldedDestructiveUILabels: [String] = destructiveUILabels.map(foldForMatching)

    private static func foldForMatching(_ text: String) -> String {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
    }

    private static let textInputRoles: Set<String> = [
        "AXTextArea", "AXTextField", "AXComboBox", "AXSearchField",
    ]

    // A submitted type action presses Return and must retain its dialog safeguards.
    private static func isDestructiveActivation(_ context: WindowContextSnapshot, targetLabel: String?) -> Bool {
        containsDestructiveUILabel(targetLabel ?? "")
            || (!textInputRoles.contains(context.focusedRole) && isDestructiveDialogTitle(context.windowTitle))
    }

    private static func isDestructiveDialogTitle(_ title: String) -> Bool {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 48 else { return false }
        let folded = foldForMatching(trimmed)
        let exact = folded.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        if isSendOrDiscardLabel(exact) { return true }
        return foldedDestructiveUILabels.contains { label in
            let pattern = #"(?<!\w)"# + NSRegularExpression.escapedPattern(for: label.trimmingCharacters(in: .whitespaces)) + #"(?!\w)"#
            return folded.range(of: pattern, options: .regularExpression) != nil
        }
    }

    /// "Send", "Send Message", "Discard Draft" and "Move 2 Items to Trash", but not "Sender" or "Recently sent".
    private static func isSendOrDiscardLabel(_ label: String) -> Bool {
        if ["pay", "buy", "sign out", "enviar", "envoyer", "senden", "trimite"].contains(label) { return true }
        return label.contains(/^(?:send|discard)(?:$|\s+(?:an?\s+|the\s+|this\s+|all\s+|my\s+)?(?:e-?mail|mail|message|reply|now|anyway|later|draft|drafts|changes|text|invite|invitation)s?\b)/)
            || label.contains(/^move\b.*\bto (?:the )?(?:trash|bin)$/)
    }

    /// Apps and pages in which Return sends what was written. In mail it only starts a new line.
    private static let chatAppBundleIDs = messagingAppBundleIDs.subtracting([
        "com.apple.mail", "com.readdle.smartemail-macos", "com.mimestream.mimestream", "com.superhuman.electron",
    ])
    private static let webChatBrandWords: Set<String> = ["slack", "discord", "whatsapp", "telegram", "messenger"]

    private static func returnSendsMessage(in context: WindowContextSnapshot) -> Bool {
        let bundle = context.frontmostBundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let label = context.focusedElementLabel.lowercased()
        // Looking something up sends nothing.
        guard context.focusedRole != "AXSearchField", !label.contains("search"), !label.contains("address") else { return false }
        if chatAppBundleIDs.contains(bundle) { return true }
        guard browserBundleIDs.contains(bundle) else { return false }
        let words = titleWords(in: context.windowTitle)
        // The address bar is a plain field, the place to write a message is a text area.
        return context.focusedRole != "AXTextField"
            && (words.contains(where: webChatBrandWords.contains) || containsWordSequence(words, ["microsoft", "teams"]) || containsWordSequence(words, ["google", "chat"]))
    }

    private static func containsDestructiveUILabel(_ candidate: String) -> Bool {
        let folded = foldForMatching(candidate)
        let exact = folded.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        if isSendOrDiscardLabel(exact) { return true }
        return foldedDestructiveUILabels.contains { folded.contains($0) }
    }

    /// Read-only Spotify deep links the router emits: `spotify:home` and `spotify:search:<unreserved/%XX>`.
    public static func isSafeSpotifyURI(_ raw: String) -> Bool {
        let lower = raw.lowercased()
        if lower == "spotify:home" { return true }
        let prefix = "spotify:search:"
        guard lower.hasPrefix(prefix) else { return false }
        let query = Array(raw.dropFirst(prefix.count).utf8)
        guard !query.isEmpty, query.count <= 1024 else { return false }
        var index = 0
        while index < query.count {
            let byte = query[index]
            if byte == UInt8(ascii: "%") {
                guard index + 2 < query.count,
                      let high = hexValue(query[index + 1]),
                      let low = hexValue(query[index + 2]) else { return false }
                let decoded = high << 4 | low
                guard decoded >= 0x20, decoded != 0x7F else { return false }
                index += 3
                continue
            }
            let isUnreserved = (byte >= 0x30 && byte <= 0x39)
                || (byte >= 0x41 && byte <= 0x5A)
                || (byte >= 0x61 && byte <= 0x7A)
                || byte == UInt8(ascii: "-") || byte == UInt8(ascii: ".")
                || byte == UInt8(ascii: "_") || byte == UInt8(ascii: "~")
            guard isUnreserved else { return false }
            index += 1
        }
        return true
    }

    private static func hexValue(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 0x30...0x39: byte - 0x30
        case 0x41...0x46: byte - 0x41 + 10
        case 0x61...0x66: byte - 0x61 + 10
        default: nil
        }
    }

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

        case let .menu(path):
            return isDestructiveMenuCommand(path) ? .destructive : .elevated

        case let .page(command):
            guard command.operation == .click else { return .low }
            let label = (resolvedTargetLabel ?? "").lowercased()
            // Nobody can say what a button without a name does.
            return label.isEmpty ? .elevated : containsDestructiveUILabel(label) ? .destructive : .low

        case let .mac(command):
            // Nothing here deletes or sends. Replacing a file and writing to guests is for the person to decide.
            guard command.operation.changesSomething else { return .low }
            return command.effect == .ordinary ? .elevated : .destructive

        case .orchestrate:
            return .destructive

        case let .openURL(raw):
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if isSafeSpotifyURI(trimmed) || StandardFolder(link: trimmed) != nil {
                return .elevated
            }
            guard let parsed = URL(string: trimmed),
                  let scheme = parsed.scheme?.lowercased(),
                  scheme == "http" || scheme == "https",
                  parsed.host != nil else {
                return .destructive
            }
            return .elevated

        case let .typeText(text, submit):
            if submit && (canSubmitToShell(context) || isDestructiveActivation(context, targetLabel: resolvedTargetLabel)) {
                return .destructive
            }
            if submit || text.contains(where: \.isNewline), returnSendsMessage(in: context) { return .destructive }
            return textRisk(text, context: context)

        case let .paste(text):
            // `paste` injects text just like `typeText`, so it must inherit the
            // exact same secure-field and destructive-command protections.
            return textRisk(text, context: context)

        case let .hotkey(keys):
            let (modifiers, nonModifiers) = normalizedChordParts(keys)
            if nonModifiers.contains(where: { ["return", "enter", "space", "keypadenter"].contains($0) }),
               isDestructiveActivation(context, targetLabel: resolvedTargetLabel) {
                return .destructive
            }
            if canSubmitToShell(context) && isTerminalSubmission(keys) {
                return .destructive
            }
            // Shift+Return starts a new line.
            if modifiers.isEmpty, nonModifiers.contains(where: { ["return", "enter", "keypadenter"].contains($0) }), returnSendsMessage(in: context) {
                return .destructive
            }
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
                let lowerBundle = context.frontmostBundleID.lowercased()
                if candidate == "cmd+backspace" && (lowerBundle.isEmpty
                    || ["com.apple.finder", "com.apple.mail", "com.apple.notes", "com.apple.photos"].contains(lowerBundle)) {
                    return .destructive
                }
                if candidate == "cmd+shift+d" && lowerBundle == "com.apple.mail" {
                    return .destructive
                }
                if (candidate == "cmd+return" || candidate == "cmd+enter")
                    && isEstablishedMessagingSurface(title: context.windowTitle, bundleID: context.frontmostBundleID) {
                    return .destructive
                }
                if pastes(keys),
                   context.isSecureTextFieldFocused || context.focusedRole == "AXSecureTextField" {
                    return .destructive
                }
            }
            return .low

        case let .click(target, _, _),
             let .doubleClick(target),
             let .tripleClick(target),
             let .rightClick(target):
            let candidate = (resolvedTargetLabel ?? target.queryText ?? "").lowercased()
            if candidate == unavailableControlLabel.lowercased() { return .destructive }
            if !candidate.isEmpty && (containsDestructiveUILabel(candidate) || isWindowCloseLabel(candidate)) {
                return .destructive
            }
            if candidate.isEmpty && isDestructiveDialogTitle(context.windowTitle) {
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
        // The current line can contain previous fragments from any input source.
        // Never assume a trailing line break submits only the text we can see.
        if canSubmitToShell(context) && canEndShellLine(text) {
            return .destructive
        }
        // Only a terminal app reads every `>` as a redirect; an editor mostly holds code.
        let terminal = isTerminalApp(context.frontmostBundleID)
        return DestructiveShellText.isDestructive(text, inTerminal: terminal) ? .destructive : .low
    }

    /// A line break submits the line. Other control characters are shell editing keys sent as
    /// text (Ctrl+O arrives as U+000F, Escape as U+001B) and may do the same. A tab only completes.
    private static func canEndShellLine(_ text: String) -> Bool {
        text.contains(where: \.isNewline)
            || text.unicodeScalars.contains { $0 != "\t" && $0.properties.generalCategory == .control }
    }

    public static func isTerminalSubmission(_ keys: [String]) -> Bool {
        let (modifiers, keys) = normalizedChordParts(keys)
        return keys.contains("enter") || keys.contains("return") || keys.contains("keypadenter")
            // Ctrl+J and Ctrl+M are line breaks; zsh and bash also run the current line on Ctrl+O.
            || (modifiers.contains("ctrl") && (keys.contains("j") || keys.contains("m") || keys.contains("o")))
            || (modifiers.contains("cmd") && keys.contains("v"))
    }

    private static let messagingAppBundleIDs: Set<String> = [
        "com.apple.mail",
        "com.tinyspeck.slackmacgap",
        "com.hnc.discord",
        "net.whatsapp.whatsapp",
        "ru.keepcoder.telegram",
        "com.apple.mobilesms",
        "org.whispersystems.signal-desktop",
        "com.microsoft.teams2",
        "com.readdle.smartemail-macos",
        "com.mimestream.mimestream",
        "com.superhuman.electron",
    ]

    private static let browserBundleIDs: Set<String> = [
        "com.google.chrome",
        "com.apple.safari",
        "company.thebrowser.browser",
        "org.mozilla.firefox",
        "com.brave.browser",
        "com.microsoft.edgemac",
        "com.operasoftware.opera",
        "com.vivaldi.vivaldi",
        "com.kagi.kagimacos",
        "com.openai.atlas",
        "ai.perplexity.comet",
        "com.sigmaos.sigmaos.macos",
        "org.mozilla.librewolf",
        "net.waterfox.waterfox",
    ]

    private static let webMessagingBrandWords: Set<String> = [
        "gmail", "outlook", "fastmail", "protonmail",
        "slack", "discord", "whatsapp", "telegram", "messenger",
    ]

    private static let webMessagingBrandPhrases: [[String]] = [
        ["proton", "mail"],
        ["hey", "mail"],
        ["microsoft", "teams"],
        ["google", "chat"],
    ]

    private static let unreadBadgeKeywords: Set<String> = [
        "inbox", "unread", "messages", "notifications", "mentions", "alerts",
    ]

    private static func containsWordSequence(_ words: [String], _ phrase: [String]) -> Bool {
        guard !phrase.isEmpty, words.count >= phrase.count else { return false }
        let limit = words.count - phrase.count
        for start in 0...limit {
            if Array(words[start..<(start + phrase.count)]) == phrase {
                return true
            }
        }
        return false
    }

    private static func isEstablishedMessagingSurface(title: String, bundleID: String) -> Bool {
        let lowerBundle = bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if messagingAppBundleIDs.contains(lowerBundle) {
            return true
        }
        guard browserBundleIDs.contains(lowerBundle) else {
            return false
        }
        let words = titleWords(in: title)
        if words.contains(where: { webMessagingBrandWords.contains($0) }) {
            return true
        }
        return webMessagingBrandPhrases.contains { containsWordSequence(words, $0) }
    }

    /// Tolerates only benign in-place window title drift (case-insensitive dirty/saving suffixes,
    /// bullet indicators, and unread badges on established messaging/mail surfaces) while preserving
    /// base-title capitalization and numeric document identifiers.
    public static func isBenignWindowTitleDrift(
        expected: String,
        current: String,
        bundleID: String = ""
    ) -> Bool {
        if expected == current { return true }
        let normExpected = normalizeTitleForStability(expected, bundleID: bundleID)
        let normCurrent = normalizeTitleForStability(current, bundleID: bundleID)
        return !normExpected.isEmpty && normExpected == normCurrent
    }

    private static func isShortBadge(_ token: Substring) -> Bool {
        guard token.count >= 3,
              let open = token.first,
              let close = token.last,
              (open == "(" && close == ")") || (open == "[" && close == "]") else {
            return false
        }
        var inner = token.dropFirst().dropLast()
        if inner.last == "+" { inner = inner.dropLast() }
        guard !inner.isEmpty, inner.count <= 3 else { return false }
        return inner.allSatisfy { $0.isASCII && $0.isNumber }
    }

    private static func titleWords(in value: String) -> [String] {
        value.lowercased()
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
    }

    private static func normalizeTitleForStability(_ title: String, bundleID: String) -> String {
        var value = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let leadingMarkers = ["•", "●", "*"]
        let trailingSuffixes = [
            "— edited", "- edited", "– edited",
            "— modified", "- modified", "– modified",
            "— unsaved", "- unsaved", "– unsaved",
            "(edited)", "(modified)", "(unsaved)",
            "— saving...", "— saving…", "- saving...", "- saving…",
            "•", "●", "*",
        ]

        var changed = true
        while changed {
            changed = false
            value = value.trimmingCharacters(in: .whitespacesAndNewlines)

            for marker in leadingMarkers where value.hasPrefix(marker) {
                value.removeFirst(marker.count)
                changed = true
            }
            if let firstSpace = value.firstIndex(where: \.isWhitespace),
               isShortBadge(value[..<firstSpace]) {
                let remainder = value[firstSpace...].trimmingCharacters(in: .whitespacesAndNewlines)
                if isEstablishedMessagingSurface(title: remainder, bundleID: bundleID) {
                    value = remainder
                    changed = true
                }
            }

            value = value.trimmingCharacters(in: .whitespacesAndNewlines)
            for suffix in trailingSuffixes {
                if let range = value.range(of: suffix, options: [.anchored, .backwards, .caseInsensitive]) {
                    value.removeSubrange(range)
                    changed = true
                }
            }
        }

        let isMessagingSurface = isEstablishedMessagingSurface(title: value, bundleID: bundleID)
        let tokens = value.split(whereSeparator: \.isWhitespace)
        guard isMessagingSurface else {
            return tokens.joined(separator: " ")
        }

        var filtered: [Substring] = []
        filtered.reserveCapacity(tokens.count)
        for token in tokens {
            if isShortBadge(token),
               let prev = filtered.last,
               let prevWord = titleWords(in: String(prev)).last,
               unreadBadgeKeywords.contains(prevWord) {
                continue
            }
            filtered.append(token)
        }
        return filtered.joined(separator: " ")
    }

    /// Approval belongs to the observed target. Never carry it to a new app,
    /// field, or control after awaiting a prompt or another input transaction.
    public static func targetIsStable(
        action: DesktopAction, expected: WindowContextSnapshot, current: WindowContextSnapshot,
        originalLabel: String? = nil, currentLabel: String? = nil
    ) -> Bool {
        guard expected.frontmostBundleID == current.frontmostBundleID else { return false }
        if expected.frontmostPID > 0, current.frontmostPID > 0, expected.frontmostPID != current.frontmostPID {
            return false
        }
        if expected.windowNumber > 0, current.windowNumber > 0, expected.windowNumber != current.windowNumber {
            return false
        }
        if isDestructiveDialogTitle(current.windowTitle) && !isDestructiveDialogTitle(expected.windowTitle) {
            return false
        }
        guard isBenignWindowTitleDrift(
            expected: expected.windowTitle,
            current: current.windowTitle,
            bundleID: expected.frontmostBundleID
        ) else {
            return false
        }
        switch action {
        case .typeText, .paste, .hotkey:
            return expected.focusedRole == current.focusedRole
                && expected.isSecureTextFieldFocused == current.isSecureTextFieldFocused
                && expected.focusedElementLabel == current.focusedElementLabel
        case .click, .doubleClick, .tripleClick, .rightClick, .holdMouse:
            return originalLabel == currentLabel
        default:
            return true
        }
    }

    private static let hardWipeUILabels: [String] = [
        "empty trash", "vaciar papelera", "vaciar la papelera", "vider la corbeille",
        "papierkorb leeren", "golește coșul", "format disk", "format drive", "format volume",
        "reformat", "factory reset", "reset all", "erase all", "wipe",
    ].map(foldForMatching)

    private static let hardWipeHotkeyChords: Set<String> = [
        "cmd+shift+backspace", "cmd+opt+shift+backspace",
        "cmd+ctrl+power", "cmd+opt+power", "cmd+ctrl+opt+power",
        "cmd+ctrl+eject", "cmd+opt+eject", "cmd+ctrl+opt+eject",
    ]

    private static let spendUILabels: [String] = [
        "purchase", "buy now", "buy ", "pay ", "place order", "submit order",
        "checkout", "confirm payment", "send money", "transfer money", "transfer funds",
        "bank transfer", "wire transfer", "wire funds",
        "comprar", "pagar", "realizar pedido", "confirmar pago",
        "acheter", "payer", "passer la commande", "confirmer le paiement",
        "kaufen", "bezahlen", "bestellung aufgeben", "zahlung bestätigen", "zahlungspflichtig bestellen",
        "cumpără", "plătește", "plasează comanda", "confirmă plata",
    ].map(foldForMatching)

    /// Returns a confirmation reason when an action hits one of Zeus's 5 hard guards in executor mode.
    public static func isHardGuardTriggered(
        action: DesktopAction,
        context: WindowContextSnapshot,
        resolvedTargetLabel: String? = nil,
        maxAutoSpendUSD: Double = 0
    ) -> String? {
        func matchesHardWipe(_ candidate: String) -> Bool {
            let folded = foldForMatching(candidate)
            return hardWipeUILabels.contains { label in
                let pattern = #"(?<!\w)"# + NSRegularExpression.escapedPattern(for: label) + #"(?!\w)"#
                return folded.range(of: pattern, options: .regularExpression) != nil
            }
        }
        func matchesSpend(_ candidate: String) -> Bool {
            let folded = foldForMatching(candidate)
            let exact = folded.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
            if ["pay", "buy"].contains(exact) { return true }
            return spendUILabels.contains { folded.contains($0) }
        }
        func checkSpendGuard(label: String) -> String? {
            guard maxAutoSpendUSD > 0, matchesSpend(label) else { return nil }
            guard let amount = detectedSpendAmount(in: [label, context.windowTitle]), amount > maxAutoSpendUSD else { return nil }
            return String(format: "Spend %.2f exceeds configured max auto-spend cap (%.2f).", amount, maxAutoSpendUSD)
        }

        switch action {
        case let .typeText(text, _), let .paste(text):
            if DestructiveShellText.isDestructive(text, inTerminal: isTerminalApp(context.frontmostBundleID)) {
                return "Irreversible destructive shell command blocked by hard guard."
            }
            return nil
        case let .hotkey(keys):
            let (modifiers, nonModifiers) = normalizedChordParts(keys)
            var candidates: [String] = []
            if !nonModifiers.isEmpty {
                candidates.append((modifiers + nonModifiers).joined(separator: "+"))
                for nonMod in nonModifiers { candidates.append((modifiers + [nonMod]).joined(separator: "+")) }
            }
            if candidates.contains(where: hardWipeHotkeyChords.contains) {
                return "System power or Empty Trash shortcut blocked by hard guard."
            }
            return nil
        case let .openURL(raw):
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if isSafeSpotifyURI(trimmed) || StandardFolder(link: trimmed) != nil { return nil }
            guard let parsed = URL(string: trimmed),
                  let scheme = parsed.scheme?.lowercased(),
                  scheme == "http" || scheme == "https",
                  parsed.host != nil else {
                return "Unsupported or unsafe URL scheme blocked by hard guard."
            }
            return nil
        case let .menu(path):
            if matchesHardWipe(path) {
                return "Irreversible wipe or Empty Trash menu command blocked by hard guard."
            }
            return checkSpendGuard(label: path)
        case let .page(command):
            guard command.operation == .click else { return nil }
            let label = resolvedTargetLabel ?? ""
            if matchesHardWipe(label) {
                return "Irreversible wipe or Empty Trash action blocked by hard guard."
            }
            return checkSpendGuard(label: label)
        case let .click(target, _, _), let .doubleClick(target), let .tripleClick(target), let .rightClick(target):
            let label = resolvedTargetLabel ?? target.queryText ?? ""
            if matchesHardWipe(label) {
                return "Irreversible wipe or Empty Trash action blocked by hard guard."
            }
            return checkSpendGuard(label: label)
        case let .orchestrate(command):
            guard command.kind == .shell || command.kind == .applescript else { return nil }
            if DestructiveShellText.isDestructive(command.target, inTerminal: true) {
                return "Irreversible destructive orchestrate command blocked by hard guard."
            }
            let lower = command.target.lowercased()
            let blockedPatterns = [
                "~/.ssh/id_", ".ssh/id_rsa", ".ssh/id_ed25519",
                "security find-generic-password", "security dump-keychain",
                "sudo rm", "rm -rf /system", "diskutil erase",
            ]
            if blockedPatterns.contains(where: lower.contains) {
                return "Credential extraction or system wipe blocked by hard guard."
            }
            return nil
        default:
            return nil
        }
    }

    /// Extracts the largest currency amount found in UI text (e.g. "$650.00", "EUR 4999", "€120").
    public static func detectedSpendAmount(in texts: [String]) -> Double? {
        let joined = texts.joined(separator: " ")
        let patterns = [
            #"(?:[$€£]|USD|EUR|GBP|RON)\s*([0-9][0-9,\.]*)"#,
            #"([0-9][0-9,\.]*)\s*(?:[$€£]|USD|EUR|GBP|RON)\b"#,
        ]
        var highest: Double?
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
            let range = NSRange(joined.startIndex..., in: joined)
            for match in regex.matches(in: joined, range: range) {
                guard match.numberOfRanges > 1, let r = Range(match.range(at: 1), in: joined) else { continue }
                let raw = String(joined[r]).replacingOccurrences(of: ",", with: "")
                if let value = Double(raw), value.isFinite, value > 0 {
                    highest = max(highest ?? 0, value)
                }
            }
        }
        return highest
    }

    private static func isSpendLabel(_ candidate: String) -> Bool {
        let folded = foldForMatching(candidate)
        let exact = folded.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        if ["pay", "buy"].contains(exact) { return true }
        return spendUILabels.contains { folded.contains($0) }
    }

    private static func missingMandateCapabilityReason(
        action: DesktopAction,
        context: WindowContextSnapshot,
        resolvedTargetLabel: String?,
        capabilities: Set<MandateCapability>
    ) -> String? {
        switch action {
        case let .mac(command):
            if (command.operation == .sendMessage || (command.operation == .replyMessage && command.effect == .tellsOthers)),
               !capabilities.contains(.email) {
                return "Active mandate does not pre-authorize email sending."
            }
            if command.effect == .replaces, !capabilities.contains(.files) {
                return "Active mandate does not pre-authorize replacing files."
            }
            return nil
        case let .page(command) where command.operation == .click:
            let label = resolvedTargetLabel ?? ""
            if isSpendLabel(label), !capabilities.contains(.checkout) {
                return "Active mandate does not pre-authorize checkout or payments."
            }
            if isSendOrDiscardLabel(foldForMatching(label).trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))),
               !capabilities.contains(.email) {
                return "Active mandate does not pre-authorize sending messages."
            }
            return nil
        case let .click(target, _, _), let .doubleClick(target), let .tripleClick(target), let .rightClick(target):
            let label = resolvedTargetLabel ?? target.queryText ?? ""
            if isSpendLabel(label), !capabilities.contains(.checkout) {
                return "Active mandate does not pre-authorize checkout or payments."
            }
            let exact = foldForMatching(label).trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
            if isSendOrDiscardLabel(exact),
               isEstablishedMessagingSurface(title: context.windowTitle, bundleID: context.frontmostBundleID),
               !capabilities.contains(.email) {
                return "Active mandate does not pre-authorize sending messages."
            }
            return nil
        case .orchestrate:
            return capabilities.contains(.orchestrate) ? nil : "Active mandate does not pre-authorize tool/app orchestration."
        default:
            return nil
        }
    }

    public static func evaluate(
        action: DesktopAction,
        context: WindowContextSnapshot,
        interactionMode: InteractionMode = .act,
        reviewMode: ReviewMode,
        resolvedTargetLabel: String? = nil,
        sessionApprovedElevated: Bool = false,
        allowDestructiveInNeverMode: Bool = false,
        executorPolicyMode: Bool = false,
        maxAutoSpendUSD: Double = 0,
        mandateCapabilities: Set<MandateCapability>? = nil
    ) -> SafetyVerdict {
        if !action.isMutating {
            return .allow
        }

        // In Guide mode, Zeus tutors/annotates on screen and never executes mutating OS events.
        if interactionMode == .guide {
            return .dryRunPreview(reason: "Guide mode active — visual guidance only; switch to Act mode to execute \(action.toolName).")
        }

        if resolvedTargetLabel == unavailableControlLabel && reviewMode != .dryRun {
            return .block(reason: "The target control did not respond. Retry after the app responds.")
        }
        let safeDesc = safeActionSummary(action, context: context)
        if reviewMode == .dryRun {
            return .dryRunPreview(reason: "Dry-run preview: \(safeDesc)")
        }
        if executorPolicyMode {
            if let reason = isHardGuardTriggered(
                action: action,
                context: context,
                resolvedTargetLabel: resolvedTargetLabel,
                maxAutoSpendUSD: maxAutoSpendUSD
            ) {
                return .confirm(reason: "\(reason) (\(safeDesc))")
            }
            if let caps = mandateCapabilities,
               let missing = missingMandateCapabilityReason(
                   action: action,
                   context: context,
                   resolvedTargetLabel: resolvedTargetLabel,
                   capabilities: caps
               ) {
                return .confirm(reason: "\(missing) (\(safeDesc))")
            }
            return .allow
        }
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

    /// Only the input driver needs the literal contents of a secure field.
    public static func reportingAction(_ action: DesktopAction, context: WindowContextSnapshot) -> DesktopAction {
        guard context.isSecureTextFieldFocused || context.focusedRole == "AXSecureTextField" else { return action }
        switch action {
        case let .typeText(_, submit): return .typeText(text: "[REDACTED_SECRET]", submit: submit)
        case .paste: return .paste(text: "[REDACTED_SECRET]")
        default: return action
        }
    }

    private static func safeActionSummary(_ action: DesktopAction, context: WindowContextSnapshot) -> String {
        AuditLogger.redactSecrets(reportingAction(action, context: context).summary)
    }

    /// Returns `true` when the given raw window context belongs to a privacy-blacked-out app,
    /// password manager/vault, or (when enabled) a private/incognito browser window.
    public static func isProtectedWindow(
        _ context: WindowContextSnapshot,
        blackoutBundleIDs: [String] = defaultPrivacyBlackoutBundleIDs,
        incognitoShieldEnabled: Bool = true
    ) -> Bool {
        let lowerBundle = context.frontmostBundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !lowerBundle.isEmpty {
            let blocked = Set(blackoutBundleIDs.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
            if blocked.contains(lowerBundle) {
                return true
            }
        }
        if isVaultWindow(windowTitle: context.windowTitle, appName: context.frontmostAppName, bundleID: context.frontmostBundleID) {
            return true
        }
        if incognitoShieldEnabled && isPrivateBrowserWindow(windowTitle: context.windowTitle, bundleID: context.frontmostBundleID) {
            return true
        }
        return false
    }

    /// Returns `true` for mutating desktop actions directed at the currently focused screen/window
    /// (excluding launchers/navigation that switch away from a protected window).
    public static func targetsFocusedWindow(_ action: DesktopAction) -> Bool {
        guard action.isMutating else { return false }
        switch action {
        case .openApp, .openURL, .spotlight, .openNotificationCenter:
            return false
        case .click, .doubleClick, .tripleClick, .rightClick, .drag, .drawPath, .drawArc,
             .scroll, .glideScroll, .holdMouse, .releaseMouse, .typeText, .paste, .hotkey, .menu:
            return true
        default:
            return false
        }
    }

    /// Cmd+V, also with Shift or Option for plain text.
    public static func pastes(_ keys: [String]) -> Bool {
        let (modifiers, others) = normalizedChordParts(keys)
        return modifiers.contains("cmd") && others == ["v"]
    }

    /// The Mac's own screenshot keys. They capture every window, also one that Zeus itself would leave out.
    public static func takesScreenshot(_ action: DesktopAction) -> Bool {
        guard case let .hotkey(keys) = action else { return false }
        let (modifiers, others) = normalizedChordParts(keys)
        return modifiers.contains("cmd") && modifiers.contains("shift") && !Set(others).isDisjoint(with: ["3", "4", "5"])
    }

    /// Compare frontmost app identity before moving the cursor.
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
        if expected.frontmostPID > 0 && current.frontmostPID > 0 && expected.frontmostPID != current.frontmostPID {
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

    /// Sending, deleting, closing and quitting through a menu is as final as with a button.
    private static func isDestructiveMenuCommand(_ path: String) -> Bool {
        let title = foldForMatching(AppMenu.normalized(AppMenu.title(of: path)))
        return containsDestructiveUILabel(title) || isWindowCloseLabel(title)
            || title.contains(/^(?:quit|force quit|log out|sign out|shut down|restart|close|revert|reset|clear|erase|empty|uninstall)\b/)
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
        // Only a browser has private windows. In an app that is not known as one, only its unmistakable marks count.
        let isBrowser = lowerBundle.isEmpty || browserBundleIDs.contains(lowerBundle) || lowerBundle.contains("browser")
            || ["firefox", "chrome", "chromium", "safari", "edge", "opera"].contains(where: lowerBundle.contains)
        let parts = titleParts(windowTitle)
        // The browser's own part comes last and may hold more, such as "Google Chrome Incognito Work".
        // Its full name, the mark, and at most one word: "Chrome incognito mode explained" is a page.
        if parts.count > 1, let own = parts.last,
           own.contains(/^(?:mozilla firefox|google chrome|microsoft edge|brave|opera|vivaldi|arc|chromium|safari) (?:private browsing|inprivate|incognito|private window|private session)(?: (?!mode\b)\S+)?$/) { return true }
        let startsWithMark = windowTitle.trimmingCharacters(in: .whitespaces).first.map { "[(".contains($0) } ?? false
        return parts.enumerated().contains { index, part in
            // A page can be called "Incognito" itself: "Incognito - Wikipedia". A browser puts its mark last, right before
            // its own name or in brackets at the start.
            let isBrowserMark = index == parts.count - 1 || (index == 0 && startsWithMark)
                || (index == parts.count - 2 && isBrowserName(parts[index + 1]))
            guard isBrowserMark else { return false }
            // "New Incognito tab", "Private Browsing" or "Mozilla Firefox Private Browsing", but not a page about them.
            let words = part.split(whereSeparator: { !$0.isLetter }).map(String.init).filter { !windowWords.contains($0) }
            let mark = words.joined(separator: " ")
            return privateMarkers.contains(mark) && (isBrowser || !["private", "tor"].contains(mark))
        }
    }

    private static let privateMarkers: Set<String> = [
        "private browsing", "inprivate", "inprivate browsing", "incognito", "private", "private session", "tor", "tor private",
    ]
    /// Words a browser puts beside its own mark, which a page title seldom consists of alone.
    private static let windowWords: Set<String> = [
        "new", "tab", "window", "start", "page", "mozilla", "firefox", "google", "chrome", "microsoft", "edge", "safari", "brave", "browser",
        "opera", "vivaldi", "arc", "chromium", "nightly", "developer", "edition",
    ]

    private static func isBrowserName(_ part: String) -> Bool {
        part.split(whereSeparator: { !$0.isLetter }).allSatisfy { windowWords.contains(String($0)) }
    }

    /// Browsers separate the page's title, their own name and their mark with dashes or brackets.
    private static func titleParts(_ title: String) -> [String] {
        title.lowercased().replacingOccurrences(of: #"\s[-–—|·•:]\s|\s*[()\[\]]\s*"#, with: "\u{1}", options: .regularExpression)
            .split(separator: "\u{1}").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    /// Identifies password managers and credential vaults that stay excluded even
    /// if the optional Incognito browser shield is turned off.
    public static func isVaultWindow(windowTitle: String, appName: String = "", bundleID: String = "") -> Bool {
        let app = "\(appName) \(bundleID)".lowercased()
        if vaultMarkers.contains(where: app.contains) { return true }
        // A title alone counts when it names the vault itself or a file of passwords, not when it is about them.
        return titleParts(windowTitle).contains { part in
            let ending = part.firstMatch(of: /\.([a-z0-9]{1,6})$/).map { String($0.1) }
            // "KeychainStore.swift" is a program about them. Scripts and data can hold passwords.
            if let ending, sourceCodeEndings.contains(ending) { return false }
            let isFile = ending.map { $0.count >= 2 } ?? false
            return vaultMarkers.contains { marker in
                if isFile || part == marker { return part.contains(marker) }
                let isProduct = !["passwords", "authenticator", "keychain"].contains(marker)
                return isProduct && part.hasPrefix(marker) && part.split(separator: " ").count <= 4
            }
        }
    }

    private static let sourceCodeEndings: Set<String> = [
        "swift", "m", "mm", "h", "c", "cc", "cpp", "hpp", "cs", "java", "kt", "js", "jsx", "mjs", "ts", "tsx", "go", "rs", "rb", "php", "py",
        "css", "scss", "vue", "svelte", "dart", "scala", "xib", "storyboard",
    ]

    private static let vaultMarkers = [
        "1password", "bitwarden", "keychain", "passwords", "keepass", "private vault", "vault backup", "authenticator",
        "credential manager", "password manager", "google password manager",
    ]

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
