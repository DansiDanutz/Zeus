import Foundation
import PDFKit
import ZeusCore

/// Reads PDF, Excel, Word, PowerPoint and CSV files, and makes small changes that leave the rest of the file alone.
public struct DocumentCapability: NativeCapability {
    public let name = "Documents"
    public let operations: [NativeCommand.Operation] = [.readDocument, .editDocument]
    public let support = "Reads PDF (with page numbers), Excel .xlsx, Word .docx, PowerPoint .pptx and CSV. Changes values of cells in .xlsx and CSV, and words in .docx and .pptx, into the same file, whose old version then goes to the Trash, or a new one. "
        + "Refused, so that nothing is lost: formulas, merged, protected, signed or encrypted files, tracked changes, words in several styles, the formats before 2007, scanned pages without text."
    private static let longestText = 9_000
    /// Between the change and the look at it; tests use it to spoil the result.
    private let afterwards: @Sendable (URL) -> Void

    private let trash: @Sendable (URL) throws -> Void

    public init(trash: @escaping @Sendable (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }, afterwards: @escaping @Sendable (URL) -> Void = { _ in }) {
        (self.trash, self.afterwards) = (trash, afterwards)
    }

    public func bundleID(for operation: NativeCommand.Operation) -> String? { nil }
    public func access(for operation: NativeCommand.Operation) -> NativeAccess { .allowed }
    public func requestAccess(for operation: NativeCommand.Operation) async -> NativeAccess { .allowed }

    // MARK: - Reading

    public func read(_ command: NativeCommand) async throws -> NativeReading {
        let file = try FilePolicy.existing(command["file"] ?? "")
        let (heading, lines) = switch file.pathExtension.lowercased() {
        case "pdf": try Self.pdf(file, pages: command["pages"])
        case "xlsx": try Self.table(Workbook(try Self.package(file)), command)
        case "csv", "tsv": try Self.table(CSVTable(try Self.data(file)), command)
        case "docx": ("Word document", try WordDocument(try Self.package(file)).paragraphs())
        case "pptx": try Self.slides(SlideDocument(try Self.package(file)), pages: command["pages"])
        case let other: throw NativeFailure.refused(Self.unsupported(other))
        }
        return NativeReading(heading: "\(heading) \(file.path)", lines: Self.cut(lines), files: [file.path])
    }

    private static func unsupported(_ ending: String) -> String {
        "Zeus cannot read or change \(ending.isEmpty ? "files without an ending" : ".\(ending) files") this way. It can do .pdf (only read), .xlsx, .docx, .pptx, .csv and .tsv."
    }

    private static func cut(_ lines: [String]) -> [String] {
        var left = longestText, kept: [String] = []
        for line in lines {
            guard left > 0 else { return kept + ["… \(lines.count - kept.count) more lines; ask for certain pages, a sheet or a range"] }
            kept.append(line.count > left ? line.prefix(left) + "…" : line)
            left -= line.count
        }
        return kept.isEmpty ? ["It holds no text."] : kept
    }

    private static func data(_ file: URL) throws -> Data {
        guard (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 <= ZipPackage.largestFile else { throw NativeFailure.refused("The file is larger than 100 MB.") }
        return try FilesCapability.reporting(file) { try Data(contentsOf: file) }
    }

    private static func package(_ file: URL) throws -> ZipPackage { try ZipPackage(try data(file)) }

    /// "2", "2-4" or "1,3": page numbers from 1.
    static func pages(_ text: String?, of count: Int) throws -> [Int] {
        guard let text else { return count > 0 ? Array(1...count) : [] }
        let pages = try text.split(whereSeparator: { ",\n".contains($0) }).flatMap { part -> [Int] in
            let ends = part.split(separator: "-").map { Int($0.trimmingCharacters(in: .whitespaces)) }
            guard let first = ends.first ?? nil, let last = ends.last ?? nil, ends.count <= 2, first >= 1, first <= last, last <= count else { throw NativeFailure.notFound("There are no pages \"\(part)\"; there are \(count).") }
            return Array(first...last)
        }
        guard !pages.isEmpty else { throw NativeFailure.notFound("There are \(count) pages; none was named.") }
        return pages
    }

    private static func pdf(_ file: URL, pages: String?) throws -> (String, [String]) {
        guard let document = PDFDocument(data: try data(file)) else { throw NativeFailure.refused("The PDF is damaged and cannot be read.") }
        guard !document.isLocked else { throw NativeFailure.refused("The PDF is protected with a password. Only the person can open it.") }
        guard document.allowsCopying else { throw NativeFailure.refused("The PDF does not allow its text to be copied.") }
        var isEmpty = true
        let lines = try Self.pages(pages, of: document.pageCount).flatMap { number -> [String] in
            let text = document.page(at: number - 1)?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !text.isEmpty { isEmpty = false }
            return ["[page \(number)]" + (text.isEmpty ? " no text, perhaps a picture" : "")] + text.split(whereSeparator: \.isNewline).map(String.init)
        }
        guard !isEmpty else { throw NativeFailure.refused("These pages hold no text; they are probably scanned pictures. Open the PDF to look at them.") }
        return ("PDF with \(document.pageCount) pages", lines)
    }

    private static func area(_ command: NativeCommand) throws -> (from: CellPlace, to: CellPlace)? {
        guard let text = command["range"] else { return nil }
        guard let area = CellPlace.area(text) else { throw NativeFailure.refused("\"\(text)\" is not a range like A1:D20.") }
        return area
    }

    private static func table(_ book: Workbook, _ command: NativeCommand) throws -> (String, [String]) {
        let area = try area(command)
        let sheets = try command["sheet"].map { [try book.sheet($0)] } ?? book.sheets
        return ("Excel workbook with the sheets \(book.sheets.map(\.name).joined(separator: ", ")):", try sheets.flatMap { sheet in
            let cells = try book.cells(in: sheet.part).filter { cell in area.map(cell.place.isIn) ?? true }
            return ["[sheet \(sheet.name)]"] + Dictionary(grouping: cells, by: \.place.row).sorted { $0.key < $1.key }.map { row in
                row.value.map { "\($0.place.name): \($0.text)" + ($0.formula.map { " (=\($0))" } ?? "") }.joined(separator: " | ")
            }
        })
    }

    private static func table(_ table: CSVTable, _ command: NativeCommand) throws -> (String, [String]) {
        let area = try area(command)
        return ("Table with \(table.values.count) rows", table.values.enumerated().compactMap { row, values in
            let cells = values.enumerated().map { (CellPlace(column: $0.offset + 1, row: row + 1), $0.element) }.filter { cell in area.map(cell.0.isIn) ?? true }
            return cells.isEmpty ? nil : cells.map { "\($0.0.name): \($0.1)" }.joined(separator: " | ")
        })
    }

    private static func slides(_ document: SlideDocument, pages: String?) throws -> (String, [String]) {
        ("Presentation with \(document.slides.count) slides", try Self.pages(pages, of: document.slides.count).flatMap { ["[slide \($0)]"] + (try document.texts($0)) })
    }

    // MARK: - Changing

    /// What the file becomes, and how to see in a file whether it holds that.
    private struct Change {
        let data: Data
        let preview: String
        let note: String
        /// Each way in which the file that was read again is not right.
        let problems: @Sendable (Data) throws -> [String]
    }

    public func propose(_ command: NativeCommand) async throws -> NativeProposal {
        let file = try FilePolicy.existing(command["file"] ?? "").resolvingSymlinksInPath(), ending = file.pathExtension.lowercased()
        let target = try command["save_as"].map(FilePolicy.url) ?? file
        let isNew = target.path.lowercased() != file.path.lowercased()
        if isNew {
            _ = try FilePolicy.folder(target.deletingLastPathComponent().path)
            guard target.pathExtension.lowercased() == ending else { throw NativeFailure.refused("The new file must keep the ending .\(ending).") }
            guard !FileManager.default.fileExists(atPath: target.path) else { throw NativeFailure.refused("There already is \(target.path). Nothing was changed. Free: \(FilePolicy.freeName(for: target)).") }
        } else if Self.hasOfficeLock(for: file) {
            throw NativeFailure.refused("\(file.lastPathComponent) is open in Office. Close it there first, or give a save_as. Nothing was changed.")
        }
        let original = try Self.data(file), change = try Self.change(command, original, ending)
        let afterwards = afterwards, trash = trash, known = Fingerprint(file)
        let preview = "\(change.preview) in \(file.path)" + (isNew ? ", saved as \(target.path); the original stays as it is" : "; the old version goes to the Trash")
        return NativeProposal(command: command, preview: preview, destination: target.path, apply: {
            guard Fingerprint(file) == known else { throw NativeFailure.refused("\(file.lastPathComponent) was changed meanwhile. Nothing was changed.") }
            // It has to be right before it takes the place of the original.
            let wrong = try change.problems(change.data)
            guard wrong.isEmpty else { throw NativeFailure.refused("The changed document would not be right: \(wrong.joined(separator: " ")) Nothing was changed.") }
            try Self.write(change.data, to: target, isNew: isNew, trash: trash)
            afterwards(target)
            return target.path
        }, check: { _ in
            var problems = try change.problems(try Self.data(target))
            if isNew, Fingerprint(file) != known { problems.append("The original is not as it was.") }
            return NativeCheck(observed: target.path, problems: problems, files: [target.path], note: change.note)
        })
    }

    /// Detects active Microsoft Office lock files, including macOS truncated `~$` names for longer stems.
    static func hasOfficeLock(for file: URL) -> Bool {
        let folder = file.deletingLastPathComponent()
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return false }
        let ext = file.pathExtension.lowercased()
        let exact = "~$\(file.lastPathComponent)"
        let fileStem = file.deletingPathExtension().lastPathComponent.lowercased()
        return entries.contains { name in
            guard name.hasPrefix("~$") else { return false }
            if name.caseInsensitiveCompare(exact) == .orderedSame { return true }
            let entryExt = (name as NSString).pathExtension.lowercased()
            guard entryExt == ext else { return false }
            let lockStem = String((name as NSString).deletingPathExtension.dropFirst(2)).lowercased()
            // Office writes "~$" over the first one or two letters of a longer name.
            return lockStem.count >= 4 && [1, 2].contains { lockStem == fileStem.dropFirst($0) }
        }
    }

    private static func write(_ data: Data, to target: URL, isNew: Bool, trash: (URL) throws -> Void) throws {
        try FilesCapability.reporting(target) {
            let waiting = target.deletingLastPathComponent().appendingPathComponent(".zeus-\(UUID().uuidString).\(target.pathExtension)")
            defer { try? FileManager.default.removeItem(at: waiting) }
            try data.write(to: waiting)
            if isNew {
                try FileManager.default.moveItem(at: waiting, to: target)
            } else {
                // Preserve permissions, creation date, and Finder tags on the replacement before trashing the original in place.
                if let attrs = try? FileManager.default.attributesOfItem(atPath: target.path) {
                    var preserved: [FileAttributeKey: Any] = [:]
                    if let perms = attrs[.posixPermissions] { preserved[.posixPermissions] = perms }
                    if let created = attrs[.creationDate] { preserved[.creationDate] = created }
                    if !preserved.isEmpty { try? FileManager.default.setAttributes(preserved, ofItemAtPath: waiting.path) }
                }
                if let tags = (try? target.resourceValues(forKeys: [.tagNamesKey]))?.tagNames, !tags.isEmpty {
                    try? (waiting as NSURL).setResourceValue(tags, forKey: .tagNamesKey)
                }
                // Stays beside it until the new version is in its place.
                let safe = target.deletingLastPathComponent().appendingPathComponent(".zeus-old-\(UUID().uuidString).\(target.pathExtension)")
                defer { try? FileManager.default.removeItem(at: safe) }
                try FileManager.default.copyItem(at: target, to: safe)
                do { try trash(target) } catch { throw NativeFailure.refused("The old version could not be put into the Trash, so nothing was changed: \(error.localizedDescription)") }
                do { try FileManager.default.moveItem(at: waiting, to: target) } catch {
                    if !FileManager.default.fileExists(atPath: target.path) { try FileManager.default.moveItem(at: safe, to: target) }
                    throw NativeFailure.refused("The new version could not be saved, so \(target.lastPathComponent) is as it was: \(error.localizedDescription)")
                }
            }
        }
    }

    private static func change(_ command: NativeCommand, _ original: Data, _ ending: String) throws -> Change {
        let isTable = ["xlsx", "csv", "tsv"].contains(ending), given = Set(command.fields.keys)
        guard isTable || ["docx", "pptx"].contains(ending) else {
            throw NativeFailure.refused(ending == "pdf" ? "Zeus only reads PDF files." : unsupported(ending))
        }
        let misplaced = given.intersection(isTable ? ["find", "with", "all", "slide"] : ending == "pptx" ? ["cells"] : ["cells", "slide"])
        guard misplaced.isEmpty else { throw NativeFailure.refused("\(misplaced.sorted().joined(separator: ", ")) cannot be used with a .\(ending) file.") }
        return isTable ? try tableChange(command, original, ending) : try wordChange(command, original, ending)
    }

    private static func tableChange(_ command: NativeCommand, _ original: Data, _ ending: String) throws -> Change {
        let changes = try command.list("cells").map(CellChange.init)
        guard !changes.isEmpty, changes.count <= 500 else { throw NativeFailure.refused("Name between 1 and 500 cells, one per line, like B2=5.") }
        let names = "Set " + changes.map { "\($0.sheet.map { "\($0)!" } ?? "")\($0.place.name) to \($0.value.isEmpty ? "nothing" : "\"\($0.value)\"")" }.joined(separator: ", ")
        if ending != "xlsx" {
            let before = try CSVTable(original), after = try before.setting(changes), data = try after.data()
            return Change(data: data, preview: names, note: "", problems: { saved in try CSVTable(saved) == after && saved == data ? [] : ["The table does not hold the new values."] })
        }
        let book = try Workbook(try ZipPackage(original)), package = try book.setting(changes)
        let parts = try Set(changes.map { try book.sheet($0.sheet).part }).union(["xl/workbook.xml"])
        let wanted = try expected(book, changes)
        return Change(data: package.data, preview: names, note: book.hasFormulas ? "The formulas are worked out again when the workbook is opened; until then their old results are stored." : "", problems: { saved in
            let saved = try Workbook(try ZipPackage(saved))
            return try untouched(original, saved.package, except: parts) + wanted.flatMap { part, cells in
                let found = try saved.cells(in: part)
                return zip(found.map { "\($0.place.name)=\($0.text)=\($0.formula ?? "")" }, cells).contains { $0 != $1 } || found.count != cells.count ? ["The cells are not what was asked for."] : []
            }
        })
    }

    /// Every cell of the changed sheets as it has to be afterwards, the untouched ones included.
    private static func expected(_ book: Workbook, _ changes: [CellChange]) throws -> [String: [String]] {
        var result: [String: [String]] = [:]
        for (part, changes) in Dictionary(grouping: changes, by: { (try? book.sheet($0.sheet).part) ?? "" }) {
            let new = Dictionary(changes.map { ($0.place, $0.value) }, uniquingKeysWith: { $1 })
            let kept = try book.cells(in: part).filter { new[$0.place] == nil }.map { ($0.place, $0.text, $0.formula ?? "") }
            let set = new.filter { !$0.value.isEmpty }.map { place, value in
                (place, value.hasPrefix("'") ? String(value.dropFirst()) : ["TRUE", "FALSE"].contains(value.uppercased()) ? value.uppercased() : value.replacing(#/^(\d{4}-\d\d-\d\d) (\d\d:\d\d)$/#) { "\($0.1)T\($0.2)" }, "")
            }
            result[part] = (kept + set).sorted { ($0.0.row, $0.0.column) < ($1.0.row, $1.0.column) }.map { "\($0.0.name)=\($0.1)=\($0.2)" }
        }
        return result
    }

    private static func wordChange(_ command: NativeCommand, _ original: Data, _ ending: String) throws -> Change {
        guard let wanted = command["find"], let text = command["with"] else { throw NativeFailure.refused("Say find and with: the words that are there, and the new ones.") }
        let slide = try command["slide"].map { text in
            guard let number = Int(text) else { throw NativeFailure.refused("\"\(text)\" is not the number of a slide.") }
            return number
        }
        let package = try ZipPackage(original), all = command.isOn("all")
        let (changed, count) = ending == "docx" ? try WordDocument(package).replacing(wanted, with: text, all: all) : try SlideDocument(package).replacing(wanted, with: text, slide: slide, all: all)
        let parts = Set(zip(package.names, changed.names).filter { package.part($0.0) != changed.part($0.1) }.map(\.0)), after = try texts(changed, ending)
        let before = try texts(package, ending)
        return Change(data: changed.data, preview: "Replace \"\(wanted)\" with \"\(text)\"\(count == 1 ? "" : " in \(count) places")\(slide.map { " on slide \($0)" } ?? "")", note: "", problems: { saved in
            let saved = try ZipPackage(saved), now = try texts(saved, ending)
            // The words that were read before, changed in a plain text, have to be the ones that are there now.
            let isRight = now == after && now.count == before.count && zip(before, now).allSatisfy { $0 == $1 || $0.replacingOccurrences(of: wanted, with: text) == $1 }
            return try untouched(original, saved, except: parts) + (isRight ? [] : ["The words are not what was asked for."])
        })
    }

    private static func texts(_ package: ZipPackage, _ ending: String) throws -> [String] {
        guard ending == "pptx" else { return try WordDocument(package).paragraphs() }
        let document = try SlideDocument(package)
        return try document.slides.indices.flatMap { try document.texts($0 + 1) }
    }

    /// Every other part, packed as it was.
    private static func untouched(_ original: Data, _ saved: ZipPackage, except changed: Set<String>) throws -> [String] {
        let before = try ZipPackage(original)
        guard before.names == saved.names else { return ["A part of the document is missing."] }
        return before.names.contains { !changed.contains($0) && before.part($0) != saved.part($0) } ? ["Another part of the document was changed."] : []
    }
}
