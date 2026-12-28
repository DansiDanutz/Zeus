import Foundation

/// "B12" as a column and a row, both from 1.
struct CellPlace: Hashable, Sendable {
    let column: Int
    let row: Int

    init(column: Int, row: Int) { (self.column, self.row) = (column, row) }

    init?(_ name: String) {
        guard let match = name.uppercased().replacingOccurrences(of: "$", with: "").wholeMatch(of: #/([A-Z]{1,3})([1-9]\d{0,6})/#), let row = Int(match.2), row <= 1_048_576 else { return nil }
        let column = match.1.unicodeScalars.reduce(0) { $0 * 26 + Int($1.value) - 64 }
        guard column <= 16_384 else { return nil }
        self.init(column: column, row: row)
    }

    var name: String {
        var letters = "", rest = column
        while rest > 0 { letters = String(UnicodeScalar(UInt8(65 + (rest - 1) % 26))) + letters; rest = (rest - 1) / 26 }
        return letters + String(row)
    }

    /// "B2:D9" or "B2"
    static func area(_ text: String) -> (from: CellPlace, to: CellPlace)? {
        let ends = text.split(separator: ":").map { CellPlace(String($0)) }
        guard let first = ends.first ?? nil, let last = ends.last ?? nil, ends.count <= 2 else { return nil }
        return (CellPlace(column: min(first.column, last.column), row: min(first.row, last.row)), CellPlace(column: max(first.column, last.column), row: max(first.row, last.row)))
    }

    func isIn(_ area: (from: CellPlace, to: CellPlace)) -> Bool { (area.from.column...area.to.column).contains(column) && (area.from.row...area.to.row).contains(row) }
}

/// "Sheet 1!B2=5": where, and what is to stand there.
struct CellChange: Sendable, Equatable {
    let sheet: String?
    let place: CellPlace
    let value: String

    init(_ line: String) throws {
        guard let match = line.wholeMatch(of: #/\s*(?:(?:'([^']+)'|([^!=]+))!)?\s*(\$?[A-Za-z]{1,3}\$?[0-9]+)\s*=(.*)/#), let place = CellPlace(String(match.3)) else {
            throw NativeFailure.refused("\"\(line)\" is not a change of a cell. Write one per line, like B2=5 or Sheet1!B2=5.")
        }
        (sheet, self.place, value) = ((match.1 ?? match.2).map { $0.trimmingCharacters(in: .whitespaces) }, place, String(match.4).trimmingCharacters(in: .whitespaces))
    }
}
