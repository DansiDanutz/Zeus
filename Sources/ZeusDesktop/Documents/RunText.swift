import Foundation

/// Text in Word and PowerPoint: a paragraph is a row of runs, each with its own look. A word can be spread over several.
struct RunText {
    private enum Piece {
        case text(XMLElement, String)
        /// A line break, tab, picture or anything else that a text cannot go across.
        case other
    }

    struct Match {
        fileprivate let parts: [(element: XMLElement, range: Range<String.Index>)]
        let paragraph: XMLElement
    }

    let paragraph: XMLElement
    private let pieces: [Piece]
    /// The words, with a line break where something else stands.
    let text: String

    init(_ paragraph: XMLElement) {
        self.paragraph = paragraph
        var found: [Piece] = []
        func look(_ element: XMLElement) {
            for child in element.elements {
                switch child.localName {
                case "t": found.append(.text(child, child.stringValue ?? ""))
                case "rPr", "pPr", "endParaRPr", "proofErr", "bookmarkStart", "bookmarkEnd", "lastRenderedPageBreak": continue
                // What was deleted or belongs to the inside of a field is not on the page.
                case "delText", "instrText", "delInstrText", "p": continue
                case "r", "hyperlink", "ins", "moveTo", "fldSimple", "fld", "smartTag", "sdt", "sdtContent": look(child)
                default: found.append(.other)
                }
            }
        }
        look(paragraph)
        pieces = found
        text = found.map { if case let .text(_, text) = $0 { text } else { "\n" } }.joined()
    }

    /// The paragraphs below an element, without the second copy that is kept for older programs.
    static func paragraphs(in root: XMLElement) -> [RunText] {
        root.all("p").filter { !$0.around.contains { $0.localName == "Fallback" } }.map(RunText.init)
    }

    func matches(of wanted: String) -> [Match] {
        var found: [Match] = [], from = text.startIndex
        while let range = text.range(of: wanted, options: .literal, range: from..<text.endIndex) {
            from = range.upperBound
            var parts: [(XMLElement, Range<String.Index>)] = [], at = 0
            let start = text.distance(from: text.startIndex, to: range.lowerBound), end = text.distance(from: text.startIndex, to: range.upperBound)
            for piece in pieces {
                guard case let .text(element, words) = piece else { at += 1; continue }
                let low = max(start, at) - at, high = min(end, at + words.count) - at
                if low < high { parts.append((element, words.index(words.startIndex, offsetBy: low)..<words.index(words.startIndex, offsetBy: high))) }
                at += words.count
            }
            found.append(Match(parts: parts, paragraph: paragraph))
        }
        return found
    }
}

extension RunText.Match {
    /// Why it cannot be replaced without losing something. Nil when it can.
    var obstacle: String? {
        let looks = Set(parts.map { part in part.element.around.first { $0.localName == "r" }?.first("rPr").map { Self.look($0) } ?? "" })
        if looks.count > 1 { return "it is written in several styles, and one of them would be lost" }
        for element in parts.map(\.element) {
            let names = element.around.map { $0.localName ?? "" }
            if !Set(names).isDisjoint(with: ["ins", "moveTo", "moveFrom", "del"]) { return "it is part of a tracked change" }
            if !Set(names).isDisjoint(with: ["fldSimple", "fld"]) || isInField(element) { return "it is a field that is filled in automatically" }
            if names.contains("AlternateContent") { return "it is in a text box that is stored twice" }
            if element.around.contains(where: { $0.localName == "sdt" && $0.first("sdtPr")?.first("dataBinding") != nil }) { return "it is filled in from other data" }
        }
        return nil
    }

    private static func look(_ properties: XMLElement) -> String {
        properties.elements.filter { !["lang", "noProof"].contains($0.localName) }.map(\.xmlString).sorted().joined()
            + (properties.attributes ?? []).filter { !["lang", "dirty", "err", "smtClean"].contains($0.localName) }.map(\.xmlString).sorted().joined(separator: " ")
    }

    /// Between "begin" and "end" of a field, which can begin in an earlier run.
    private func isInField(_ element: XMLElement) -> Bool {
        var depth = 0
        func look(_ node: XMLElement) -> Bool {
            for child in node.elements {
                if child === element { return true }
                if child.localName == "fldChar" { depth += child.value("fldCharType") == "begin" ? 1 : child.value("fldCharType") == "end" ? -1 : 0 }
                if look(child) { return true }
            }
            return false
        }
        return look(paragraph) && depth > 0
    }

    /// The new words take the place and the look of the first part. Later matches go first, so that places stay true.
    func replace(with text: String) {
        for (index, part) in parts.enumerated().reversed() {
            var words = part.element.stringValue ?? ""
            words.replaceSubrange(part.range, with: index == 0 ? text : "")
            part.element.stringValue = words
            // Without this, Word drops spaces at the ends.
            if part.element.uri?.contains("wordprocessingml") == true, words != words.trimmingCharacters(in: .whitespaces),
               let space = XMLNode.attribute(withName: "xml:space", stringValue: "preserve") as? XMLNode {
                part.element.removeAttribute(forName: "xml:space")
                part.element.addAttribute(space)
            }
        }
    }
}
