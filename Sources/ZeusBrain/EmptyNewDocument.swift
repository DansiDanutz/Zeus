import ZeusCore

/// After a refused step the AI sometimes started over and made another new document, although the one it had just made was
/// still empty. The second one is held back once, with a reminder of the first.
struct EmptyNewDocument {
    enum Verdict {
        /// Nothing was done in the new one yet, so the second can simply be left out.
        case alreadyThere
        /// The AI begins again, so it has to see first what is done.
        case startsOver
    }

    private var made: (app: String, windowBefore: UInt32, isUntouched: Bool, window: UInt32?)?
    private var wasHeldBack = false

    /// Keeps track of what was done; `window` is the one that was in front before the action, `label` what was clicked.
    mutating func record(_ action: DesktopAction, label: String? = nil, app: String, window: UInt32) {
        if Self.makesOne(action) || Self.isClick(action) && label?.contains(/^\s*New\s+(?:Document|File)\s*$/.ignoresCase()) == true {
            made = (app, window, true, nil)
        } else if Self.fillsOrCloses(action) {
            made = nil
        } else if let made {
            self.made = (made.app, made.windowBefore, false, made.window ?? (window == made.windowBefore ? nil : window))
        }
    }

    /// The person may have gone to another document since.
    mutating func forget() { made = nil }

    /// `window` is the one in front now: when it is still the old one, the first try did not work and may be repeated.
    mutating func verdict(on action: DesktopAction, app: String, window: UInt32, request: String) -> Verdict? {
        guard !wasHeldBack, let made, Self.makesOne(action), made.app == app, window != 0, window != made.windowBefore, made.window ?? window == window,
              !Self.asksForSeveral(request) else { return nil }
        wasHeldBack = true
        return made.isUntouched ? .alreadyThere : .startsOver
    }

    static let hint = "You already made a new one in this task, and it is still in front and empty. Go on in it: everything you did there still counts, so do only what is left. "
        + "Make another one only if the request really needs a second."

    static func makesOne(_ action: DesktopAction) -> Bool {
        switch action {
        case let .hotkey(keys): Set(keys.map(ShortcutNormalizer.normalizeKeyName)) == ["cmd", "n"]
        case let .menu(path): path.contains(/^\s*File\s*>\s*New\b(?!\s+(?:Folder|Tab)\b)/.ignoresCase())
        default: false
        }
    }

    private static func isClick(_ action: DesktopAction) -> Bool {
        if case .click = action { true } else { false }
    }

    private static func fillsOrCloses(_ action: DesktopAction) -> Bool {
        switch action {
        case .typeText, .paste, .drag, .drawPath, .drawArc, .ink: return true
        case let .menu(path): return path.contains(/^\s*(?:File|Edit|Insert)\s*>/.ignoresCase())
        case let .hotkey(keys):
            let names = Set(keys.map(ShortcutNormalizer.normalizeKeyName))
            return names == ["cmd", "v"] || names == ["cmd", "w"] || names == ["cmd", "q"] || names == ["cmd", "z"]
                || names.count == 1 && names.allSatisfy { $0.count == 1 }
        default: return false
        }
    }

    private static func asksForSeveral(_ request: String) -> Bool {
        // "A new document for Alice and a new document for Bob". The same request may be given twice here.
        let creations = Set(request.split(separator: "\n")).map { $0.matches(of: /\b(?:an?|one)\s+(?:new|blank|empty|fresh)\b/.ignoresCase()).count }.reduce(0, +)
        return creations > 1 || request.contains(/\b(?:two|three|four|five|six|seven|eight|nine|ten|\d+|several|both|each|every|another|second|more|few|couple|pair|multiple|separate|documents|windows|drafts|messages|emails)\b/.ignoresCase())
    }
}
