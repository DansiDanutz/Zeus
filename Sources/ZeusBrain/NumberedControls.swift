import Foundation
import Synchronization
import ZeusCore
import ZeusDesktop

/// "show numbers" puts a number on every named control of the window in front; "click 2" then presses that control.
/// Both work without an AI, which helps with controls that are hard to name.
public final class NumberedControls: Sendable {
    static let shared = NumberedControls()
    static let limit = 48
    static let lifetime = Duration.seconds(20)
    private static let badge = CGSize(width: 30, height: 24)
    /// A control that moved further than this is not the one that got the number.
    private static let tolerance = 4.0

    enum Command: Equatable {
        case show, hide
        case pick(Int)
    }

    private struct Shown {
        let controls: [UIElementSummary]
        let bundleID: String
        let windowNumber: UInt32
        let until: ContinuousClock.Instant
    }

    private let shown = Mutex<Shown?>(nil)

    static func command(in goal: String) -> Command? {
        let words = goal.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " .!?\n"))
            .replacing(/^(?:(?:hey )?zeus[ ,]+)?(?:(?:can|could) you )?(?:please )?/, with: "")
            .replacing(/,? please$/, with: "")
        if ["show numbers", "show the numbers", "number the buttons"].contains(words) { return .show }
        if ["hide numbers", "hide the numbers"].contains(words) { return .hide }
        guard let match = words.wholeMatch(of: /(?:click|press|tap)(?: on)?(?: number| button)? ([a-z]+|\d{1,2})/) else { return nil }
        let number = Int(match.1) ?? spoken.firstIndex(of: String(match.1)).map { $0 + 1 }
        return number.map(Command.pick)
    }

    private static let spoken = ["one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve"]

    /// Named controls whose badges do not cover each other.
    static func choose(from elements: [UIElementSummary]) -> [UIElementSummary] {
        var badges: [CGRect] = []
        var chosen: [UIElementSummary] = []
        for element in elements where chosen.count < limit && !(element.title.isEmpty && element.label.isEmpty) {
            let place = CGRect(origin: CGPoint(x: element.frameX, y: element.frameY), size: badge)
            guard !badges.contains(where: place.intersects) else { continue }
            badges.append(place)
            chosen.append(element)
        }
        return chosen
    }

    /// Remembers what the numbers stand for and returns the badges to draw.
    func show(_ snapshot: AccessibilitySnapshot, now: ContinuousClock.Instant = .now) -> [ScreenAnnotation] {
        let controls = Self.choose(from: snapshot.elements)
        shown.withLock {
            $0 = controls.isEmpty ? nil : Shown(controls: controls, bundleID: snapshot.windowContext.frontmostBundleID,
                                                windowNumber: snapshot.windowContext.windowNumber, until: now + Self.lifetime)
        }
        return controls.enumerated().map { index, control in
            ScreenAnnotation(style: .step, logicalX: control.frameX, logicalY: control.frameY, stepNumber: index + 1, label: "",
                             ttlSeconds: Self.lifetime / .seconds(1))
        }
    }

    func hide() { shown.withLock { $0 = nil } }

    /// While no numbers are on the screen, "press 2" can mean a key or a button called 2.
    func areShown(now: ContinuousClock.Instant = .now) -> Bool {
        shown.withLock { $0.map { now < $0.until } ?? false }
    }

    /// The control with this number, if it is still exactly where it was. Each list is good for one choice.
    func take(_ number: Int, from snapshot: AccessibilitySnapshot, now: ContinuousClock.Instant = .now) -> Choice? {
        let list = shown.withLock { list in
            defer { list = nil }
            return list
        }
        guard let list, now < list.until, list.controls.indices.contains(number - 1) else { return nil }
        let choice = Choice(number: number, control: list.controls[number - 1], bundleID: list.bundleID, windowNumber: list.windowNumber)
        return choice.current(in: snapshot) == nil ? nil : choice
    }

    /// A chosen control and the window it is in.
    struct Choice: Sendable {
        let number: Int
        let control: UIElementSummary
        fileprivate let bundleID: String
        fileprivate let windowNumber: UInt32

        /// The control as it is now, or nil when it or its window is no longer the same.
        func current(in snapshot: AccessibilitySnapshot) -> UIElementSummary? {
            guard bundleID == snapshot.windowContext.frontmostBundleID, windowNumber == snapshot.windowContext.windowNumber else { return nil }
            return snapshot.elements.first { element in
                element.role == control.role && element.title == control.title && element.label == control.label
                    && zip([element.frameX, element.frameY, element.frameWidth, element.frameHeight],
                           [control.frameX, control.frameY, control.frameWidth, control.frameHeight]).allSatisfy { abs($0 - $1) <= tolerance }
            }
        }

        var pressed: String { "Pressed number \(number), “\(control.title.isEmpty ? control.label : control.title)”." }

        static func gone(_ number: Int) -> String {
            "Nothing was pressed: number \(number) is not there, or the window has changed. Say \"show numbers\" again."
        }
    }
}
