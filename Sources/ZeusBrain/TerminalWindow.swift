import Foundation
import ZeusCore

/// A Terminal window that is already open may hold a running program, such as another AI at work.
/// Text typed there goes to that program, so Zeus types only at an empty command prompt or in a window it opened itself.
struct TerminalWindow {
    private var usable: Set<UInt32> = []
    /// The window that was in front when Zeus asked for a new one.
    private(set) var openedFrom: UInt32?

    static let hint = "Nothing was typed: another program may be running in this Terminal window, and the text would go to it. "
        + "Press cmd+n in Terminal to open a window of your own, wait until its prompt shows, and run the command there. Leave the other window as it is."

    /// "me@mac folder %" of zsh and "mac:folder me$" of bash, with nothing typed after it. Other prompts look like the input line of a program.
    static func showsEmptyPrompt(_ context: WindowContextSnapshot) -> Bool {
        let line = (context.focusedValuePreview.components(separatedBy: WindowContextSnapshot.previewLineBreak).last ?? "")
            .trimmingCharacters(in: .whitespaces)
        return line.wholeMatch(of: #/(?:\([\w.-]+\) )?(?:[\w.-]+@[\w.-]+ [\w.~\/-]+ [%#]|[\w.-]+:[\w.~\/-]+ [\w.-]+\$)/#) != nil
    }

    /// "Type yes in this terminal": the person means the window as it is.
    static func isMeant(by request: String) -> Bool {
        let text = request.lowercased()
        return text.contains(#/^\W*(?:please\s+)?(?:type|press|enter|paste|hit)\b/#)
            || text.contains(#/\b(?:this|current|running|open)\s+(?:terminal|shell|session|tab|console)\b/#)
    }

    /// Keys with Cmd belong to Terminal itself, except for pasting.
    static func isInput(_ action: DesktopAction) -> Bool {
        switch action {
        case .typeText, .paste: return true
        case let .hotkey(keys):
            let lowered = Set(keys.map { $0.lowercased() })
            return lowered.isDisjoint(with: ["cmd", "command", "meta"]) || lowered.contains("v")
        default: return false
        }
    }

    mutating func recordOpening(_ action: DesktopAction, in context: WindowContextSnapshot) {
        guard case let .hotkey(keys) = action, SafetyGate.isTerminalApp(context.frontmostBundleID) else { return }
        let lowered = Set(keys.map { $0.lowercased() })
        if [["cmd", "n"], ["cmd", "t"], ["command", "n"], ["command", "t"]].contains(lowered) { openedFrom = context.windowNumber }
    }

    /// The person may have started something in any of them.
    mutating func forget() { self = TerminalWindow() }

    mutating func accepts(_ context: WindowContextSnapshot) -> Bool {
        if usable.contains(context.windowNumber) { return true }
        let isNew = openedFrom.map { $0 != context.windowNumber } ?? false
        guard isNew || Self.showsEmptyPrompt(context) else { return false }
        openedFrom = isNew ? nil : openedFrom
        // Without a number the window cannot be told from another one later.
        if context.windowNumber > 0 { usable.insert(context.windowNumber) }
        return true
    }
}
