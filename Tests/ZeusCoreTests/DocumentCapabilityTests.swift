import AppKit
import Foundation
import PDFKit
import Synchronization
import Testing
@testable import ZeusCore
@testable import ZeusDesktop

/// Files that openpyxl, python-docx and python-pptx wrote, changed as copies in a folder of their own.
struct DocumentCapabilityTests {
    private func read(_ path: String, _ more: [String: String] = [:]) async throws -> [String] {
        try await DocumentCapability().read(NativeCommand(operation: "read_document", fields: ["file": path].merging(more) { $1 })).lines
    }

    @discardableResult
    private func edit(_ path: String, _ fields: [String: String], spoil: @escaping @Sendable (URL) -> Void = { _ in }) async throws -> NativeCheck {
        let proposal = try await DocumentCapability(trash: TestFolder.trash(in: URL(fileURLWithPath: path).deletingLastPathComponent()), afterwards: spoil).propose(NativeCommand(operation: "edit_document", fields: ["file": path].merging(fields) { $1 }))
        return try await proposal.check(try await proposal.apply())
    }

    /// Every part but the named ones is the same, packed as before.
    private func others(_ one: String, _ other: String, except: Set<String>) throws -> Bool {
        let first = try ZipPackage(Data(contentsOf: URL(fileURLWithPath: one))), second = try ZipPackage(Data(contentsOf: URL(fileURLWithPath: other)))
        return first.names == second.names && first.names.allSatisfy { except.contains($0) || first.part($0) == second.part($0) }
    }

    private func isRefused(_ path: String, _ fields: [String: String], _ reason: String, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        let before = try Data(contentsOf: URL(fileURLWithPath: path))
        await #expect(sourceLocation: sourceLocation) { try await edit(path, fields) } throws: { $0.localizedDescription.contains(reason) }
        #expect(try Data(contentsOf: URL(fileURLWithPath: path)) == before, sourceLocation: sourceLocation)
    }

    // MARK: - Excel

    @Test func `a workbook is read with its dates and formulas`() async throws {
        let folder = try TestFolder()
        defer { folder.remove() }
        let book = try folder.fixture("budget.xlsx")
        let lines = try await read(book)
        #expect(lines.contains("A2: Rent | B2: 1200 | C2: 1200 | D2: 2027-01-05") && lines.contains { $0.contains("B5:  (=SUM(B2:B4))") } && lines.contains("A3: Mihai | B3: Iași"), "\(lines)")
        #expect(try await read(book, ["sheet": "people", "range": "B1:B2"]) == ["[sheet People]", "B1: City", "B2: Cluj"])
    }

    @Test func `cells are changed and styles, formulas, pictures and charts stay`() async throws {
        let folder = try TestFolder()
        defer { folder.remove() }
        let book = try folder.fixture("budget.xlsx"), copy = folder.path("budget new.xlsx")
        let check = try await edit(book, ["cells": "Budget!B3=350.5\nBudget!C4=99\nBudget!D4=2027-02-01\nBudget!A7=Late <fee> & \"more\"\nPeople!B2=Sibiu", "save_as": copy])
        #expect(check.problems.isEmpty && check.note.contains("worked out again"), "\(check)")
        let changed: Set<String> = ["xl/worksheets/sheet1.xml", "xl/worksheets/sheet2.xml", "xl/workbook.xml"]
        #expect(try others(book, copy, except: changed))
        let lines = try await read(copy)
        #expect(lines.contains("A3: Travel | B3: 350.5 | C3: 180.5 | D3: 2027-01-20") && lines.contains("A4: Food | B4: 450 | C4: 99 | D4: 2027-02-01") && lines.contains("A7: Late <fee> & \"more\"") && lines.contains("A2: Ana | B2: Sibiu"), "\(lines)")
        let sheet = try #require(try ZipPackage(Data(contentsOf: URL(fileURLWithPath: copy))).contents("xl/worksheets/sheet1.xml").flatMap { String(data: $0, encoding: .utf8) })
        let before = try #require(try ZipPackage(Data(contentsOf: URL(fileURLWithPath: book))).contents("xl/worksheets/sheet1.xml").flatMap { String(data: $0, encoding: .utf8) })
        for kept in [#/<conditionalFormatting.*?<\/conditionalFormatting>/#, #/<mergeCells.*?<\/mergeCells>/#, #/<c r="B3" s="\d+"/#, #/<c r="B5"[^>]*><f>[^<]*<\/f>/#] {
            #expect(before.firstMatch(of: kept)?.output == sheet.firstMatch(of: kept)?.output && before.contains(kept))
        }
        let main = try #require(try ZipPackage(Data(contentsOf: URL(fileURLWithPath: copy))).contents("xl/workbook.xml").flatMap { String(data: $0, encoding: .utf8) })
        #expect(main.contains(#/<calcPr[^>]*fullCalcOnLoad=["']1["']/#) && main.contains("Budget!$B$2:$B$4"))
    }

    @Test(arguments: [("Budget!B5=1", "formula"), ("Budget!G2=1", "merged"), ("People!A1=Person", "heading of a table"), ("Budget!A9==SUM(A1:A2)", "not formulas"), ("B2=1", "several sheets"), ("Other!B2=1", "no sheet"), ("Budget!B2", "not a change of a cell")])
    func `what would be lost or is unclear in a workbook is refused`(cells: String, reason: String) async throws {
        let folder = try TestFolder()
        defer { folder.remove() }
        try await isRefused(try folder.fixture("budget.xlsx"), ["cells": cells], reason)
    }

    @Test func `a text that looks like a number stays a text when asked`() async throws {
        let folder = try TestFolder()
        defer { folder.remove() }
        let book = try folder.fixture("budget.xlsx")
        #expect(try await edit(book, ["cells": "People!B2='007\nPeople!B3="]).problems.isEmpty)
        #expect(try await read(book, ["sheet": "People"]).suffix(2) == ["A2: Ana | B2: 007", "A3: Mihai"])
    }

    // MARK: - Word

    @Test func `words are replaced across runs of one style, and the rest stays`() async throws {
        let folder = try TestFolder()
        defer { folder.remove() }
        let contract = try folder.fixture("contract.docx"), copy = folder.path("new.docx")
        #expect(try await edit(contract, ["find": "Ana Popescu", "with": "Maria Ionescu", "save_as": copy]).problems.isEmpty)
        #expect(try await edit(copy, ["find": "1 January 2027", "with": "1 March 2027"]).problems.isEmpty)
        #expect(try others(contract, copy, except: ["word/document.xml"]))
        let lines = try await read(copy)
        #expect(lines.contains("Client: Maria Ionescu, Cluj") && lines.contains("The contract starts on 1 March 2027 and ends on 31 December 2027.") && lines.contains("Draft version"), "\(lines)")
        // Apple's own reader sees the same words, still in bold.
        let text = try NSAttributedString(url: URL(fileURLWithPath: copy), options: [.documentType: NSAttributedString.DocumentType.officeOpenXML], documentAttributes: nil)
        let place = (text.string as NSString).range(of: "1 March 2027")
        #expect(place.location != NSNotFound && (text.attribute(.font, at: place.location, effectiveRange: nil) as? NSFont)?.fontDescriptor.symbolicTraits.contains(.bold) == true)
        #expect(text.string.contains("Maria Ionescu") && !text.string.contains("Popescu"))
    }

    @Test(arguments: [("halfway", "several styles"), ("EUR", "2 times"), ("Mr Nobody", "not in the document")])
    func `words that are unclear, missing or in several styles are refused`(words: String, reason: String) async throws {
        let folder = try TestFolder()
        defer { folder.remove() }
        try await isRefused(try folder.fixture("contract.docx"), ["find": words, "with": "x"], reason)
    }

    @Test func `every place is changed when that was asked for`() async throws {
        let folder = try TestFolder()
        defer { folder.remove() }
        let contract = try folder.fixture("contract.docx")
        #expect(try await edit(contract, ["find": "EUR", "with": "EURO", "all": "yes"]).problems.isEmpty)
        #expect(try await read(contract).filter { $0.contains("EURO") } == ["500 EURO", "50 EURO"])
    }

    @Test(arguments: [("<w:r><w:t>Client: Ana </w:t></w:r>", "<w:ins w:id=\"1\" w:author=\"A\"><w:r><w:t>Client: Ana </w:t></w:r></w:ins>", "tracked change"),
                      ("<w:r><w:t>Client: Ana </w:t></w:r>", "<w:fldSimple w:instr=\"AUTHOR\"><w:r><w:t>Client: Ana </w:t></w:r></w:fldSimple>", "field")])
    func `tracked changes and fields are left alone`(old: String, new: String, reason: String) async throws {
        let folder = try TestFolder()
        defer { folder.remove() }
        let file = URL(fileURLWithPath: try folder.fixture("contract.docx")), package = try ZipPackage(Data(contentsOf: file))
        let body = try #require(try package.contents(WordDocument.body))
        let xml = String(decoding: body, as: UTF8.self).replacing(#/<w:t xml:space="preserve">Client/#, with: "<w:t>Client")
        #expect(xml.contains(old))
        try package.replacing(WordDocument.body, with: Data(xml.replacingOccurrences(of: old, with: new).utf8)).data.write(to: file)
        try await isRefused(file.path, ["find": "Client: Ana", "with": "x"], reason)
    }

    // MARK: - PowerPoint

    @Test func `one slide is changed and the others stay`() async throws {
        let folder = try TestFolder()
        defer { folder.remove() }
        let slides = try folder.fixture("results.pptx"), copy = folder.path("new.pptx")
        #expect(try await read(slides) == ["[slide 1]", "Results 2026", "Prepared for the board", "[slide 2]", "Sales", "Sales grew by 12 %", "Results 2026 are final"])
        try await isRefused(slides, ["find": "Results 2026", "with": "Results 2027"], "2 times")
        #expect(try await edit(slides, ["find": "Results 2026", "with": "Results 2027", "slide": "1", "save_as": copy]).problems.isEmpty)
        #expect(try await read(copy, ["pages": "1"]).contains("Results 2027"))
        #expect(try await read(copy, ["pages": "2"]).contains("Results 2026 are final"))
        #expect(try others(slides, copy, except: ["ppt/slides/slide1.xml"]))
        try await isRefused(slides, ["find": "Sales", "with": "x", "slide": "9"], "no slide 9")
    }

    // MARK: - CSV

    @Test func `a CSV file keeps its own quotes, separators, letters and line ends`() async throws {
        let folder = try TestFolder()
        defer { folder.remove() }
        let original = "\u{FEFF}Name;Note;Sum\r\n\"Ana\";\"said \"\"hi\"\"; left\";10\r\nIoană; plain ;20\r\n"
        let file = try folder.write("list.csv", original)
        #expect(try await edit(file, ["cells": "C3=25\nB2=a;b\nA4=New"]).problems.isEmpty)
        #expect(try Data(contentsOf: URL(fileURLWithPath: file)) == Data("\u{FEFF}Name;Note;Sum\r\n\"Ana\";\"a;b\";10\r\nIoană; plain ;25\r\nNew;;\r\n".utf8))
        try await isRefused(file, ["cells": "F9=1"], "outside the table")
    }

    // MARK: - PDF

    private func pdf(_ texts: [String], password: String? = nil) throws -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 400, height: 300)
        let info = password.map { [kCGPDFContextUserPassword: $0, kCGPDFContextOwnerPassword: $0] as CFDictionary }
        let consumer = try #require(CGDataConsumer(data: data))
        let context = try #require(CGContext(consumer: consumer, mediaBox: &box, info))
        for text in texts {
            context.beginPDFPage(nil)
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 18)]))
            context.textPosition = CGPoint(x: 30, y: 200)
            if !text.isEmpty { CTLineDraw(line, context) }
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }

    @Test func `a PDF is read page by page`() async throws {
        let folder = try TestFolder()
        defer { folder.remove() }
        let file = folder.path("report.pdf")
        try pdf(["First page 100 EUR", "Second page", ""]).write(to: URL(fileURLWithPath: file))
        #expect(try await read(file) == ["[page 1]", "First page 100 EUR", "[page 2]", "Second page", "[page 3] no text, perhaps a picture"])
        #expect(try await read(file, ["pages": "2"]) == ["[page 2]", "Second page"])
        await #expect { try await read(file, ["pages": "3"]) } throws: { $0.localizedDescription.contains("scanned") }
        await #expect { try await read(file, ["pages": "7"]) } throws: { $0.localizedDescription.contains("there are 3") }
        try await isRefused(file, ["find": "First", "with": "x"], "only reads PDF")
        try pdf(["Secret"], password: "x").write(to: URL(fileURLWithPath: file))
        await #expect { try await read(file) } throws: { $0.localizedDescription.contains("password") }
    }

    // MARK: - Damage

    @Test func `damaged, old and encrypted files are refused`() async throws {
        let folder = try TestFolder()
        defer { folder.remove() }
        let good = try Data(contentsOf: URL(fileURLWithPath: try folder.fixture("budget.xlsx")))
        for (index, data) in [Data([0xD0, 0xCF, 0x11, 0xE0]) + Data(count: 600), good.prefix(4_000), Data("hello".utf8), Data()].enumerated() {
            let file = folder.path("bad\(index).xlsx")
            try data.write(to: URL(fileURLWithPath: file))
            await #expect(throws: NativeFailure.self) { try await read(file) }
            try await isRefused(file, ["cells": "B2=1"], "document")
        }
        var broken = good
        broken[60] ^= 0xFF
        #expect(throws: NativeFailure.self) { let package = try ZipPackage(broken); for name in package.names { _ = try package.contents(name) } }
    }

    @Test func `a result that was spoiled afterwards is noticed`() async throws {
        let folder = try TestFolder()
        defer { folder.remove() }
        let book = try folder.fixture("budget.xlsx"), old = try Data(contentsOf: URL(fileURLWithPath: book))
        let check = try await edit(book, ["cells": "Budget!B3=1"]) { try? old.write(to: $0) }
        #expect(check.problems == ["The cells are not what was asked for."])
    }

    @Test func `a file that changed after it was looked at is not written over`() async throws {
        let folder = try TestFolder()
        defer { folder.remove() }
        let file = try folder.write("a.csv", "a,b\n1,2\n")
        let proposal = try await DocumentCapability(trash: folder.trash).propose(NativeCommand(operation: "edit_document", fields: ["file": file, "cells": "A2=5"]))
        try folder.write("a.csv", "a,b\n7,8\n")
        await #expect { try await proposal.apply() } throws: { $0.localizedDescription.contains("changed meanwhile") }
        #expect(folder.text("a.csv") == "a,b\n7,8\n")
    }

    @Test func `an open Office file and a taken name are left alone`() async throws {
        let folder = try TestFolder()
        defer { folder.remove() }
        let book = try folder.fixture("budget.xlsx")
        try folder.write("taken.xlsx")
        try await isRefused(book, ["cells": "Budget!B3=1", "save_as": folder.path("taken.xlsx")], "already is")
        try folder.write("~$budget.xlsx")
        try await isRefused(book, ["cells": "Budget!B3=1"], "open in Office")
    }

    @Test func `truncated Office lock file blocks editing and unrelated lock does not`() async throws {
        let folder = try TestFolder()
        defer { folder.remove() }
        let contract = try folder.fixture("contract.docx")
        try folder.write("~$other.docx")
        #expect(DocumentCapability.hasOfficeLock(for: URL(fileURLWithPath: contract)) == false)
        try folder.write("~$ntract.docx")
        #expect(DocumentCapability.hasOfficeLock(for: URL(fileURLWithPath: contract)) == true)
        try await isRefused(contract, ["find": "Ana Popescu", "with": "Maria Ionescu"], "open in Office")
    }

    @Test func `in-place edit trashes the original from its real folder`() async throws {
        let folder = try TestFolder()
        defer { folder.remove() }
        let file = try folder.write("notes.csv", "a,b\n1,2\n")
        let trashedPath = Mutex<String?>(nil)
        let proposal = try await DocumentCapability(trash: { url in
            trashedPath.withLock { $0 = url.path }
            try TestFolder.trash(in: folder.url)(url)
        }).propose(NativeCommand(operation: "edit_document", fields: ["file": file, "cells": "A2=5"]))
        let check = try await proposal.check(try await proposal.apply())
        #expect(check.problems.isEmpty)
        #expect(trashedPath.withLock { $0 } == URL(fileURLWithPath: file).resolvingSymlinksInPath().path)
    }
}
