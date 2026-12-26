import Foundation
import ZeusCore

/// "Don't guess" has to hold when the sources disagree. Planners have picked one of two quotes and
/// written a reason of their own for it, so they are asked once, before the choice takes effect.
enum GuessCheck {
    /// Whether the person asked Zeus not to choose for them.
    static func applies(to goal: String) -> Bool {
        goal.lowercased().replacingOccurrences(of: "\u{2019}", with: "'").contains(
            #/\b(?:don't|do not|never|without|no)\s+(?:just\s+|ever\s+)?guess(?:ing|es|work)?\b|\bask(?:\s+me)?\s+(?:if|when)\s+(?:you(?:'re| are)\s+)?(?:not sure|unsure|in doubt|unclear)\b/#
        )
    }

    /// Whether this action puts a result down somewhere, as opposed to reading or finding its way.
    static func writesResult(_ action: DesktopAction, inTerminal: Bool) -> Bool {
        let written: String
        switch action {
        case let .typeText(text, _), let .paste(text): written = text
        // A card holds an answer, in words as well: "Use vendor Alpha". Speech is mostly about what Zeus is doing.
        case let .annotate(_, .card, text, _, _, _, _, _, _): return !text.isEmpty
        case let .say(text), let .annotate(_, _, text, _, _, _, _, _, _):
            return text.contains(where: \.isNumber) || text.lowercased().contains(#/\b(?:use|choose|chose|pick(?:ed)?|select(?:ed)?|recommend|go(?:ing)? with|pay)\b/#)
        default: return false
        }
        let text = written.trimmingCharacters(in: .whitespacesAndNewlines)
        if inTerminal {
            return text.replacing(#/\d?>{1,2}\s*(?:&\d|/dev/null)/#, with: "").contains(
                #/>|(?:^|[\s;|&(])(?:tee|cp|mv|install|dd|python3?|perl|ruby|node|osascript|pbcopy|nano|vim?)\b|\bsed\s+-i/#
            )
        }
        return !text.isEmpty && !text.hasPrefix("/") && !text.hasPrefix("~")
    }

    /// Steps after the first look at the files at which Zeus is reminded that nothing else was offered.
    private static let wanderingSteps: Set<Int> = [3, 7]

    static func isWandering(step: Int, openedAt: Int?) -> Bool {
        openedAt.map { wanderingSteps.contains(step - $0) } ?? false
    }

    static let lookNoFurther = """
        The person said not to guess. Look only in the files and folders they named, never in other folders, Mail or apps, \
        and do not read the same files again. Once those files are read: if they leave more than one possible value and nothing says \
        which one applies, call `ask_user` now with one short question that names each choice. Otherwise continue.
        """

    static let reminder = """
        The person said not to guess, so this was not done yet. If what you have read offers more than one possible value, \
        choice or person, use one only if the request or a source says that it is the one that applies. Being newer, cheaper, \
        first, more complete or without extra costs does not say that. If nothing says it, write nothing and call `ask_user` now \
        with one short question that names each choice. If only one value is possible, or a source settles it, continue.
        """
}
