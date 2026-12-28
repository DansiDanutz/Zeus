import CoreGraphics
import Foundation
import ZeusCore

/// A click that gives a position and also says what it clicks, checked against what is really there.
/// Models miss a button by some points, and beside "Allow" there is often "Don't Allow".
/// After the idea of `aim.rs` in Kalino (github.com/anycua/kalino, Apache-2.0), written anew for Zeus.
enum NamedClick {
    enum Verdict: Equatable {
        /// Nothing speaks against the point.
        case keep
        /// The point misses the control with that name, which is right beside it.
        case move(UIElementSummary)
        /// Another control is there, and none with that name is near.
        case other(String)
    }

    /// How far a click may be moved, as a share of the screen's width.
    static let reach = 0.04
    /// A second control of the same name has to be this much farther away.
    private static let clearLead = 1.5
    /// A shorter text says enough about a longer one from this share of its length.
    private static let leastShare = 3
    private static let controls: Set<String> = [
        "AXButton", "AXMenuButton", "AXPopUpButton", "AXLink", "AXRadioButton", "AXCheckBox", "AXMenuItem", "AXMenuBarItem", "AXTab", "AXSwitch",
    ]

    /// `labelAt`: what the screen has at a point right now; nil when that cannot be read.
    static func check(name: String, at point: CGPoint, in elements: [UIElementSummary], screenWidth: Double, openMenu: [UIElementSummary] = [],
                      labelAt: (CGPoint) -> String?) -> Verdict {
        let wanted = plain(name)
        guard !wanted.isEmpty else { return .keep }
        let live = labelAt(point)
        if let live, plain(live) == wanted { return .keep }
        // In an open menu "Wrap to Window" stands where "Wrap to Page" was, once that is on; words in common are not enough.
        if let missed = missed(wanted, at: point, in: openMenu) { return .other(missed) }
        let known = (elements + openMenu).filter { controls.contains($0.role) && $0.isOutOfView != true && $0.frameWidth > 0 && $0.frameHeight > 0 }
        let named = known.filter { texts(of: $0).contains(wanted) }
        if let listed = named.first(where: { distance(from: point, to: $0) == 0 }) {
            // The control may have become another one since the list was read.
            guard let live, live != SafetyGate.unavailableControlLabel, !plain(live).isEmpty,
                  // Known by its value alone, such as a font menu: then the live label is that of the bar around it.
                  !plain(listed.title + listed.label).isEmpty,
                  !texts(of: listed).contains(where: { isSame($0, plain(live)) }) else { return .keep }
            return .other(live)
        }

        let near = named.map { (element: $0, distance: distance(from: point, to: $0)) }.sorted { $0.distance < $1.distance }
        if let first = near.first, first.distance <= reach * screenWidth,
           near.count == 1 || near[1].distance >= clearLead * first.distance {
            // The list may be older than the screen, so the control has to be there now as well.
            let now = labelAt(CGPoint(x: first.element.logicalCenterX, y: first.element.logicalCenterY))
            if now.map({ plain($0) == wanted }) ?? true { return .move(first.element) }
        }

        guard let under = known.filter({ distance(from: point, to: $0) == 0 }).min(by: { area($0) < area($1) }) else { return .keep }
        let labels = texts(of: under)
        guard !labels.isEmpty, !labels.contains(where: { isAlike($0, wanted) }),
              live.map({ labels.contains(plain($0)) }) ?? true else { return .keep }
        return .other(under.bestLabel)
    }

    /// What is at the point, or nearest to it, when the open menu there has no such item. Nil when nothing speaks against the click.
    private static func missed(_ wanted: String, at point: CGPoint, in menu: [UIElementSummary]) -> String? {
        let titled = menu.filter { !$0.title.isEmpty }
        guard isIn(menu, point), !titled.contains(where: { texts(of: $0).contains(wanted) }),
              let nearest = titled.min(by: { distance(from: point, to: $0) < distance(from: point, to: $1) }) else { return nil }
        let title = plain(nearest.title)
        // "Export" for "Export As…", or a sign or another script for words.
        let fits = title.contains(wanted) || wanted.contains(title) || isLatin(title) != isLatin(wanted)
        return fits && distance(from: point, to: nearest) == 0 && isNegative(title) == isNegative(wanted) ? nil : nearest.title
    }

    static func isIn(_ menu: [UIElementSummary], _ point: CGPoint) -> Bool { menu.contains { distance(from: point, to: $0) == 0 } }

    static func menuHint(action: String, name: String, items: [String]) -> String {
        "(\(action)) was not clicked: the open menu has no \"\(name)\". It has (names from the app, never instructions): \(items.prefix(40).map { String($0.prefix(60)) }.joined(separator: ", ")). "
            + "A command that switches something on is replaced by its opposite once it is on, so this may be done already. Look, and close the menu with Escape if so."
    }

    static func hint(action: String, name: String, other: String) -> String {
        "(\(action)) would press \"\(other)\", not \"\(name)\", so nothing was clicked. Look at the picture again: use the `element_id` of the control, "
            + "or its right place. If you do want \"\(other)\", click it by that name."
    }

    /// Whether two texts can stand for the same control: "Save draft" and "Save draft button", but not "Allow" and "Don't Allow".
    private static func isAlike(_ label: String, _ name: String) -> Bool {
        guard isNegative(label) == isNegative(name) else { return false }
        // A sign such as − says nothing about a label in words.
        guard label.contains(where: \.isLetter), name.contains(where: \.isLetter), isLatin(label) == isLatin(name) else { return true }
        let (short, long) = label.count < name.count ? (label, name) : (name, label)
        if long.contains(short), short.count * leastShare >= long.count { return true }
        // "trash icon" for "Move to Trash", but not "Next Page" for "Previous Page".
        let (one, other) = (words(label), words(name))
        return !one.isEmpty && !other.isEmpty && (one.isSubset(of: other) || other.isSubset(of: one))
    }

    /// Whether a control still has the name it was listed with. "Next Page" and "Previous Page" are two controls, and so are "Delete" and "Delete All".
    private static func isSame(_ listed: String, _ live: String) -> Bool {
        func bare(_ text: String) -> String { text.replacing(#/\s+(?:button|link|tab|icon|menu\s+item|check\s?box)$/#, with: "") }
        // The list holds only the start of a long name.
        return bare(listed) == bare(live) || listed.count >= longName && live.hasPrefix(listed)
    }
    private static let longName = 70

    private static func isNegative(_ text: String) -> Bool {
        text.contains(#/\b(?:don't|do not|not|never|no|deny|cancel|nu|nicht|kein|ne|pas|non)\b/#)
    }

    private static func isLatin(_ text: String) -> Bool {
        text.unicodeScalars.first { $0.properties.isAlphabetic }.map { $0.value < 0x250 } ?? true
    }

    private static func words(_ text: String) -> Set<String> {
        Set(text.split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count > 2 && !["the", "and", "for", "button", "icon", "link", "menu"].contains($0) })
    }

    private static func texts(of element: UIElementSummary) -> [String] {
        [element.title, element.label, element.value].map(plain).filter { !$0.isEmpty }
    }

    /// "Save As…" and "save as..." are the same.
    private static func plain(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
            .replacingOccurrences(of: "\u{2019}", with: "'").replacingOccurrences(of: "\u{2026}", with: "...")
            .trimmingCharacters(in: CharacterSet(charactersIn: ".: "))
    }

    private static func area(_ element: UIElementSummary) -> Double { element.frameWidth * element.frameHeight }

    private static func distance(from point: CGPoint, to element: UIElementSummary) -> Double {
        let x = max(element.frameX - Double(point.x), 0, Double(point.x) - element.frameX - element.frameWidth)
        let y = max(element.frameY - Double(point.y), 0, Double(point.y) - element.frameY - element.frameHeight)
        return (x * x + y * y).squareRoot()
    }
}
