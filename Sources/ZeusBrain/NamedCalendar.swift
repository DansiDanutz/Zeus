import Foundation

/// A new event goes into the default calendar, also when the person named another one.
enum NamedCalendar {
    /// The calendar that the request names. Nil when it names none, or more than one.
    static func name(in texts: [String]) -> String? {
        // A later correction counts more.
        for text in texts.reversed() {
            let names = Set(self.names(in: text))
            if !names.isEmpty { return names.count == 1 ? names.first : nil }
        }
        return nil
    }

    /// Someone who looks for an event names the calendar to look in.
    static func addsEvent(_ goal: String) -> Bool {
        // What should not be done says nothing about what should. In doubt the rest of the sentence goes too: then nothing is changed.
        let text = goal.lowercased().replacing("’", with: "'")
            // "Do not invite anyone, but add it to my Work calendar": what follows "but" counts again.
            .replacing(#/\b(?:don't|do not|never|without)\b(?! forget)(?:(?! but (?!do not|don't|never|not))[^.;!?\n])*/#, with: "")
            // "Open Calendar and schedule lunch" adds something, "Open Calendar and find lunch" does not.
            .replacing(#/^\W*(?:(?:please|can you|could you) )?(?:open|launch|start|go to|switch to) [^.;!?\n]*?(?:[,.;]| and| then)+ (?:please )?(?=(?:add|put|create|schedule|book|make|enter|plan|set up|block|arrange|organi[sz]e|copy)\b)/#, with: "")
        if text.contains(/\b(?:add|put|move|copy|save|send|transfer) [^.;!?\n]{1,60}\b(?:in)?to (?:my|the|our) [^.;!?\n]{1,40}calendar\b/) { return true }
        return text.contains(/\b(?:add|put|create|schedule|book|make|enter|plan|set up|save|block|arrange|organi[sz]e|copy)\b/)
            && !text.contains(/^\W*(?:(?:please|can you|could you) )?(?:find|search|look|open|go|switch|show|list|check|which|when|what|is|do)\b/)
    }

    static func wrong(event: String, calendar: String, asked: String) -> String {
        "The event \"\(event)\" is in the calendar \"\(calendar)\", but the person asked for \"\(asked)\". Open the event, press the pop-up button that shows "
            + "\"\(calendar)\", choose \"\(asked)\", then click an empty part of the Calendar window so that it is saved."
    }

    static func unseen(asked: String) -> String {
        "The person asked for the calendar \"\(asked)\". Click the new event and look that its box shows \"\(asked)\", then call done."
    }

    static func note(asked: String) -> String { "I could not see whether the event is in the calendar \"\(asked)\", so please check that." }

    /// Services and descriptions, not the name of one calendar.
    private static let general: Set<String> = ["google", "apple", "outlook", "icloud", "exchange", "mac"]

    private static func names(in text: String) -> [String] {
        let quoted = text.matches(of: #/["“]([^"”\n]+)["”] calendar\b|\bcalendar (?:called |named )?["“]([^"”\n]+)["”]/#.ignoresCase())
            .compactMap { ($0.1 ?? $0.2).map(String.init) }
        let plain = text.matches(of: #/\b(?:[Mm]y|[Tt]he|[Oo]ur) ((?:\p{Lu}[\p{L}\p{N}&-]* ){1,3})calendar\b/#)
            .map { $0.1.trimmingCharacters(in: .whitespaces) }.filter { !general.contains($0.lowercased()) }
        return quoted + plain
    }
}
