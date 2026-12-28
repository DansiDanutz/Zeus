import ZeusCore

/// The app Zeus is working in, and so the only one its keys are meant for. If another app comes to the
/// front by itself, Zeus sees a consistent screen of the wrong app and the usual focus checks all agree.
struct KeyboardHome: Equatable, Sendable {
    let bundleID: String
    let name: String
    /// Zeus's last action (a click, Return) could have brought another app forward itself.
    var mayHaveChanged = false
    /// The other app Zeus was already told about; keys sent there again are meant for it.
    var questionedBundleID: String?

    enum Check: Equatable { case inFront, accepted, questioned, refused }

    /// A protected app reads as empty, and so does a screen Zeus cannot read; only the first is refused.
    func check(_ context: WindowContextSnapshot, isProtected: @autoclosure () -> Bool) -> Check {
        let front = context.frontmostBundleID
        guard !front.isEmpty else { return isProtected() ? .refused : .inFront }
        if front.caseInsensitiveCompare(bundleID) == .orderedSame { return .inFront }
        guard mayHaveChanged else { return .refused }
        return questionedBundleID == front ? .accepted : .questioned
    }

    /// What an action Zeus sent does to the app in front.
    enum Effect: Equatable { case stays, mayChange, changes, opens(String), summonsSpotlight, closesSpotlight }

    /// `spotlightQuery` is what Zeus typed into Spotlight so far, nil when it is not open.
    static func effect(of action: DesktopAction, spotlightQuery: String?, inTerminal: Bool) -> Effect {
        switch action {
        case let .openApp(name): return .opens(name)
        case let .spotlight(query): return .opens(query)
        case .openURL: return .changes
        case .click, .doubleClick, .tripleClick, .rightClick, .drag, .menu: return .mayChange
        case let .typeText(text, submit):
            // A Return anywhere in the text opens what was typed up to it.
            if let spotlightQuery, submit || text.contains(where: \.isNewline) {
                return .opens(spotlightQuery + text.prefix { !$0.isNewline })
            }
            if submit, inTerminal, let app = AgentSession.launchedAppName(fromTypedCommand: text) { return .opens(app) }
            return submit || text.contains(where: \.isNewline) ? .mayChange : .stays
        case let .hotkey(keys):
            let names = Set(keys.map { $0.lowercased() })
            let isCommand = !names.isDisjoint(with: ["cmd", "command"])
            let isControl = !names.isDisjoint(with: ["ctrl", "control"])
            if isCommand, names.contains("space") {
                return names.count == 2 ? .summonsSpotlight : .changes
            }
            if spotlightQuery != nil, !names.isDisjoint(with: ["escape", "esc"]) { return .closesSpotlight }
            if isCommand, !names.isDisjoint(with: ["tab", "q", "h"]) { return .changes }
            if isControl, !names.isDisjoint(with: ["left", "right", "up", "down"]) { return .changes }
            if !names.isDisjoint(with: ["return", "enter", "keypadenter"]) { return spotlightQuery.map(Effect.opens) ?? .mayChange }
            return isCommand && !names.isDisjoint(with: ["o", "w"]) ? .mayChange : .stays
        default: return .stays
        }
    }

    /// Finder is there to open things in other apps.
    var isLauncher: Bool { bundleID == "com.apple.finder" }

    /// Whether doing this shows which app Zeus is working in; scrolling or looking around does not.
    static func isWork(_ action: DesktopAction) -> Bool {
        switch action {
        case .click, .doubleClick, .tripleClick, .rightClick, .drag, .menu: true
        default: AgentSession.sendsKeysToActiveApp(action)
        }
    }
}
