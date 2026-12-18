import CoreGraphics
import Foundation
import ZeusCore

public struct ResolvedSemanticTarget: Sendable, Equatable {
    public let logicalPoint: CGPoint
    public let label: String
    public let via: String
    public let score: Double
    public let elementID: Int?

    public init(
        logicalPoint: CGPoint,
        label: String,
        via: String,
        score: Double,
        elementID: Int? = nil
    ) {
        self.logicalPoint = logicalPoint
        self.label = label
        self.via = via
        self.score = score
        self.elementID = elementID
    }
}

/// Deterministic Freefall-style semantic resolver (`@"search box"`, `"second result"`, `"Export button"`)
/// across live macOS Accessibility elements first, then Apple Vision OCR items, at near-zero cost.
public enum SemanticTargetResolver {
    private static let textRoles: Set<String> = [
        "AXTextField", "AXTextArea", "AXSearchField", "AXComboBox",
    ]
    private static let buttonRoles: Set<String> = [
        "AXButton", "AXMenuButton", "AXPopUpButton", "AXLink",
        "AXCheckBox", "AXRadioButton", "AXTab", "AXMenuItem",
    ]
    private static let interactiveRoles: Set<String> = textRoles
        .union(buttonRoles)
        .union(["AXCell", "AXRow", "AXMenuBarItem", "AXDisclosureTriangle", "AXImage", "AXStaticText"])

    private static let roleHints: [String: Set<String>] = [
        "field": textRoles,
        "box": textRoles,
        "input": textRoles,
        "textbox": textRoles,
        "searchbox": textRoles,
        "bar": textRoles,
        "composer": textRoles,
        "button": buttonRoles,
        "btn": buttonRoles,
        "link": ["AXLink"],
        "checkbox": ["AXCheckBox"],
        "tab": ["AXTab", "AXRadioButton"],
        "menu": ["AXMenuItem", "AXMenuButton", "AXPopUpButton", "AXMenuBarItem"],
    ]

    private static let genericRoleWords: Set<String> = Set(roleHints.keys)

    private static let ordinals: [String: Int] = [
        "first": 1, "1st": 1,
        "second": 2, "2nd": 2,
        "third": 3, "3rd": 3,
        "fourth": 4, "4th": 4,
        "fifth": 5, "5th": 5,
        "sixth": 6, "6th": 6,
        "seventh": 7, "7th": 7,
        "eighth": 8, "8th": 8,
        "ninth": 9, "9th": 9,
        "tenth": 10, "10th": 10,
        "last": -1,
    ]

    private static let stopWords: Set<String> = [
        "the", "a", "an", "on", "in", "of", "to", "at", "for", "please",
        "that", "this", "it", "one", "item", "element", "named", "called",
        "labeled", "with", "list", "page", "screen", "window", "click",
        "press", "tap", "result", "entry", "row",
    ]

    public struct RankedAXMatch: Sendable, Equatable {
        public let target: ResolvedSemanticTarget
        public let isOrdinal: Bool
        public let scoreMargin: Double
    }

    public static func resolveAX(
        query: String,
        in elements: [UIElementSummary],
        threshold: Double = 0.5
    ) -> ResolvedSemanticTarget? {
        rankAX(query: query, in: elements, threshold: threshold)?.target
    }

    /// Scores live Accessibility elements and also reports whether an ordinal was specified
    /// and how much the top score beat the runner-up (for safe 0-VLM routing).
    public static func rankAX(
        query: String,
        in elements: [UIElementSummary],
        threshold: Double = 0.5
    ) -> RankedAXMatch? {
        let parsed = parseQuery(query)
        guard !parsed.contentWords.isEmpty || parsed.desiredRoles != nil || parsed.ordinal != nil else {
            return nil
        }

        var scored: [(element: UIElementSummary, score: Double)] = []
        for element in elements {
            guard element.frameWidth > 0, element.frameHeight > 0 else { continue }
            let score = scoreElement(
                contentWords: parsed.contentWords,
                desiredRoles: parsed.desiredRoles,
                candidate: element
            )
            if score >= threshold {
                scored.append((element, score))
            }
        }
        guard !scored.isEmpty else { return nil }

        if let ordinal = parsed.ordinal {
            let ordered = scored.sorted { lhs, rhs in
                if abs(lhs.element.logicalCenterY - rhs.element.logicalCenterY) > 12 {
                    return lhs.element.logicalCenterY < rhs.element.logicalCenterY
                }
                return lhs.element.logicalCenterX < rhs.element.logicalCenterX
            }
            let picked: (element: UIElementSummary, score: Double)?
            if ordinal == -1 {
                picked = ordered.last
            } else if ordinal >= 1, ordinal <= ordered.count {
                picked = ordered[ordinal - 1]
            } else {
                picked = nil
            }
            guard let chosen = picked else { return nil }
            let resolved = ResolvedSemanticTarget(
                logicalPoint: CGPoint(x: chosen.element.logicalCenterX, y: chosen.element.logicalCenterY),
                label: chosen.element.bestLabel,
                via: "ax",
                score: chosen.score,
                elementID: chosen.element.elementID
            )
            return RankedAXMatch(target: resolved, isOrdinal: true, scoreMargin: 1.0)
        }

        let sorted = scored.sorted { lhs, rhs in
            if abs(lhs.score - rhs.score) > 0.001 {
                return lhs.score > rhs.score
            }
            let lhsArea = lhs.element.frameWidth * lhs.element.frameHeight
            let rhsArea = rhs.element.frameWidth * rhs.element.frameHeight
            return lhsArea < rhsArea
        }
        guard let best = sorted.first else { return nil }
        let secondScore = sorted.count > 1 ? sorted[1].score : 0.0
        let resolved = ResolvedSemanticTarget(
            logicalPoint: CGPoint(x: best.element.logicalCenterX, y: best.element.logicalCenterY),
            label: best.element.bestLabel,
            via: "ax",
            score: best.score,
            elementID: best.element.elementID
        )
        return RankedAXMatch(target: resolved, isOrdinal: false, scoreMargin: best.score - secondScore)
    }

    public static func resolveOCR(
        query: String,
        in items: [OCRTextItem],
        threshold: Double = 0.5
    ) -> ResolvedSemanticTarget? {
        let parsed = parseQuery(query)
        let queryWords = parsed.contentWords.isEmpty ? parsed.allNonStopWords : parsed.contentWords
        guard !queryWords.isEmpty else { return nil }

        var scored: [(item: OCRTextItem, score: Double)] = []
        for item in items where item.confidence > 0 {
            let cw = Set(normalizeWords(item.text))
            guard !cw.isEmpty else { continue }
            let hitCount = queryWords.filter { w in
                cw.contains(w) || cw.contains(where: { x in x.count > 2 && (x.hasPrefix(w) || w.hasPrefix(x)) })
            }.count
            let score = Double(hitCount) / Double(queryWords.count)
            if score >= threshold {
                scored.append((item, min(1.0, score)))
            }
        }
        guard !scored.isEmpty else { return nil }

        if let ordinal = parsed.ordinal {
            let ordered = scored.sorted { lhs, rhs in
                if abs(lhs.item.logicalCenterY - rhs.item.logicalCenterY) > 12 {
                    return lhs.item.logicalCenterY < rhs.item.logicalCenterY
                }
                return lhs.item.logicalCenterX < rhs.item.logicalCenterX
            }
            let chosen: (item: OCRTextItem, score: Double)?
            if ordinal == -1 {
                chosen = ordered.last
            } else if ordinal >= 1, ordinal <= ordered.count {
                chosen = ordered[ordinal - 1]
            } else {
                chosen = nil
            }
            guard let chosen else { return nil }
            return ResolvedSemanticTarget(
                logicalPoint: CGPoint(x: chosen.item.logicalCenterX, y: chosen.item.logicalCenterY),
                label: chosen.item.text,
                via: "ocr",
                score: chosen.score
            )
        }

        guard let best = scored.max(by: { lhs, rhs in
            if abs(lhs.score - rhs.score) > 0.001 {
                return lhs.score < rhs.score
            }
            return lhs.item.confidence < rhs.item.confidence
        }) else {
            return nil
        }
        return ResolvedSemanticTarget(
            logicalPoint: CGPoint(x: best.item.logicalCenterX, y: best.item.logicalCenterY),
            label: best.item.text,
            via: "ocr",
            score: best.score
        )
    }

    // MARK: - Helpers

    private struct ParsedQuery {
        let ordinal: Int?
        let desiredRoles: Set<String>?
        let contentWords: [String]
        let allNonStopWords: [String]
    }

    private static func parseQuery(_ query: String) -> ParsedQuery {
        let tokens = normalizeWords(query)
        var ordinal: Int?
        var roles: Set<String> = []
        var contentWords: [String] = []
        var allNonStopWords: [String] = []

        for tok in tokens {
            if let ord = ordinals[tok], ordinal == nil {
                ordinal = ord
                continue
            }
            if let hinted = roleHints[tok] {
                roles.formUnion(hinted)
            }
            if !stopWords.contains(tok) {
                allNonStopWords.append(tok)
                if !genericRoleWords.contains(tok) {
                    contentWords.append(tok)
                }
            }
        }
        return ParsedQuery(
            ordinal: ordinal,
            desiredRoles: roles.isEmpty ? nil : roles,
            contentWords: contentWords,
            allNonStopWords: allNonStopWords
        )
    }

    private static func scoreElement(
        contentWords: [String],
        desiredRoles: Set<String>?,
        candidate: UIElementSummary
    ) -> Double {
        let combinedText = [
            candidate.title,
            candidate.label,
            candidate.value,
        ].joined(separator: " ")
        let cw = Set(normalizeWords(combinedText))

        var score: Double
        if contentWords.isEmpty {
            score = (desiredRoles != nil) ? 0.6 : 0.0
        } else {
            let hitCount = contentWords.filter { w in
                cw.contains(w) || cw.contains(where: { x in x.count > 2 && (x.hasPrefix(w) || w.hasPrefix(x)) })
            }.count
            score = Double(hitCount) / Double(contentWords.count)
        }

        if let desiredRoles {
            score = desiredRoles.contains(candidate.role) ? (score + 0.3) : (score * 0.5)
        }
        if candidate.role == "AXStaticText" {
            score *= 0.8
        } else if !interactiveRoles.contains(candidate.role) {
            score *= 0.6
        }
        return min(1.0, max(0.0, score))
    }

    public static func normalizeWords(_ text: String) -> [String] {
        var words: [String] = []
        var current = ""
        for scalar in text.lowercased().unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                current.unicodeScalars.append(scalar)
            } else if !current.isEmpty {
                words.append(singularize(current))
                current.removeAll(keepingCapacity: true)
            }
        }
        if !current.isEmpty {
            words.append(singularize(current))
        }
        return words
    }

    private static func singularize(_ token: String) -> String {
        if token.count > 3 && token.hasSuffix("s") && !token.hasSuffix("ss") {
            return String(token.dropLast())
        }
        return token
    }
}
