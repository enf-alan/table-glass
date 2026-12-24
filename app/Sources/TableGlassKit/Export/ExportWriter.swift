import Foundation

/// How rows are written to an export file.
public struct ExportOptions: Equatable, Sendable {
    public enum Format: String, CaseIterable, Sendable {
        case csv = "CSV"
        case json = "JSON"
        case sql = "SQL"
        case excel = "EXCEL"

        public var fileExtension: String { self == .excel ? "xlsx" : rawValue.lowercased() }
    }

    public enum Delimiter: String, CaseIterable, Sendable {
        case comma = ","
        case semicolon = ";"
        case tab = "Tab"
        case custom = "Custom delimiter..."
    }

    public enum Quote: String, CaseIterable, Sendable {
        case double = "\""
        case single = "'"
        case space = "Space"
        case whenNeeded = "Quote if needed"
    }

    public enum LineBreak: String, CaseIterable, Sendable {
        case lf = "\\n"
        case crlf = "\\r\\n"
        case cr = "\\r"

        var text: String {
            switch self {
            case .lf: "\n"
            case .crlf: "\r\n"
            case .cr: "\r"
            }
        }
    }

    public enum Decimal: String, CaseIterable, Sendable {
        case point = "."
        case comma = ","
    }

    public var format = Format.csv
    public var delimiter = Delimiter.comma
    public var customDelimiter = "|"
    public var quote = Quote.double
    public var lineBreak = LineBreak.lf
    public var decimal = Decimal.point
    public var nullAsEmpty = false
    public var lineBreakToSpace = false
    public var header = true
    /// What a SQL export of one table holds.
    public var includesDrop = false
    public var includesStructure = false
    public var includesContent = true
    public var gzip = false

    public init() {}

    public var fileExtension: String { format == .sql && gzip ? "sql.gz" : format.fileExtension }

    /// What an export window starts with: the CSV settings of the preferences.
    @MainActor public static var standard: ExportOptions {
        var options = ExportOptions()
        let settings = AppSettings.shared
        // A delimiter of one's own is typed in the window; there is none to start with.
        options.delimiter = settings.csvDelimiter
        options.quote = settings.csvQuote
        options.lineBreak = settings.csvLineBreak
        options.decimal = settings.csvDecimal
        return options
    }

    /// The character between fields.
    public var separator: String {
        switch delimiter {
        case .comma: ","
        case .semicolon: ";"
        case .tab: "\t"
        case .custom: customDelimiter
        }
    }

    /// What stops a CSV export before it starts, if anything.
    public var problem: String? {
        guard format == .csv else { return nil }
        if separator.isEmpty { return "Type the custom delimiter." }
        if separator == decimal.rawValue { return "The delimiter and the decimal mark cannot be the same character." }
        return nil
    }
}

/// Writes an export file piece by piece: `start`, then `rows` for each page, then `end`.
public enum ExportWriter {
    public static func start(columns: [String], options: ExportOptions, comment: String = "") -> String {
        switch options.format {
        case .csv:
            options.header ? columns.map { field($0, isNumber: false, options) }.joined(separator: options.separator) + options.lineBreak.text : ""
        case .json:
            "[\n"
        case .sql:
            comment.isEmpty ? "" : comment.split(separator: "\n", omittingEmptySubsequences: false).map { "-- " + $0 }.joined(separator: "\n") + "\n\n"
        case .excel:
            ""
        }
    }

    /// `first` is false once rows have been written. For SQL the rows come as statements, from `statements`.
    public static func rows(columns: [String], rows: [[GridValue?]], options: ExportOptions, first: Bool, statements: [String] = []) -> String {
        guard !rows.isEmpty else { return "" }
        switch options.format {
        case .csv:
            return rows.map { row in row.map { csvValue($0, options) }.joined(separator: options.separator) + options.lineBreak.text }.joined()
        case .json:
            // GridCopy writes a whole array; its brackets come off so that pages can follow each other.
            let array = GridCopy.text(.json, columns: columns, rows: rows)
            let inner = String(array.dropFirst(2).dropLast(2))
            return (first ? "" : ",\n") + inner
        case .sql:
            return statements.map { $0.hasSuffix(";") ? $0 : $0 + ";" }.joined(separator: "\n") + "\n"
        case .excel:
            // A workbook is no text: ExcelFile writes it.
            return ""
        }
    }

    public static func end(options: ExportOptions, wroteRows: Bool) -> String {
        switch options.format {
        case .json: wroteRows ? "\n]\n" : "]\n"
        default: ""
        }
    }

    static func csvValue(_ value: GridValue?, _ options: ExportOptions) -> String {
        switch value {
        case nil, .null?:
            // NULL is written bare, so that it can be told from the text "NULL".
            return options.nullAsEmpty ? "" : "NULL"
        case .number(let text)?:
            return field(options.decimal == .comma ? text.replacingOccurrences(of: ".", with: ",") : text, isNumber: true, options)
        case let value?:
            return field(value.copyText, isNumber: false, options)
        }
    }

    static func field(_ text: String, isNumber: Bool, _ options: ExportOptions) -> String {
        var text = text
        if options.lineBreakToSpace {
            text = text.replacingOccurrences(of: "\r\n", with: " ").replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ")
        }
        let mark: String
        switch options.quote {
        case .double: mark = "\""
        case .single: mark = "'"
        case .space: mark = " "
        case .whenNeeded:
            let needs = text.contains(options.separator) || text.contains("\"") || text.contains("\n") || text.contains("\r")
                || text.hasPrefix(" ") || text.hasSuffix(" ") || text == "NULL"
            return needs ? "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : text
        }
        return mark + text.replacingOccurrences(of: mark, with: mark + mark) + mark
    }
}
