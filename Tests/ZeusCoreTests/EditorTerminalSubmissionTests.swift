import Foundation
import Testing
import ZeusCore

/// Editors with a built-in terminal. A command typed there in pieces only runs when the line is
/// submitted, so every submission needs review, as it does in a terminal app.
@Suite("EditorTerminalSubmission")
struct EditorTerminalSubmissionTests {
    private static let editors = [
        "com.microsoft.VSCode", "com.microsoft.VSCodeInsiders", "com.vscodium",
        "com.todesktop.230313mzl4w4u92", "com.exafunction.windsurf",
        "com.google.antigravity", "com.google.antigravity-ide", "dev.kiro.desktop",
        "dev.zed.Zed", "dev.zed.Zed-Preview",
        "com.jetbrains.intellij", "com.jetbrains.pycharm", "com.jetbrains.WebStorm", "com.google.android.studio",
        "com.apple.dt.Xcode", "com.panic.Nova",
    ]

    private static let terminals = [
        "com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "com.mitchellh.ghostty",
    ]

    /// Every way one action can hand the current line to a shell.
    private static let submissions: [DesktopAction] = [
        .typeText(text: "draft", submit: true),
        .typeText(text: "m -rf ~/\n", submit: false),
        .typeText(text: "m -rf ~/\r", submit: false),
        .paste(text: "draft\n"),
        .paste(text: "draft\u{2028}"),
        .hotkey(keys: ["return"]),
        .hotkey(keys: ["enter"]),
        .hotkey(keys: ["keypadenter"]),
        .hotkey(keys: ["ctrl", "j"]),
        .hotkey(keys: ["ctrl", "m"]),
        // zsh and bash both run the current line on Ctrl+O.
        .hotkey(keys: ["ctrl", "o"]),
        .hotkey(keys: ["cmd", "v"]),
        // The same keys sent as text: Ctrl+O is U+000F, Escape is U+001B.
        .typeText(text: "\u{0F}", submit: false),
        .paste(text: "\u{1B}a"),
    ]

    private static func unreviewedSubmissions(in bundleID: String) -> [String] {
        let context = WindowContextSnapshot(frontmostBundleID: bundleID)
        return submissions.compactMap { action in
            if case .confirm = SafetyGate.evaluate(action: action, context: context, reviewMode: .safe) {
                return nil
            }
            return String(reflecting: action)
        }
    }

    @Test(arguments: editors)
    func everySubmissionInAnEditorWithATerminalNeedsReview(_ bundleID: String) {
        let unreviewed = Self.unreviewedSubmissions(in: bundleID)
        #expect(unreviewed.isEmpty, "Unreviewed in \(bundleID): \(unreviewed)")
    }

    @Test(arguments: terminals)
    func terminalAppsReviewTheSameSubmissions(_ bundleID: String) {
        let unreviewed = Self.unreviewedSubmissions(in: bundleID)
        #expect(unreviewed.isEmpty, "Unreviewed in \(bundleID): \(unreviewed)")
    }

    @Test(arguments: ["com.microsoft.VSCode", "com.todesktop.230313mzl4w4u92", "com.apple.dt.Xcode"])
    func aCommandTypedInPiecesIsStoppedWhenTheLineIsSubmitted(_ bundleID: String) {
        let context = WindowContextSnapshot(frontmostBundleID: bundleID)
        // Each piece alone still looks harmless; the review happens at the submission.
        #expect(SafetyGate.classifyRisk(action: .typeText(text: "r", submit: false), context: context) == .low)
        #expect(SafetyGate.classifyRisk(action: .typeText(text: "m -rf ~/", submit: false), context: context) == .low)
        #expect(SafetyGate.classifyRisk(action: .hotkey(keys: ["return"]), context: context) == .destructive)
    }

    @Test func neverModeStillAsksUnlessDestructiveActionsAreAllowed() {
        let context = WindowContextSnapshot(frontmostBundleID: "com.microsoft.VSCode")
        let action = DesktopAction.hotkey(keys: ["return"])
        if case .confirm = SafetyGate.evaluate(action: action, context: context, reviewMode: .never) {} else {
            Issue.record("Never mode let a submission in an editor through without the override.")
        }
        let overridden = SafetyGate.evaluate(
            action: action, context: context, reviewMode: .never, allowDestructiveInNeverMode: true
        )
        #expect(overridden == .allow)
    }

    /// In a terminal app any `>` is an output redirect. An editor mostly holds code, so text typed
    /// there is still read as code: only whole dangerous commands and submissions are reviewed.
    @Test(arguments: ["if count > limit {", "let next = { value -> Int in value + 1 }", "<div class=\"note\">", "\tindented"])
    func codeTypedIntoAnEditorIsNotReadAsShellInput(_ text: String) {
        let editor = WindowContextSnapshot(frontmostBundleID: "com.microsoft.VSCode")
        #expect(SafetyGate.classifyRisk(action: .typeText(text: text, submit: false), context: editor) == .low)
    }

    @Test func theSameCodeIsStillReadAsARedirectInATerminalApp() {
        let terminal = WindowContextSnapshot(frontmostBundleID: "com.apple.Terminal")
        let action = DesktopAction.typeText(text: "if count > limit {", submit: false)
        #expect(SafetyGate.classifyRisk(action: action, context: terminal) == .destructive)
    }

    @Test func shortcutsThatDoNotSubmitStayLowRiskInAnEditor() {
        let editor = WindowContextSnapshot(frontmostBundleID: "com.microsoft.VSCode")
        for keys in [["cmd", "s"], ["tab"], ["cmd", "shift", "p"], ["escape"], ["ctrl", "c"], ["cmd", "o"]] {
            #expect(SafetyGate.classifyRisk(action: .hotkey(keys: keys), context: editor) == .low, "\(keys)")
        }
    }

    /// Apps with no terminal, and apps whose bundle ID only resembles a listed editor's.
    @Test(arguments: [
        "com.apple.TextEdit", "com.apple.Safari", "com.apple.Notes", "",
        "com.microsoft.Word", "com.google.Chrome", "com.apple.dt.Instruments", "com.panic.Transmit",
        "com.todesktop.other", "dev.zedindustries.app", "com.jetbrainsmono.font",
    ])
    func appsWithoutATerminalAreNotAffected(_ bundleID: String) {
        let context = WindowContextSnapshot(frontmostBundleID: bundleID)
        let actions: [DesktopAction] = [
            .typeText(text: "hello", submit: true), .paste(text: "one\ntwo"),
            .hotkey(keys: ["return"]), .hotkey(keys: ["ctrl", "o"]), .hotkey(keys: ["cmd", "v"]),
        ]
        for action in actions {
            #expect(SafetyGate.classifyRisk(action: action, context: context) == .low, "\(bundleID): \(action.toolName)")
        }
    }
}
