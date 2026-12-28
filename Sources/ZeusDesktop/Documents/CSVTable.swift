import Foundation

/// A CSV file. Every field that is not changed keeps its own quotes and spaces, and every line its own ending.
struct CSVTable: Equatable {
    private struct Field: Equatable { var raw: String; var value: String }
    private var rows: [[Field]]
    private var endings: [String]
    private let separator: Character
    private let encoding: String.Encoding
    private let mark: Data

    init(_ data: Data) throws {
        let marks: [(Data, String.Encoding)] = [(Data([0xEF, 0xBB, 0xBF]), .utf8), (Data([0xFF, 0xFE]), .utf16LittleEndian), (Data([0xFE, 0xFF]), .utf16BigEndian)]
        let known = marks.first { data.starts(with: $0.0) }
        mark = known?.0 ?? Data()
        let content = data.dropFirst(mark.count)
        encoding = known?.1 ?? (String(data: content, encoding: .utf8) != nil ? .utf8 : .windowsCP1252)
        guard let text = String(data: content, encoding: encoding), !text.contains("\0") else { throw NativeFailure.refused("The file is not text that Zeus can read.") }
        let separator = Self.separator(of: text)
        self.separator = separator
        (rows, endings) = try Self.parse(text, separator)
    }

    private static func separator(of text: String) -> Character {
        var counts: [Character: Int] = [:], isQuoted = false
        for character in text.prefix(20_000) {
            if character == "\"" { isQuoted.toggle() }
            if !isQuoted, character.isNewline, !counts.isEmpty { break }
            if !isQuoted, ",;\t|".contains(character) { counts[character, default: 0] += 1 }
        }
        return counts.max { ($0.value, $1.key == "," ? 0 : 1) < ($1.value, $0.key == "," ? 0 : 1) }?.key ?? ","
    }

    private static func parse(_ text: String, _ separator: Character) throws -> ([[Field]], [String]) {
        var rows: [[Field]] = [], endings: [String] = [], row: [Field] = [], raw = "", value = "", isQuoted = false, wasQuoted = false
        let characters = Array(text)
        var at = 0
        func isSeparator(_ character: Character) -> Bool { character == separator }
        while at < characters.count {
            let character = characters[at]
            if isQuoted {
                raw.append(character)
                if character != "\"" { value.append(character) } else if at + 1 < characters.count, characters[at + 1] == "\"" { value.append("\""); raw.append("\""); at += 1 } else { isQuoted = false }
            } else if character == "\"", value.isEmpty, !wasQuoted {
                raw.append(character)
                (isQuoted, wasQuoted) = (true, true)
            } else if isSeparator(character) || character.isNewline {
                row.append(Field(raw: raw, value: value))
                (raw, value, wasQuoted) = ("", "", false)
                if character.isNewline { rows.append(row); endings.append(String(character)); row = [] }
            } else {
                raw.append(character)
                value.append(character)
            }
            at += 1
        }
        guard !isQuoted else { throw NativeFailure.refused("The file has a quotation mark that is never closed, so its cells are not clear.") }
        if !raw.isEmpty || !row.isEmpty || wasQuoted { row.append(Field(raw: raw, value: value)); rows.append(row); endings.append("") }
        return (rows, endings)
    }

    var values: [[String]] { rows.map { $0.map(\.value) } }

    func value(at place: CellPlace) -> String? {
        guard rows.indices.contains(place.row - 1), rows[place.row - 1].indices.contains(place.column - 1) else { return nil }
        return rows[place.row - 1][place.column - 1].value
    }

    /// "=A1", "@SUM(A1)" and "+cmd|x!A1" are run by Excel. "+40 700 100 200", "-5" and "@ana" are not.
    private static func isFormula(_ value: String) -> Bool {
        value.hasPrefix("=") || value.contains(#/^@[\p{L}\p{N}_.]+[(|]/#) || value.contains(#/^[+\-].*[(|!].*/#) && value.contains(#/\p{L}/#)
    }

    func setting(_ changes: [CellChange]) throws -> CSVTable {
        var table = self
        for change in changes {
            guard change.sheet == nil else { throw NativeFailure.refused("A CSV file has no sheets.") }
            // Excel would run it when the file is opened.
            guard !Self.isFormula(change.value) else { throw NativeFailure.refused("\(change.place.name) cannot be set to \(change.value), as Zeus writes values, not formulas. Nothing was changed.") }
            let width = table.rows.first?.count ?? 0, row = change.place.row - 1, column = change.place.column - 1
            // Directly below the last line a new one may begin.
            guard row <= table.rows.count, column < max(width, table.rows.indices.contains(row) ? table.rows[row].count : 0) else {
                throw NativeFailure.refused("\(change.place.name) is outside the table, which has \(table.rows.count) rows and \(width) columns. Nothing was changed.")
            }
            if row == table.rows.count {
                let ending = table.endings.first { !$0.isEmpty } ?? "\n", closing = table.endings.last ?? ""
                if closing.isEmpty, !table.endings.isEmpty { table.endings[table.endings.count - 1] = ending }
                table.rows.append(Array(repeating: Field(raw: "", value: ""), count: width))
                table.endings.append(closing)
            }
            while table.rows[row].count <= column { table.rows[row].append(Field(raw: "", value: "")) }
            let needsQuotes = table.rows[row][column].raw.hasPrefix("\"") || change.value.contains { $0 == separator || $0 == "\"" || $0.isNewline }
            table.rows[row][column] = Field(raw: needsQuotes ? "\"\(change.value.replacingOccurrences(of: "\"", with: "\"\""))\"" : change.value, value: change.value)
        }
        return table
    }

    func data() throws -> Data {
        let text = zip(rows, endings).map { $0.map(\.raw).joined(separator: String(separator)) + $1 }.joined()
        guard let data = text.data(using: encoding) else { throw NativeFailure.refused("The file is stored in an older alphabet that has no sign for one of the new letters. Nothing was changed.") }
        return mark + data
    }
}
