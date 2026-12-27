import ZeusCore

/// Text that was quoted for an earlier task belongs to that task. The AI sees the whole talk and copied it into a new one.
enum EarlierText {
    private static let shortest = 3
    /// "Use Notes" or "now in Mail please" goes on with the earlier task; a task of its own takes more words.
    private static let wordsOfATask = 5

    static func isLeftOver(_ text: String, instructions: String, conversation: [ConversationTurn]) -> Bool {
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard typed.count >= shortest, !conversation.isEmpty, instructions.split(whereSeparator: \.isWhitespace).count >= wordsOfATask, !instructions.localizedCaseInsensitiveContains(typed),
              !refersBack(instructions), !answersAQuestion(conversation) else { return false }
        return conversation.contains { $0.role == .user && quotes(in: $0.text).contains { $0.caseInsensitiveCompare(typed) == .orderedSame } }
    }

    /// "Turn on Wrap to Page" gives no reason to type anything.
    static func asksForText(_ request: String) -> Bool {
        request.contains(/\b(?:writ\w+|typ(?:e|ing)|enter|fill\w*|add|put|insert|name[ds]?|call(?:ed)?|title[ds]?|rename|search|find|look\s+up|say\w*|send|repl\w+)\b/.ignoresCase())
    }

    private static func quotes(in request: String) -> [String] {
        request.matches(of: /["“”]([^"“”]+)["“”]/).map { $0.1.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    /// "Write it again", "do the same in Notes" need the earlier words.
    private static func refersBack(_ request: String) -> Bool {
        request.contains(/\b(?:it|its|that|those|these|this|them|again|same|too|also|as well|previous|earlier|before|last|above|another|copy|repeat|continue|instead|once more|redo|retry|try|use|the\s+(?:text|words?|sentence|message|title|name|note))\b/.ignoresCase())
    }

    /// "Yes" or "in TextEdit" goes on with the task that Zeus asked about.
    private static func answersAQuestion(_ conversation: [ConversationTurn]) -> Bool {
        conversation.last.map { $0.role == .assistant && $0.text.contains("?") } ?? false
    }
}
