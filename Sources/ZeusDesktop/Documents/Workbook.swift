import Foundation

/// An Excel workbook. Only the cells that are named are changed; formulas, styles, charts and pictures stay as they are.
struct Workbook {
    let package: ZipPackage
    let sheets: [(name: String, part: String)]
    private static let main = "xl/workbook.xml"
    private let usesDate1904: Bool

    init(_ package: ZipPackage) throws {
        guard package.names.contains(Self.main) else { throw NativeFailure.refused("This is not an Excel workbook.") }
        self.package = package
        let relations = try OfficeXML.relations(of: Self.main, in: package), root = try OfficeXML.part(Self.main, in: package).rootElement()!
        sheets = root.all("sheet").compactMap { sheet in
            guard let name = sheet.value("name"), let part = sheet.value("id").flatMap({ relations[$0] }), package.names.contains(part) else { return nil }
            return (name, part)
        }
        usesDate1904 = ["1", "true"].contains(root.first("workbookPr")?.value("date1904"))
    }

    func sheet(_ name: String?) throws -> (name: String, part: String) {
        let names = sheets.map(\.name).joined(separator: ", ")
        guard let name else {
            guard let only = sheets.first, sheets.count == 1 else { throw NativeFailure.ambiguous("The workbook has several sheets. Name one of them:", sheets.map(\.name)) }
            return only
        }
        guard let found = sheets.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else { throw NativeFailure.notFound("There is no sheet \"\(name)\". There are: \(names).") }
        return found
    }

    // MARK: - Reading

    struct Cell: Equatable { let place: CellPlace; let text: String; let formula: String? }

    func cells(in sheet: String) throws -> [Cell] {
        let shared = try package.contents("xl/sharedStrings.xml").map { try OfficeXML.parse($0, name: "sharedStrings").rootElement()!.elements.map(Self.text) } ?? []
        let dates = try dateStyles()
        return try OfficeXML.part(sheet, in: package).rootElement()!.first("sheetData")?.elements.flatMap { row in
            row.elements.compactMap { cell -> Cell? in
                guard let place = cell.value("r").flatMap(CellPlace.init) else { return nil }
                let raw = cell.first("v")?.stringValue ?? ""
                let text = switch cell.value("t") {
                case "s": Int(raw).flatMap { shared.indices.contains($0) ? shared[$0] : nil } ?? ""
                case "inlineStr": cell.first("is").map(Self.text) ?? ""
                case "b": raw == "1" ? "TRUE" : "FALSE"
                case "str", "e", "d": raw
                default: cell.value("s").flatMap { Int($0) }.map(dates.contains) == true ? date(raw) ?? raw : raw
                }
                // Cells that share a formula with another name only that one's number.
                let formula = cell.first("f").map { $0.stringValue?.isEmpty == false ? $0.stringValue! : "shared" }
                return text.isEmpty && formula == nil ? nil : Cell(place: place, text: text, formula: formula)
            }
        } ?? []
    }

    /// Without the reading aid that Japanese text carries.
    private static func text(_ element: XMLElement) -> String {
        element.all("t").filter { !$0.around.contains { $0.localName == "rPh" } }.map { $0.stringValue ?? "" }.joined()
    }

    private func dateStyles() throws -> Set<Int> {
        guard let data = try package.contents("xl/styles.xml"), let root = try OfficeXML.parse(data, name: "styles").rootElement() else { return [] }
        let own = root.first("numFmts")?.elements.reduce(into: [Int: String]()) { result, format in
            if let id = format.value("numFmtId").flatMap({ Int($0) }) { result[id] = format.value("formatCode") ?? "" }
        } ?? [:]
        let isDate = { (id: Int) in
            if let code = own[id] { return code.replacing(#/"[^"]*"|\[[^\]]*\]|\\./#, with: "").lowercased().contains(#/[dy]|m.*[dy]|h/#) }
            return (14...22).contains(id) || (45...47).contains(id)
        }
        return Set((root.first("cellXfs")?.elements ?? []).enumerated().filter { isDate($0.element.value("numFmtId").flatMap { Int($0) } ?? 0) }.map(\.offset))
    }

    private static let day: TimeInterval = 86_400
    private var firstDay: Date { Date(timeIntervalSince1970: usesDate1904 ? -2_082_844_800 : -2_209_161_600) }

    private func date(_ raw: String) -> String? {
        guard let number = Double(raw), number >= 0, number < 3_000_000, let utc = TimeZone(secondsFromGMT: 0) else { return nil }
        let date = firstDay.addingTimeInterval((number * Self.day).rounded())
        return number < 1 ? WallTime.clock(date, zone: utc) : WallTime.stamp(date, isDay: number == number.rounded(), zone: utc)
    }

    private func number(ofDate text: String) -> String? {
        guard let utc = TimeZone(secondsFromGMT: 0), let time = try? WallTime.parse(text, zone: utc) else { return nil }
        let number = time.date.timeIntervalSince(firstDay) / Self.day
        // Excel counts a 29 February 1900 that never was.
        guard usesDate1904 || number > 60 else { return nil }
        return time.isDay ? String(Int(number)) : String(number)
    }

    // MARK: - Changing

    func setting(_ changes: [CellChange]) throws -> ZipPackage {
        try OfficeXML.checkMayChange(package)
        guard Set(changes.map { "\($0.sheet?.lowercased() ?? "")!\($0.place.name)" }).count == changes.count else { throw NativeFailure.refused("One cell is named twice. Nothing was changed.") }
        let dates = try dateStyles()
        let bySheet = try Dictionary(grouping: changes) { try sheet($0.sheet).part }
        var changed = package
        for (part, changes) in bySheet {
            let document = try OfficeXML.part(part, in: package), root = document.rootElement()!
            try check(changes, on: root, part: part)
            for change in changes { try set(change, on: root, dates: dates) }
            Self.widen(root, to: changes.map(\.place))
            changed = changed.replacing(part, with: OfficeXML.data(document))
        }
        return try Self.recalculatingWhenOpened(changed)
    }

    private func check(_ changes: [CellChange], on root: XMLElement, part: String) throws {
        func refuse(_ change: CellChange, _ reason: String) -> NativeFailure { .refused("\(change.place.name) cannot be changed: \(reason). Nothing was changed.") }
        if let protection = root.first("sheetProtection"), ["1", "true"].contains(protection.value("sheet")) { throw NativeFailure.refused("The sheet is protected. Nothing was changed.") }
        guard root.first("sheetData") != nil else { throw NativeFailure.refused("The sheet holds no cells, only a chart. Nothing was changed.") }
        let merged = root.first("mergeCells")?.elements.compactMap { $0.value("ref").flatMap(CellPlace.area) } ?? []
        let tables = try OfficeXML.relations(of: part, in: package).values.filter { $0.hasPrefix("xl/tables/") }.compactMap { path in
            try OfficeXML.part(path, in: package).rootElement().flatMap { table in table.value("headerRowCount") == "0" ? nil : table.value("ref").flatMap(CellPlace.area) }
        }
        let pivots = try OfficeXML.relations(of: part, in: package).values.filter { $0.hasPrefix("xl/pivotTables/") }.compactMap { try OfficeXML.part($0, in: package).rootElement()?.first("location")?.value("ref").flatMap(CellPlace.area) }
        let formulaAreas = root.all("f").compactMap { ["array", "dataTable"].contains($0.value("t")) ? $0.value("ref").flatMap(CellPlace.area) : nil }
        for change in changes {
            if change.value.hasPrefix("=") { throw refuse(change, "Zeus writes values, not formulas") }
            if Self.cell(change.place, on: root)?.first("f") != nil || formulaAreas.contains(where: change.place.isIn) { throw refuse(change, "it holds a formula, which would be lost") }
            if merged.contains(where: { change.place.isIn($0) && change.place != $0.from }) { throw refuse(change, "it is hidden inside a merged cell") }
            if tables.contains(where: { change.place.isIn($0) && change.place.row == $0.from.row }) { throw refuse(change, "it is the heading of a table") }
            if pivots.contains(where: change.place.isIn) { throw refuse(change, "it belongs to a pivot table") }
        }
    }

    private static func cell(_ place: CellPlace, on root: XMLElement) -> XMLElement? {
        root.first("sheetData")?.elements.first { $0.value("r") == String(place.row) }?.elements.first { $0.value("r") == place.name }
    }

    private func set(_ change: CellChange, on root: XMLElement, dates: Set<Int>) throws {
        guard let sheet = root.first("sheetData") else { return }
        guard !sheet.elements.contains(where: { $0.value("r") == nil || $0.elements.contains { $0.value("r") == nil } }) else { throw NativeFailure.refused("The sheet does not name its cells, so Zeus cannot change it safely.") }
        let row = Self.found(String(change.place.row), "row", in: sheet) { (Int($0) ?? 0) < change.place.row }
        let cell = Self.found(change.place.name, "c", in: row) { (CellPlace($0)?.column ?? 0) < change.place.column }
        if row.value("spans") != nil { row.set("spans", nil) }
        // A new cell takes the look of its row, if that has one.
        if cell.value("s") == nil, cell.children?.isEmpty != false, row.value("customFormat") == "1" { cell.set("s", row.value("s")) }
        let holdsDates = cell.value("s").flatMap { Int($0) }.map(dates.contains) == true
        (cell.children ?? []).filter { $0.localName != "extLst" }.forEach { $0.detach() }
        cell.set("t", nil)
        for name in ["cm", "vm"] where cell.value(name) != nil { cell.set(name, nil) }
        let value = change.value
        if value.isEmpty { return }
        if let number = holdsDates ? number(ofDate: value) : nil {
            cell.insertChild(cell.sibling("v", text: number), at: 0)
        } else if value.wholeMatch(of: #/-?(?:0|[1-9]\d{0,14})(?:\.\d{1,14})?/#) != nil {
            cell.insertChild(cell.sibling("v", text: value), at: 0)
        } else if ["TRUE", "FALSE"].contains(value.uppercased()) {
            cell.set("t", "b")
            cell.insertChild(cell.sibling("v", text: value.uppercased() == "TRUE" ? "1" : "0"), at: 0)
        } else {
            // '007 is a text, as in Excel.
            cell.set("t", "inlineStr")
            let text = cell.sibling("t", text: value.hasPrefix("'") ? String(value.dropFirst()) : value), holder = cell.sibling("is")
            if let space = XMLNode.attribute(withName: "xml:space", stringValue: "preserve") as? XMLNode { text.addAttribute(space) }
            holder.addChild(text)
            cell.insertChild(holder, at: 0)
        }
    }

    /// The row or cell with this name, put in at its place when it is not there.
    private static func found(_ name: String, _ kind: String, in parent: XMLElement, comesAfter: (String) -> Bool) -> XMLElement {
        if let known = parent.elements.first(where: { $0.value("r") == name }) { return known }
        let element = parent.sibling(kind)
        element.set("r", name)
        let place = (parent.children ?? []).lastIndex { ($0 as? XMLElement)?.value("r").map(comesAfter) == true }.map { $0 + 1 } ?? 0
        parent.insertChild(element, at: place)
        return element
    }

    private static func widen(_ root: XMLElement, to places: [CellPlace]) {
        guard let dimension = root.first("dimension"), let known = dimension.value("ref").flatMap(CellPlace.area) else { return }
        let all = places + [known.from, known.to]
        let from = CellPlace(column: all.map(\.column).min() ?? 1, row: all.map(\.row).min() ?? 1), to = CellPlace(column: all.map(\.column).max() ?? 1, row: all.map(\.row).max() ?? 1)
        dimension.set("ref", from == to ? from.name : "\(from.name):\(to.name)")
    }

    /// The results of formulas are stored beside them, so Excel is told to work them out again.
    private static func recalculatingWhenOpened(_ package: ZipPackage) throws -> ZipPackage {
        let document = try OfficeXML.part(main, in: package), root = document.rootElement()!
        if let known = root.first("calcPr") {
            known.set("fullCalcOnLoad", "1")
        } else {
            let setting = root.sibling("calcPr")
            setting.set("fullCalcOnLoad", "1")
            // The order of these is fixed.
            let earlier: Set<String> = ["fileVersion", "fileSharing", "workbookPr", "workbookProtection", "bookViews", "sheets", "functionGroups", "externalReferences", "definedNames", "AlternateContent", "revisionPtr"]
            let place = (root.children ?? []).lastIndex { earlier.contains($0.localName ?? "") }.map { $0 + 1 } ?? 0
            root.insertChild(setting, at: place)
        }
        return package.replacing(main, with: OfficeXML.data(document))
    }

    var hasFormulas: Bool { sheets.contains { (try? cells(in: $0.part).contains { $0.formula != nil }) ?? false } }
}
