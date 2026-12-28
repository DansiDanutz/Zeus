import Foundation
import Synchronization
import ZeusCore
import ZeusDesktop

/// "show numbers" puts a number on every named control of the window in front; "click 2" then presses that control.
/// Both work without an AI, which helps with controls that are hard to name.
public final class NumberedControls: Sendable {
    public static let shared = NumberedControls()

    /// Reading a number and asking for it takes at least this long.
    private let readingTime: Duration

    init(readingTime: Duration = .seconds(1)) { self.readingTime = readingTime }
    static let limit = 48
    static let lifetime = Duration.seconds(20)
    /// The badge is drawn as a circle of this size around its point.
    public static let badgeSize: CGFloat = 24

    /// Inside the control, so that the badge does not cover the one beside it.
    static func badgeCenter(of control: UIElementSummary) -> CGPoint {
        CGPoint(x: control.frameX + min(badgeSize, control.frameWidth) / 2, y: control.frameY + min(badgeSize, control.frameHeight) / 2)
    }

    public static func isBadge(_ annotation: ScreenAnnotation) -> Bool { annotation.id.hasPrefix(badgePrefix) }

    private static let identifyLimit = Duration.seconds(1)

    enum Command: Equatable {
        case show, hide
        case pick(Int)
    }

    private struct Shown {
        let choices: [Choice]
        let badgeIDs: Set<ScreenAnnotation.ID>
        let until: ContinuousClock.Instant
    }

    private struct State {
        /// `endedAt` is set when the list goes away before its time, through a choice, "hide numbers" or a cleared screen.
        var list: Shown? { didSet { if list == nil, oldValue != nil { endedAt = .now } } }
        var endedAt: ContinuousClock.Instant?
        /// Counts how often numbers were taken off the screen on purpose. A list still being made then must not appear.
        var hides = 0
    }

    private let state = Mutex(State())

    static func command(in goal: String) -> Command? {
        let words = goal.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " .!?\n"))
            .replacing(/^(?:(?:hey )?zeus[ ,]+)?(?:(?:can|could) you )?(?:please )?/, with: "")
            .replacing(/,? please$/, with: "")
        if ["show numbers", "show the numbers", "number the buttons"].contains(words) { return .show }
        if ["hide numbers", "hide the numbers"].contains(words) { return .hide }
        guard let match = words.wholeMatch(of: /(?:click|press|tap)(?: on)?(?: number| button)? ([a-z]+(?:[ -][a-z]+)?|\d{1,2})/) else { return nil }
        return (Int(match.1) ?? number(spoken: String(match.1))).map(Command.pick)
    }

    /// "seven", "nineteen", "forty" and "forty-eight".
    private static func number(spoken text: String) -> Int? {
        let words = text.split(whereSeparator: { " -".contains($0) }).map(String.init)
        guard let first = words.first else { return nil }
        guard words.count > 1 else { return (small.firstIndex(of: first) ?? nil).map { $0 + 1 } ?? tens.firstIndex(of: first).map { ($0 + 2) * 10 } }
        guard let ten = tens.firstIndex(of: first), let one = small.prefix(9).firstIndex(of: words[1]) else { return nil }
        return (ten + 2) * 10 + one + 1
    }

    private static let small = ["one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve", "thirteen",
                                "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen"]
    private static let tens = ["twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety"]

    private static let badgePrefix = "control-number-"

    /// Named controls whose badges do not cover each other.
    static func choose(from elements: [UIElementSummary]) -> [UIElementSummary] {
        var badges: [CGRect] = []
        var chosen: [UIElementSummary] = []
        for element in elements where chosen.count < limit && !(element.title.isEmpty && element.label.isEmpty) {
            let center = badgeCenter(of: element)
            let place = CGRect(x: center.x - badgeSize / 2, y: center.y - badgeSize / 2, width: badgeSize, height: badgeSize)
            guard !badges.contains(where: place.intersects) else { continue }
            badges.append(place)
            chosen.append(element)
        }
        return chosen
    }

    /// Remembers what the numbers stand for and returns the badges to draw, and those of the list they replace.
    /// A control gets a number only if it can be recognized again, which leaves out what is covered or off the screen.
    func show(_ snapshot: AccessibilitySnapshot, on display: DisplayGeometry, now: ContinuousClock.Instant? = nil,
              identify: (CGPoint) -> AXClickTargetIdentity, isSameWindow: () -> Bool = { true }) -> (badges: [ScreenAnnotation], replaced: Set<ScreenAnnotation.ID>?) {
        let screen = CGRect(x: display.logicalOriginX, y: display.logicalOriginY, width: display.logicalWidth, height: display.logicalHeight)
        let hidesBefore = state.withLock { $0.hides }
        let deadline = ContinuousClock.now + Self.identifyLimit
        // Every number has to be in the window that was read, also when another one comes to the front in between.
        var first: AXClickTargetIdentity?
        let choices = Self.choose(from: snapshot.elements.filter { screen.contains($0.center) })
            .compactMap { control -> (UIElementSummary, AXClickTargetIdentity)? in
                guard ContinuousClock.now < deadline else { return nil }
                let identity = identify(control.center)
                guard identity.isSameElement(as: identity), identity.belongs(to: control) else { return nil }
                if let first { return identity.isInSameWindow(as: first) ? (control, identity) : nil }
                guard identity.pid == nil || snapshot.windowContext.frontmostPID == 0 || identity.pid == snapshot.windowContext.frontmostPID, isSameWindow() else { return nil }
                first = identity
                return (control, identity)
            }
            .enumerated().map { Choice(number: $0 + 1, control: $1.0, identity: $1.1) }
        // Numbers for a window that is no longer in front would point into another one.
        let badges = !isSameWindow() ? [] : choices.map {
            ScreenAnnotation(id: Self.badgePrefix + UUID().uuidString, style: .step, logicalX: Self.badgeCenter(of: $0.control).x, logicalY: Self.badgeCenter(of: $0.control).y, stepNumber: $0.number, label: "",
                             ttlSeconds: Self.lifetime / .seconds(1))
        }
        return state.withLock { state in
            guard state.hides == hidesBefore else { return ([], nil) }
            defer {
                // Finding the controls takes time. The person can read the numbers only from here on.
                state.list = badges.isEmpty ? nil : Shown(choices: choices, badgeIDs: Set(badges.map(\.id)), until: (now ?? .now) + Self.lifetime)
            }
            return (badges, state.list?.badgeIDs)
        }
    }

    /// Returns the badges that no longer mean anything.
    func hide() -> Set<ScreenAnnotation.ID>? {
        state.withLock { state in
            defer { state.list = nil; state.hides += 1 }
            return state.list?.badgeIDs
        }
    }

    /// Badges went off the screen, so their numbers no longer mean anything. Older badges do not affect a newer list.
    public func withdraw(_ badgeIDs: Set<ScreenAnnotation.ID>) {
        state.withLock { if $0.list?.badgeIDs.isDisjoint(with: badgeIDs) == false { $0.list = nil } }
    }

    /// Changes with every new list, so that a request can only choose from the list that was there when it was made.
    var currentList: Set<ScreenAnnotation.ID>? { state.withLock { $0.list?.badgeIDs } }

    /// The list a request made now can mean. Nil while no numbers are on the screen: then "press 2" can mean a key or a button called 2.
    /// Empty, which matches no list, right after a list came up or went away: the person was still looking at the one before it.
    func listSeen(now: ContinuousClock.Instant = .now) -> Set<ScreenAnnotation.ID>? {
        state.withLock { state in
            if state.list == nil, let ended = state.endedAt, now < ended + readingTime { return [] }
            // A badge can stay a little longer than its list.
            guard let list = state.list, now < list.until + .seconds(1) else { return nil }
            return now < list.until - Self.lifetime + readingTime ? [] : list.badgeIDs
        }
    }

    /// True for a badge that arrives after its list was used or replaced. It must not be drawn any more.
    public func isOutdated(_ annotation: ScreenAnnotation) -> Bool {
        Self.isBadge(annotation) && currentList?.contains(annotation.id) != true
    }

    /// The control with this number. Each list is good for one choice.
    /// Nil, and nothing is used up, when another request has replaced the `seen` list: its numbers are not the ones the person saw.
    func take(_ number: Int, from seen: Set<ScreenAnnotation.ID>?, now: ContinuousClock.Instant = .now) -> Choice? {
        let list = state.withLock { state -> Shown? in
            guard let current = state.list, current.badgeIDs == seen else { return nil }
            state.list = nil
            return current
        }
        guard let list, now < list.until else { return nil }
        return list.choices.first { $0.number == number }
    }

    /// A chosen control. It is the control itself that counts, as another tab can have a button that looks the same.
    struct Choice: Sendable {
        let number: Int
        let control: UIElementSummary
        fileprivate let identity: AXClickTargetIdentity

        /// True when `hit`, what a click would reach now, is this control and it still says the same.
        func isReached(by hit: AXClickTargetIdentity) -> Bool {
            identity.isSameElement(as: hit) && identity.label == hit.label
        }

        /// Presses this very control without the pointer. False when it cannot be pressed that way.
        func press() -> Bool { identity.press() }

        /// `naming` is false when the person does not want names of controls to reach an AI: replies become part of the conversation.
        func pressed(naming: Bool) -> String {
            naming ? "Pressed number \(number), “\(control.title.isEmpty ? control.label : control.title)”." : "Pressed number \(number)."
        }

        /// `isRefreshed`: the numbers were drawn again for what the window shows now.
        static func gone(_ number: Int, isRefreshed: Bool = false) -> String {
            "Nothing was pressed: number \(number) is not there, or the window has changed. "
                + (isRefreshed ? "The numbers are up to date again, so choose once more, or say \"show numbers\"." : "Say \"show numbers\" again.")
        }
    }
}

extension UIElementSummary {
    var center: CGPoint { CGPoint(x: logicalCenterX, y: logicalCenterY) }
}
