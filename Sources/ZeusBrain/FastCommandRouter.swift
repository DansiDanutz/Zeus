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

        let trimmed = withoutPoliteWords(goal.trimmingCharacters(in: .whitespacesAndNewlines))
        // A single-token URL is one intent even when it carries `&` or `,` in its query.
        if let url = matchURL(trimmed) {
            return .openURL(url: url)
        }
        guard !trimmed.isEmpty, trimmed.count <= maxGoalLength, !isCompound(trimmed) else { return nil }

        let phrase = stripTerminalPunctuation(trimmed)
        let normalized = normalize(phrase)
        guard !normalized.isEmpty else { return nil }

        // Exact phrases win over app launching so "open a new tab" is not read as an app name.
        if let instant = instantCommands[normalized] {
            return instant
        }
        if let counted = matchCounted(normalized) {
            return counted
        }
        if let translated = matchTranslated(normalized, appExists: appExists) {
            return translated
        }

        // Zero-AI direct site & search URLs (e.g. "search YouTube for lo-fi", "open GitHub").
        if let siteAction = DirectSiteRouter.match(phrase) {
            return siteAction
        }

        // Skydive `spotlight "query"` parity: deterministic global search.
        for prefix in ["spotlight ", "search spotlight for ", "open spotlight and search for "] where normalized.hasPrefix(prefix) {
            let query = extractSuffix(preservingCaseFrom: phrase, prefixWordCount: prefix.split(separator: " ").count)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            if !query.isEmpty, query.count <= 400 {
                return .spotlight(query: query)
            }
        }

        // App launching / switching ("open <App>", "launch <App>", "switch to <App>")
        for prefix in ["open ", "launch ", "switch to "] where normalized.hasPrefix(prefix) {
            let rawArg = extractSuffix(preservingCaseFrom: phrase, prefixWordCount: prefix.split(separator: " ").count)
            if let app = matchApp(rawArg, appExists: appExists) { return app }
            guard prefix == "open ", let folder = StandardFolder(spokenName: rawArg) else { return nil }
            return .openURL(url: folder.url.absoluteString)
        }
        return nil
    }

    /// True when `goal` is done on this Mac at once, so that nothing needs to be prepared with an AI.
    public static func isInstant(_ goal: String, interactionMode: InteractionMode) -> Bool {
        NumberedControls.command(in: goal) != nil || PointerCommand(goal, interactionMode: interactionMode) != nil
            || match(goal: goal, interactionMode: interactionMode) != nil
    }

    /// The request without polite words and end punctuation; empty when it holds more than one step.
    static func singlePhrase(_ goal: String) -> String {
        let text = withoutPoliteWords(goal.trimmingCharacters(in: .whitespacesAndNewlines))
        return isCompound(text) ? "" : stripTerminalPunctuation(text)
    }

    /// "Hey Zeus, can you open Chrome, please?" asks for the same as "open Chrome".
    private static func withoutPoliteWords(_ text: String) -> String {
        text.replacing(/^(?:(?:hey|hi|ok|okay)\s+)?zeus\b[\s,.!:]*/.ignoresCase(), with: "", maxReplacements: 1)
            .replacing(/^(?:please[\s,]+)?(?:(?:can|could|would|will)\s+you\s+)?(?:please[\s,]+)?/.ignoresCase(), with: "", maxReplacements: 1)
            .replacing(/[\s,]+please(?<end>[.!?]*)$/.ignoresCase()) { $0.output.end }
    }

    /// "scroll down 400" and "switch to tab 3".
    private static func matchCounted(_ normalized: String) -> DesktopAction? {
        if let match = normalized.wholeMatch(of: /(?:switch to|go to|open) tab ([1-8])/) {
            return .hotkey(keys: ["cmd", String(match.1)])
        }
        guard let match = normalized.wholeMatch(of: /scroll (up|down)(?: by)? (\d{1,4})/),
              let amount = Double(match.2), (1...maxScrollAmount).contains(amount) else { return nil }
        return .scroll(target: nil, deltaX: 0, deltaY: match.1 == "down" ? -amount : amount)
    }

    private static func matchTranslated(_ normalized: String, appExists: (String) -> Bool) -> DesktopAction? {
        switch translatedCommands[normalized] {
        case .scrollDown: instantCommands["scroll down"]
        case .scrollUp: instantCommands["scroll up"]
        case .openCalculator: matchApp("Calculator", appExists: appExists)
        case .openBrowser: matchApp("browser", appExists: appExists)
        case nil: nil
        }
    }

    /// Superset of `match` that also uses the live window: typing into the already-focused text
    /// field, and clicking or highlighting a control that exactly one Accessibility element names.
    public static func matchContextual(
        goal: String,
        interactionMode: InteractionMode,
        windowContext: WindowContextSnapshot,
        elements: [UIElementSummary],
        appExists: (String) -> Bool = Self.defaultAppExists
    ) -> DesktopAction? {
        if let action = match(goal: goal, interactionMode: interactionMode, appExists: appExists) {
            return action
        }

        let trimmed = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= maxTypedGoalLength,
              !trimmed.contains(where: \.isNewline) else { return nil }

        if interactionMode == .act, let typed = matchTyping(trimmed, windowContext: windowContext) {
            return typed
        }
        guard trimmed.count <= maxGoalLength, !isCompound(trimmed) else { return nil }

        let normalized = normalize(stripTerminalPunctuation(trimmed))
        if let targetIntent = contextualTargetPrefix(in: normalized, interactionMode: interactionMode) {
            if let element = uniqueElement(named: targetIntent.rawTarget, in: elements) {
                if targetIntent.isPoint {
                    return .annotate(
                        target: .elementID(element.elementID),
                        style: .circle,
                        label: element.bestLabel,
                        durationSeconds: nil
                    )
                }
                return .click(target: .elementID(element.elementID), button: .left, clicks: 1)
            }

            if let ranked = SemanticTargetResolver.rankAX(
                query: targetIntent.rawTarget,
                in: elements,
                threshold: 0.85
            ), let elemID = ranked.target.elementID, (ranked.isOrdinal || ranked.scoreMargin >= 0.25) {
                if targetIntent.isPoint {
                    return .annotate(
                        target: .elementID(elemID),
                        style: .circle,
                        label: ranked.target.label,
                        durationSeconds: nil
                    )
                }
                return .click(target: .elementID(elemID), button: .left, clicks: 1)
            }
        }
        return nil
    }

    /// True when `goal` is a single non-compound click/tap/press or point/highlight request
    /// eligible for local exact-OCR resolution when AX had no unambiguous element hit.
    public static func looksLikeSingleTargetClickOrPoint(
        _ goal: String,
        interactionMode: InteractionMode = .act
    ) -> Bool {
        let trimmed = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= maxGoalLength, !isCompound(trimmed) else {
            return false
        }
        let normalized = normalize(stripTerminalPunctuation(trimmed))
        return contextualTargetPrefix(in: normalized, interactionMode: interactionMode) != nil
    }

    /// Resolves single-intent click/tap or point/highlight goals using an exact, unambiguous
    /// single hit from local Vision OCR without sending the screenshot to a remote VLM.
    public static func matchContextualOCR(
        goal: String,
        interactionMode: InteractionMode,
        ocrItems: [OCRTextItem]
    ) -> DesktopAction? {
        guard !ocrItems.isEmpty else { return nil }
        let trimmed = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= maxGoalLength, !isCompound(trimmed) else {
            return nil
        }
        let normalized = normalize(stripTerminalPunctuation(trimmed))
        guard let targetIntent = contextualTargetPrefix(in: normalized, interactionMode: interactionMode),
              let hit = uniqueOCRItem(named: targetIntent.rawTarget, in: ocrItems) else {
            return nil
        }
        let point = ActionTarget.point(PointSpec(x: hit.normalizedCenterX, y: hit.normalizedCenterY, unit: .unit01))
        if targetIntent.isPoint {
            return .annotate(target: point, style: .circle, label: hit.text, durationSeconds: nil)
        }
        return .click(target: point, button: .left, clicks: 1)
    }

    /// Resolves a single-target intent using a verified high-confidence `LearnedUIAnchor` whose
    /// normalized position still matches a live Accessibility element or OCR text nearby.
    public static func matchVerifiedAnchor(
        goal: String,
        interactionMode: InteractionMode,
        windowContext: WindowContextSnapshot,
        geometry: DisplayGeometry,
        learningStore: SelfLearningStore,
        elements: [UIElementSummary],
        ocrItems: [OCRTextItem]
    ) -> DesktopAction? {
        let trimmed = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= maxGoalLength, !isCompound(trimmed) else {
            return nil
        }
        let normalized = normalize(stripTerminalPunctuation(trimmed))
        guard let targetIntent = contextualTargetPrefix(in: normalized, interactionMode: interactionMode),
              let anchor = learningStore.bestVerifiedAnchor(
                  matchingLabel: targetIntent.rawTarget,
                  appBundleID: windowContext.frontmostBundleID
              ) else {
            return nil
        }

        let targetWords = SelfLearningStore.tokenize(targetIntent.rawTarget)
        let logicalWidth = max(1.0, geometry.logicalWidth)
        let logicalHeight = max(1.0, geometry.logicalHeight)

        if let elem = elements.first(where: { el in
            let elNormX = el.frameWidth > 0 && logicalWidth > 1
                ? ((el.logicalCenterX - geometry.logicalOriginX) / logicalWidth) * 1000.0
                : el.normalizedCenterX
            let elNormY = el.frameHeight > 0 && logicalHeight > 1
                ? ((el.logicalCenterY - geometry.logicalOriginY) / logicalHeight) * 1000.0
                : el.normalizedCenterY
            let dist = hypot(elNormX - anchor.normalizedX, elNormY - anchor.normalizedY)
            guard dist <= 60.0 else { return false }
            let elWords = SelfLearningStore.tokenize(el.bestLabel)
            return !targetWords.isDisjoint(with: elWords)
        }) {
            let normX = elem.frameWidth > 0 && logicalWidth > 1
                ? ((elem.logicalCenterX - geometry.logicalOriginX) / logicalWidth) * 1000.0
                : elem.normalizedCenterX
            let normY = elem.frameHeight > 0 && logicalHeight > 1
                ? ((elem.logicalCenterY - geometry.logicalOriginY) / logicalHeight) * 1000.0
                : elem.normalizedCenterY
            let pt = ActionTarget.point(PointSpec(x: normX, y: normY, unit: .grid1000))
            if targetIntent.isPoint {
                return .annotate(target: pt, style: .circle, label: elem.bestLabel, durationSeconds: nil)
            }
            return .click(target: pt, button: .left, clicks: 1)
        }

        if let ocr = ocrItems.first(where: { item in
            guard item.confidence > 0 else { return false }
            let ocrX = item.normalizedCenterX * 1000.0
            let ocrY = item.normalizedCenterY * 1000.0
            let dist = hypot(ocrX - anchor.normalizedX, ocrY - anchor.normalizedY)
            guard dist <= 60.0 else { return false }
            let itemWords = SelfLearningStore.tokenize(item.text)
            return !targetWords.isDisjoint(with: itemWords)
        }) {
            let pt = ActionTarget.point(PointSpec(x: ocr.normalizedCenterX, y: ocr.normalizedCenterY, unit: .unit01))
            if targetIntent.isPoint {
                return .annotate(target: pt, style: .circle, label: ocr.text, durationSeconds: nil)
            }
            return .click(target: pt, button: .left, clicks: 1)
        }

        return nil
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

    // MARK: - Tables

    private static let maxGoalLength = 96
    private static let maxScrollAmount = 3_000.0

    private enum TranslatedCommand { case scrollDown, scrollUp, openCalculator, openBrowser }

    private static let translatedCommands: [String: TranslatedCommand] = {
        let table: [([String], TranslatedCommand)] = [
            (TranslatedCommands.scrollDown, .scrollDown), (TranslatedCommands.scrollUp, .scrollUp),
            (TranslatedCommands.openCalculator, .openCalculator), (TranslatedCommands.openBrowser, .openBrowser),
        ]
        return Dictionary(table.flatMap { phrases, command in phrases.map { ($0, command) } }, uniquingKeysWith: { first, _ in first })
    }()

    private static let maxTypedGoalLength = 400
    private static let maxURLGoalLength = 2_048

    private static let appAliases: [String: String] = [
        "browser": "Safari",
        "files": "Finder",
        "settings": "System Settings",
        "chrome": "Google Chrome",
        "vscode": "Visual Studio Code",
        "vs code": "Visual Studio Code",
        "t3": "T3 Code",
        "t3 code": "T3 Code",
        "notes": "Notes",
        "terminal": "Terminal",
        "textedit": "TextEdit",
        "notepad": "TextEdit",
    ]

    private static let instantCommands: [String: DesktopAction] = {
        let table: [([String], DesktopAction)] = [
            (["scroll down", "page down"], .scroll(target: nil, deltaX: 0, deltaY: -360)),
            (["scroll down more", "scroll down a lot"], .scroll(target: nil, deltaX: 0, deltaY: -720)),
            (["scroll up", "page up"], .scroll(target: nil, deltaX: 0, deltaY: 360)),
            (["scroll up more", "scroll up a lot"], .scroll(target: nil, deltaX: 0, deltaY: 720)),
            (["scroll down a bit", "scroll down a little"], .scroll(target: nil, deltaX: 0, deltaY: -180)),
            (["scroll up a bit", "scroll up a little"], .scroll(target: nil, deltaX: 0, deltaY: 180)),
            (["scroll left"], .scroll(target: nil, deltaX: 300, deltaY: 0)),
            (["scroll right"], .scroll(target: nil, deltaX: -300, deltaY: 0)),
            (["scroll to top", "scroll to the top", "go to top"], .hotkey(keys: ["cmd", "up"])),
            (["scroll to bottom", "scroll to the bottom", "go to bottom"], .hotkey(keys: ["cmd", "down"])),
            (["copy", "copy that", "copy selection", "copy the selection"], .hotkey(keys: ["cmd", "c"])),
            (["cut", "cut that"], .hotkey(keys: ["cmd", "x"])),
            (["paste"], .hotkey(keys: ["cmd", "v"])),
            (["undo"], .hotkey(keys: ["cmd", "z"])),
            (["redo"], .hotkey(keys: ["cmd", "shift", "z"])),
            (["select all"], .hotkey(keys: ["cmd", "a"])),
            (["save"], .hotkey(keys: ["cmd", "s"])),
            (["find", "find on page", "find on the page"], .hotkey(keys: ["cmd", "f"])),
            (["back", "go back"], .hotkey(keys: ["cmd", "["])),
            (["forward", "go forward"], .hotkey(keys: ["cmd", "]"])),
            (["reload", "refresh", "reload page", "refresh page", "reload the page", "refresh the page"],
             .hotkey(keys: ["cmd", "r"])),
            (["new tab", "open new tab", "open a new tab"], .hotkey(keys: ["cmd", "t"])),
            (["next tab", "go to the next tab", "go to next tab", "switch to the next tab"], .hotkey(keys: ["ctrl", "tab"])),
            (["previous tab", "prev tab", "go to the previous tab", "go to previous tab", "switch to the previous tab"], .hotkey(keys: ["ctrl", "shift", "tab"])),
            (["next desktop", "next space", "space right", "switch desktop right", "move to space right", "go to next desktop"],
             .hotkey(keys: ["ctrl", "right"])),
            (["previous desktop", "prev desktop", "previous space", "space left", "switch desktop left", "move to space left", "go to previous desktop"],
             .hotkey(keys: ["ctrl", "left"])),
            // Browsers use 9 for the last tab, however many there are.
            (["last tab", "go to the last tab", "switch to the last tab"], .hotkey(keys: ["cmd", "9"])),
            (["start of line", "start of the line", "go to the start of the line"], .hotkey(keys: ["cmd", "left"])),
            (["end of line", "end of the line", "go to the end of the line"], .hotkey(keys: ["cmd", "right"])),
            (["select previous word", "select the previous word"], .hotkey(keys: ["shift", "alt", "left"])),
            (["select next word", "select the next word"], .hotkey(keys: ["shift", "alt", "right"])),
            (["select to the start of the line"], .hotkey(keys: ["shift", "cmd", "left"])),
            (["select to the end of the line"], .hotkey(keys: ["shift", "cmd", "right"])),
            (["bold the selection", "make the selection bold"], .hotkey(keys: ["cmd", "b"])),
            (["italicize the selection", "make the selection italic"], .hotkey(keys: ["cmd", "i"])),
            (["underline the selection"], .hotkey(keys: ["cmd", "u"])),
            (["press the left arrow key", "press left arrow", "left arrow"], .hotkey(keys: ["left"])),
            (["press the right arrow key", "press right arrow", "right arrow"], .hotkey(keys: ["right"])),
            (["press the up arrow key", "press up arrow", "up arrow"], .hotkey(keys: ["up"])),
            (["press the down arrow key", "press down arrow", "down arrow"], .hotkey(keys: ["down"])),
            (["reopen tab", "reopen closed tab"], .hotkey(keys: ["cmd", "shift", "t"])),
            (["address bar", "focus address bar"], .hotkey(keys: ["cmd", "l"])),
            (["zoom in"], .hotkey(keys: ["cmd", "="])),
            (["zoom out"], .hotkey(keys: ["cmd", "-"])),
            (["reset zoom", "actual size"], .hotkey(keys: ["cmd", "0"])),
            (["new window", "open new window", "open a new window"], .hotkey(keys: ["cmd", "n"])),
            (["press enter", "hit enter", "press return", "hit return"], .hotkey(keys: ["return"])),
            (["press escape", "hit escape", "press esc", "hit esc"], .hotkey(keys: ["escape"])),
            (["switch apps", "switch app", "previous app", "last app", "go to the previous app"], .hotkey(keys: ["cmd", "tab"])),
            (["copy a screenshot", "screenshot to clipboard", "screenshot to the clipboard", "take a screenshot to the clipboard"],
             .hotkey(keys: ["ctrl", "shift", "cmd", "3"])),
            (["screenshot", "take a screenshot", "capture screen", "take screenshot"], .inspect(reason: "screenshot")),
            (["hang up", "hangup", "end voice", "stop listening", "end the call"], .hangup),
            (["release all", "release keys", "release everything"], .releaseAll),
            (["clear", "clear screen", "clear drawings", "clear annotations", "clear highlights", "clear overlay"],
             .clearAnnotations),
            (["keep scrolling", "start scrolling", "scroll slowly", "scroll down slowly", "slowly scroll down",
              "auto scroll", "autoscroll", "scroll continuously", "keep scrolling down", "start scrolling down",
              "scroll through this", "scroll through the page"],
             .glideScroll(direction: "down", speed: "slow")),
            (["scroll up slowly", "slowly scroll up", "keep scrolling up", "start scrolling up"],
             .glideScroll(direction: "up", speed: "slow")),
            (["scroll faster", "glide faster"],
             .glideScroll(direction: "down", speed: "fast")),
            (["scroll slower", "glide slower"],
             .glideScroll(direction: "down", speed: "slow")),
            (["stop scrolling", "pause scrolling", "stop auto scroll"],
             .glideScroll(direction: "down", speed: "stop")),
            (["open notification center", "show notifications", "show notification center", "open notifications"],
             .openNotificationCenter),
        ]
        return Dictionary(uniqueKeysWithValues: table.flatMap { phrases, action in
            phrases.map { ($0, action) }
        })
    }()

    /// Suffixes accepted for scheme-less domains. Deliberately short so file names such as
    /// `report.pdf`, `main.swift`, or `Calculator.app` are never opened as websites.
    private static let bareDomainSuffixes: Set<String> = [
        "com", "org", "net", "io", "dev", "ai", "co", "edu", "gov", "uk", "de", "fr", "ro",
        "eu", "us", "ca", "au", "nl", "es", "it", "ch", "se", "jp", "br", "tv", "me", "xyz", "info",
    ]

    private static let textInputRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"]

    private static let keyboardKeyNames: Set<String> = [
        "enter", "return", "escape", "esc", "tab", "space", "delete", "backspace",
        "up", "down", "left", "right", "home", "end",
    ]

    // MARK: - Matchers

    private static func matchApp(_ rawArgument: String, appExists: (String) -> Bool) -> DesktopAction? {
        let cleaned = rawArgument.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        let words = cleaned.split(whereSeparator: \.isWhitespace)
        guard !cleaned.isEmpty,
              (1...3).contains(words.count),
              !cleaned.contains("/"),
              !cleaned.contains("\\"),
              !cleaned.contains(":") else {
            return nil
        }
        let alias = appAliases[normalize(cleaned)]
        let candidates = [alias, cleaned].compactMap { $0 }
        return candidates.first(where: appExists).map { .openApp(name: $0) }
    }

    private static func matchURL(_ goal: String) -> String? {
        guard goal.count <= maxURLGoalLength else { return nil }
        let tokens = goal.split(whereSeparator: \.isWhitespace).map(String.init)
        let verb = tokens.dropLast().joined(separator: " ").lowercased()
        guard ["open", "go to", "visit"].contains(verb), let last = tokens.last else { return nil }

        let value = stripTerminalPunctuation(last)
        let lower = value.lowercased()
        let hasScheme = lower.hasPrefix("https://") || lower.hasPrefix("http://")
        if !hasScheme {
            guard !lower.contains("://"), isBareDomain(lower) else { return nil }
        }
        let candidate = hasScheme ? value : "https://\(value)"
        // Credentials embedded before the host are a classic way to disguise the destination.
        guard let url = URL(string: candidate), url.host != nil, url.user == nil else { return nil }
        return candidate
    }

    private static func isBareDomain(_ value: String) -> Bool {
        let host = value.prefix { $0 != "/" && $0 != "?" && $0 != "#" && $0 != ":" }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, let suffix = labels.last else { return false }
        let isWellFormed = labels.allSatisfy { label in
            !label.isEmpty && label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        }
        return isWellFormed && (bareDomainSuffixes.contains(String(suffix)) || labels.first == "www")
    }

    private static func matchTyping(_ goal: String, windowContext: WindowContextSnapshot) -> DesktopAction? {
        guard textInputRoles.contains(windowContext.focusedRole),
              !windowContext.isSecureTextFieldFocused else { return nil }
        let tokens = goal.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
        guard tokens.count == 2, ["type", "write"].contains(tokens[0].lowercased()) else { return nil }
        let argument = tokens[1].trimmingCharacters(in: .whitespaces)

        if argument.count > 2, argument.hasPrefix("\""), argument.hasSuffix("\"") {
            let literal = String(argument.dropFirst().dropLast())
            return literal.contains("\"") ? nil : .typeText(text: literal, submit: false)
        }

        // Anything that reads like a request to compose, target another place, or chain a
        // second step needs the model rather than literal typing.
        let padded = " \(normalize(argument)) "
        let composeOpeners = [" a ", " an ", " the ", " me ", " my ", " some ", " something ", " to ", " down "]
        let extraIntents = [
            " and ", " then ", " in ", " into ", " on ", " about ",
            "press enter", "hit enter", "press return", "\"", ";",
        ]
        guard !argument.isEmpty,
              !composeOpeners.contains(where: padded.hasPrefix),
              !extraIntents.contains(where: padded.contains) else { return nil }
        return .typeText(text: argument, submit: false)
    }

    private static func contextualTargetPrefix(
        in normalized: String,
        interactionMode: InteractionMode
    ) -> (isPoint: Bool, rawTarget: String)? {
        for prefix in ["point to ", "point at ", "where is ", "where's ", "highlight "]
        where normalized.hasPrefix(prefix) {
            let raw = String(normalized.dropFirst(prefix.count))
            guard !stripTargetQualifiers(raw).isEmpty else { return nil }
            return (true, raw)
        }

        guard interactionMode == .act else { return nil }
        for prefix in ["click on ", "click ", "press ", "tap on ", "tap "] where normalized.hasPrefix(prefix) {
            let raw = String(normalized.dropFirst(prefix.count))
            // "press tab" means the key, even when a control happens to share its name.
            if prefix == "press ", keyboardKeyNames.contains(raw) { return nil }
            guard !stripTargetQualifiers(raw).isEmpty else { return nil }
            return (false, raw)
        }
        return nil
    }

    private static func stripTargetQualifiers(_ rawName: String) -> [String] {
        var name = rawName.trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
        if name.hasPrefix("the ") { name = String(name.dropFirst(4)) }
        let suffixStripped = [" button", " link", " tab", " field", " menu", " checkbox"]
            .first(where: name.hasSuffix)
            .map { String(name.dropLast($0.count)) }
        return [name, suffixStripped].compactMap { $0 }.filter { !$0.isEmpty }
    }

    private static func uniqueElement(named rawName: String, in elements: [UIElementSummary]) -> UIElementSummary? {
        for candidate in stripTargetQualifiers(rawName) {
            let hits = elements.filter {
                normalize($0.title) == candidate || normalize($0.label) == candidate
            }
            if !hits.isEmpty {
                return hits.count == 1 ? hits.first : nil
            }
        }
        return nil
    }

    private static func uniqueOCRItem(named rawName: String, in ocrItems: [OCRTextItem]) -> OCRTextItem? {
        for candidate in stripTargetQualifiers(rawName) {
            let hits = ocrItems.filter {
                $0.confidence > 0 && normalize($0.text) == candidate
            }
            if !hits.isEmpty {
                return hits.count == 1 ? hits.first : nil
            }
        }
        return nil
    }

    // MARK: - Text Helpers

    /// Rejects compound / multi-step instructions so only single trivial intents bypass the VLM.
    private static func isCompound(_ text: String) -> Bool {
        if text.contains(where: \.isNewline) || [",", ";", "&", "->"].contains(where: text.contains) {
            return true
        }
        let normalized = normalize(text)
        return normalized.contains(" and ") || normalized.contains(" then ")
    }

    private static func stripTerminalPunctuation(_ text: String) -> String {
        text.trimmingCharacters(in: CharacterSet(charactersIn: ".!?。！？"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func normalize(_ text: String) -> String {
        text.precomposedStringWithCanonicalMapping.lowercased()
            .replacing("\u{2019}", with: "'")
            .components(separatedBy: CharacterSet.whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private static func extractSuffix(preservingCaseFrom original: String, prefixWordCount: Int) -> String {
        let tokens = original.split(whereSeparator: \.isWhitespace)
        guard tokens.count > prefixWordCount else { return "" }
        return tokens.dropFirst(prefixWordCount).joined(separator: " ")
    }

    /// Extracts an app name from an in-progress partial transcript (e.g. "open Safari and...")
    /// so Zeus can pre-launch the app while the user finishes speaking (OsmoDive parity).
    public static func extractEarlyAppLaunch(
        fromPartialTranscript transcript: String,
        appExists: (String) -> Bool = Self.defaultAppExists
    ) -> String? {
        let cleaned = stripTerminalPunctuation(transcript.trimmingCharacters(in: .whitespacesAndNewlines))
        let lower = normalize(cleaned)
        guard !lower.isEmpty else { return nil }
        for prefix in ["open ", "launch ", "switch to "] where lower.hasPrefix(prefix) {
            let afterPrefix = extractSuffix(preservingCaseFrom: cleaned, prefixWordCount: prefix.split(separator: " ").count)
            let clauseEnders = [" and ", " then ", " to ", " search ", " find ", " look ", " check ", ","]
            var head = afterPrefix
            for ender in clauseEnders {
                if let range = head.lowercased().range(of: ender) {
                    head = String(head[..<range.lowerBound])
                }
            }
            for trailing in [" and", " then", " to", " search", " find", " look", " check"] {
                if head.lowercased().hasSuffix(trailing) {
                    head = String(head.dropLast(trailing.count))
                }
            }
            // The name may still go on or be taken back: "open TextEdit" can become "open TextEdit, no, open Notes".
            let rest = afterPrefix.dropFirst(head.count)
            guard rest.contains(/\w/), !rest.contains(/\b(?:no|not|nope|sorry|wait|actually|rather|instead|scratch|cancel|never|stop|i\s+mean|make\s+(?:it|that))\b/.ignoresCase()) else { return nil }
            head = head.trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
            let words = head.split(whereSeparator: \.isWhitespace)
            guard (1...2).contains(words.count) else { return nil }
            if let alias = appAliases[normalize(head)], appExists(alias) {
                return alias
            }
            if appExists(head) {
                return head
            }
        }
        return nil
    }

    /// Launches the top verified playbook's `open app "<App>"` Step 1 locally when the goal
    /// explicitly names that app without negation or an earlier competing verified app.
    public static func matchVerifiedPlaybookLaunch(
        goal: String,
        interactionMode: InteractionMode,
        windowContext: WindowContextSnapshot,
        playbooks: [LearnedPlaybook],
        appExists: (String) -> Bool = Self.defaultAppExists
    ) -> DesktopAction? {
        guard interactionMode == .act,
              !PlannerPrompt.isPureConversationNoteGoal(goal),
              let top = playbooks.first,
              top.successCount >= 1,
              top.failureCount == 0,
              let firstStep = top.steps.first,
              case let .openApp(appName) = StreamCommandParser.parse(line: firstStep) else {
            return nil
        }

        let lowerApp = appName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let terminalApps: Set<String> = ["terminal", "iterm", "iterm2", "warp", "ghostty", "alacritty", "kitty"]
        if PlannerPrompt.goalForbidsTerminal(goal), terminalApps.contains(lowerApp) {
            return nil
        }

        guard let primaryOffset = firstPositiveAppMentionOffset(appName: appName, in: goal) else {
            return nil
        }

        for other in playbooks.dropFirst() where other.successCount >= 1 && other.failureCount == 0 {
            guard let otherFirst = other.steps.first,
                  case let .openApp(otherApp) = StreamCommandParser.parse(line: otherFirst),
                  otherApp.caseInsensitiveCompare(appName) != .orderedSame,
                  let otherOffset = firstPositiveAppMentionOffset(appName: otherApp, in: goal),
                  otherOffset < primaryOffset else {
                continue
            }
            return nil
        }

        guard !AgentSession.isAppAlreadyFrontmost(requested: appName, context: windowContext),
              appExists(appName) else {
            return nil
        }
        return .openApp(name: appName)
    }

    /// Returns the earliest unnegated whole-word character offset of `appName` in `goal`,
    /// failing closed (`nil`) if ANY mention of `appName` in ANY clause is negated.
    private static func firstPositiveAppMentionOffset(appName: String, in goal: String) -> Int? {
        let trimmedApp = appName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedApp.isEmpty else { return nil }
        let escaped = NSRegularExpression.escapedPattern(for: trimmedApp)
        guard let appRegex = try? NSRegularExpression(pattern: "\\b\(escaped)\\b", options: [.caseInsensitive]),
              let verbNegationRegex = try? NSRegularExpression(
                  pattern: #"\b(?:do\s+not|don['’]t|never|avoid|skip|without|instead\s+of|rather\s+than|no|not)\s+(?:open|opening|use|using|launch|launching|start|starting|switch(?:ing)?\s+to|run|running)\b"#,
                  options: [.caseInsensitive]
              ),
              let directNegationRegex = try? NSRegularExpression(
                  pattern: #"\b(?:no|without|not|instead\s+of|rather\s+than)\s+(?:the\s+)?(?:[A-Za-z0-9._-]+\s+(?:or|and)\s+)?$"#,
                  options: [.caseInsensitive]
              ) else {
            return nil
        }

        let boundaryRegex = try? NSRegularExpression(pattern: #"[.!?\n;,()—–]|--"#, options: [])
        let nsGoal = goal as NSString
        let fullRange = NSRange(location: 0, length: nsGoal.length)
        var clauseRanges: [NSRange] = []
        var cursor = 0
        for match in boundaryRegex?.matches(in: goal, options: [], range: fullRange) ?? [] {
            if match.range.location > cursor {
                clauseRanges.append(NSRange(location: cursor, length: match.range.location - cursor))
            }
            cursor = match.range.location + match.range.length
        }
        if cursor < nsGoal.length {
            clauseRanges.append(NSRange(location: cursor, length: nsGoal.length - cursor))
        }

        var earliestPositive: Int?
        for clauseRange in clauseRanges {
            let matches = appRegex.matches(in: goal, options: [], range: clauseRange)
            for match in matches {
                let prefixRange = NSRange(location: clauseRange.location, length: match.range.location - clauseRange.location)
                let prefixText = nsGoal.substring(with: prefixRange)
                let prefixNSRange = NSRange(location: 0, length: (prefixText as NSString).length)
                if verbNegationRegex.firstMatch(in: prefixText, options: [], range: prefixNSRange) != nil
                    || directNegationRegex.firstMatch(in: prefixText, options: [], range: prefixNSRange) != nil {
                    return nil
                }
                if earliestPositive == nil {
                    earliestPositive = match.range.location
                }
            }
        }
        return earliestPositive
    }
}

/// Remembers the most recent scroll command for 15 seconds so follow-ups like
/// "a little more" (half delta) and "again" / "more" (full delta) run with 0 AI calls.
public struct RelativeScrollMemory: Sendable {
    public var windowSeconds: TimeInterval
    private var lastScroll: (at: TimeInterval, deltaX: Double, deltaY: Double)?

    public init(windowSeconds: TimeInterval = 15.0) {
        self.windowSeconds = windowSeconds
    }

    public mutating func record(deltaX: Double, deltaY: Double, now: TimeInterval) {
        lastScroll = (at: now, deltaX: deltaX, deltaY: deltaY)
    }

    public mutating func matchFollowUp(_ phrase: String, now: TimeInterval) -> DesktopAction? {
        guard let last = lastScroll, now - last.at <= windowSeconds else {
            return nil
        }
        let cleaned = phrase
            .lowercased()
            .trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespacesAndNewlines))
        let isHalf = ["a little more", "a bit more", "little more", "bit more"].contains(cleaned)
        let isFull = ["again", "more", "scroll more", "keep going"].contains(cleaned)
        guard isHalf || isFull else { return nil }
        let factor = isHalf ? 0.5 : 1.0
        lastScroll = (at: now, deltaX: last.deltaX, deltaY: last.deltaY)
        return .scroll(target: nil, deltaX: last.deltaX * factor, deltaY: last.deltaY * factor)
    }
}
