import Foundation

/// Replaces words in one part after another and says how often. Several places need a clear "all".
enum TextReplacement {
    static func apply(_ wanted: String, _ text: String, all: Bool, parts: [String], in package: ZipPackage) throws -> (package: ZipPackage, count: Int) {
        guard !wanted.isEmpty, !wanted.contains(where: \.isNewline), !text.contains(where: \.isNewline) else { throw NativeFailure.refused("The text to find and its replacement must be on one line each.") }
        let documents = try parts.map { (name: $0, document: try OfficeXML.part($0, in: package)) }
        let found = documents.map { entry in (entry.name, entry.document, RunText.paragraphs(in: entry.document.rootElement()!).map { $0.matches(of: wanted) }) }
        let matches = found.flatMap { $0.2 }.flatMap { $0 }
        guard !matches.isEmpty else { throw NativeFailure.notFound("\"\(wanted)\" is not in the document. Capital letters count. Nothing was changed.") }
        guard matches.count == 1 || all else {
            let places = found.flatMap { $0.2 }.filter { !$0.isEmpty }.prefix(5).compactMap { $0.first.map { "\"\(RunText($0.paragraph).text.prefix(60))\"" } }
            throw NativeFailure.ambiguous("\"\(wanted)\" is there \(matches.count) times. Use a longer text that is there once, or all: yes if every one is meant. It is in:", places)
        }
        if let obstacle = matches.lazy.compactMap(\.obstacle).first { throw NativeFailure.refused("\"\(wanted)\" cannot be replaced here: \(obstacle). Nothing was changed.") }
        var changed = package
        for (name, document, paragraphs) in found where paragraphs.contains(where: { !$0.isEmpty }) {
            for matches in paragraphs { matches.reversed().forEach { $0.replace(with: text) } }
            changed = changed.replacing(name, with: OfficeXML.data(document))
        }
        return (changed, matches.count)
    }
}

struct WordDocument {
    let package: ZipPackage
    static let body = "word/document.xml"

    init(_ package: ZipPackage) throws {
        guard package.names.contains(Self.body) else { throw NativeFailure.refused("This is not a Word document.") }
        self.package = package
    }

    /// The text itself, then headers, footers and notes.
    private var textParts: [String] { [Self.body] + package.names.filter { $0.contains(#/^word\/(?:header|footer|footnotes|endnotes)\d*\.xml$/#) }.sorted() }

    func paragraphs() throws -> [String] {
        try textParts.enumerated().flatMap { index, part -> [String] in
            let texts = RunText.paragraphs(in: try OfficeXML.part(part, in: package).rootElement()!).map(\.text).filter { !$0.allSatisfy(\.isWhitespace) }
            return index == 0 || texts.isEmpty ? texts : ["[\((part as NSString).lastPathComponent.replacingOccurrences(of: ".xml", with: ""))]"] + texts
        }
    }

    func replacing(_ wanted: String, with text: String, all: Bool) throws -> (package: ZipPackage, count: Int) {
        try OfficeXML.checkMayChange(package)
        if let settings = try package.contents("word/settings.xml"), let root = try OfficeXML.parse(settings, name: "settings").rootElement() {
            let isOn = { (element: XMLElement?) in element.map { !["0", "false", "off"].contains($0.value("val") ?? "1") } ?? false }
            if isOn(root.first("trackRevisions")) { throw NativeFailure.refused("The document records changes, and this one would not be recorded. Nothing was changed.") }
            if let protection = root.first("documentProtection"), !["0", "false"].contains(protection.value("enforcement") ?? "0") { throw NativeFailure.refused("The document is protected against changes. Nothing was changed.") }
        }
        return try TextReplacement.apply(wanted, text, all: all, parts: textParts, in: package)
    }
}

struct SlideDocument {
    let package: ZipPackage
    /// In the order in which they are shown.
    let slides: [String]
    private static let main = "ppt/presentation.xml"

    init(_ package: ZipPackage) throws {
        guard package.names.contains(Self.main) else { throw NativeFailure.refused("This is not a PowerPoint document.") }
        self.package = package
        let relations = try OfficeXML.relations(of: Self.main, in: package)
        slides = try OfficeXML.part(Self.main, in: package).rootElement()!.all("sldId").compactMap { slide in
            slide.attributes?.first { $0.localName == "id" && $0.prefix?.isEmpty == false }?.stringValue.flatMap { relations[$0] }
        }
    }

    func texts(_ number: Int) throws -> [String] {
        guard slides.indices.contains(number - 1) else { throw NativeFailure.notFound("There is no slide \(number); there are \(slides.count).") }
        return RunText.paragraphs(in: try OfficeXML.part(slides[number - 1], in: package).rootElement()!).map(\.text).filter { !$0.allSatisfy(\.isWhitespace) }
    }

    func replacing(_ wanted: String, with text: String, slide: Int?, all: Bool) throws -> (package: ZipPackage, count: Int) {
        try OfficeXML.checkMayChange(package)
        if let slide, !slides.indices.contains(slide - 1) { throw NativeFailure.notFound("There is no slide \(slide); there are \(slides.count).") }
        return try TextReplacement.apply(wanted, text, all: all, parts: slide.map { [slides[$0 - 1]] } ?? slides, in: package)
    }
}
