import Foundation

/// One value of a CSV file. `quoted` tells `""` (empty text) from nothing at all (NULL).
public struct CSVField: Equatable, Sendable {
    public let text: String
    public let quoted: Bool

    public init(_ text: String, quoted: Bool = false) {
        self.text = text
        self.quoted = quoted
    }
}

/// Reads a CSV text row by row. A quoted value may hold the delimiter and line breaks; the quote
/// character is written twice inside it. Lines end with \n, \r\n or \r. Empty lines are skipped.
public struct CSVReader {
    private let scalars: [Unicode.Scalar]
    private var index = 0
    private let delimiter: Unicode.Scalar
    private let quote: Unicode.Scalar?
    /// Set when the text ended inside a quoted value: the file is cut off, or the quote or encoding is wrong.
    public private(set) var endedInsideQuote = false

    public init(_ text: String, delimiter: Character = ",", quote: Character? = "\"") {
        var scalars = Array(text.unicodeScalars)
        // A byte order mark is not part of the first value.
        if scalars.first == "\u{FEFF}" { scalars.removeFirst() }
        self.scalars = scalars
        self.delimiter = delimiter.unicodeScalars.first ?? ","
        self.quote = quote?.unicodeScalars.first
    }

    /// The next row, or `nil` at the end.
    public mutating func next() -> [CSVField]? {
        while index < scalars.count {
            let row = readRow()
            if row.count == 1, row[0].text.isEmpty, !row[0].quoted { continue }
            return row
        }
        return nil
    }

    /// Up to `limit` rows from where the reader stands.
    public mutating func rows(limit: Int) -> [[CSVField]] {
        var out: [[CSVField]] = []
        while out.count < limit, let row = next() { out.append(row) }
        return out
    }

    private mutating func readRow() -> [CSVField] {
        var row: [CSVField] = []
        var text = String.UnicodeScalarView()
        var quoted = false
        var inQuote = false
        while index < scalars.count {
            let c = scalars[index]
            index += 1
            if inQuote {
                if c == quote {
                    if index < scalars.count, scalars[index] == quote {
                        text.append(c)
                        index += 1
                    } else {
                        inQuote = false
                    }
                } else {
                    text.append(c)
                }
                continue
            }
            if c == quote, text.isEmpty, !quoted {
                inQuote = true
                quoted = true
            } else if c == delimiter {
                row.append(CSVField(String(text), quoted: quoted))
                text = String.UnicodeScalarView()
                quoted = false
            } else if c == "\n" || c == "\r" {
                if c == "\r", index < scalars.count, scalars[index] == "\n" { index += 1 }
                row.append(CSVField(String(text), quoted: quoted))
                return row
            } else {
                text.append(c)
            }
        }
        if inQuote { endedInsideQuote = true }
        row.append(CSVField(String(text), quoted: quoted))
        return row
    }
}

/// Which table column each file column goes to.
public enum CSVMatching: String, CaseIterable, Sendable {
    case nameAndOrder = "Match by name and order"
    case nameAndOrderAnyCase = "Match by name and order, ignoring case"
    case name = "Match by name"
    case nameAnyCase = "Match by name, ignoring case"
    case order = "Match by order"

    /// For each file column the table column it goes to, or `nil` for "Do not import". No table column is used twice.
    public func targets(file: [String], table: [String]) -> [String?] {
        var out = [String?](repeating: nil, count: file.count)
        var free = table
        func take(_ name: String) -> String? {
            guard let at = free.firstIndex(of: name) else { return nil }
            return free.remove(at: at)
        }
        if self != .order {
            let anyCase = self == .nameAndOrderAnyCase || self == .nameAnyCase
            for (index, name) in file.enumerated() {
                let wanted = name.trimmingCharacters(in: .whitespaces)
                let found = table.first { anyCase ? $0.lowercased() == wanted.lowercased() : $0 == wanted }
                if let found { out[index] = take(found) }
            }
        }
        if self == .order || self == .nameAndOrder || self == .nameAndOrderAnyCase {
            // What the names did not place goes to the table column at the same place, if that one is still free.
            for index in file.indices where out[index] == nil && index < table.count {
                out[index] = take(table[index])
            }
        }
        return out
    }
}
