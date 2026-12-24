import Foundation

/// The forms rows can be copied in ("Copy Rows As").
public enum GridCopyFormat: String, CaseIterable, Sendable {
    case plainText = "Plain Text"
    case json = "JSON"
    case html = "HTML"
    case markdown = "Markdown Table"
    case csv = "CSV"
    case csvWithHeader = "CSV with Header"
    case insert = "INSERT Statement"
}

/// Writes rows as text. A `nil` cell is a column left at its default (a new row that is not committed yet).
public enum GridCopy {
    public static func text(_ format: GridCopyFormat, columns: [String], rows: [[GridValue?]]) -> String {
        switch format {
        case .plainText:
            return rows.map { row in row.map { oneLine($0?.copyText ?? "DEFAULT") }.joined(separator: "\t") }.joined(separator: "\n")
        case .json:
            return json(columns: columns, rows: rows)
        case .html:
            return html(columns: columns, rows: rows)
        case .markdown:
            return markdown(columns: columns, rows: rows)
        case .csv:
            return rows.map(csvLine).joined(separator: "\n")
        case .csvWithHeader:
            return ([columns.map(csvField).joined(separator: ",")] + rows.map(csvLine)).joined(separator: "\n")
        case .insert:
            // INSERT statements are written by the core, in the dialect of the connection.
            return ""
        }
    }

    static func oneLine(_ text: String) -> String {
        text.replacingOccurrences(of: "\t", with: " ").replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
    }

    // MARK: JSON

    private static func json(columns: [String], rows: [[GridValue?]]) -> String {
        let objects = rows.map { row -> String in
            let fields = zip(columns, row).map { name, value in "    \(quoted(name)): \(jsonValue(value))" }
            return "  {\n" + fields.joined(separator: ",\n") + "\n  }"
        }
        return objects.isEmpty ? "[]" : "[\n" + objects.joined(separator: ",\n") + "\n]"
    }

    private static func jsonValue(_ value: GridValue?) -> String {
        switch value {
        case nil, .null?, .absent?: return "null"
        case .bool(let flag)?: return flag ? "true" : "false"
        case .number(let text)?: return isJSONNumber(text) ? text : quoted(text)
        case .json(let text)?:
            // A JSON value goes in as it is; text that is not JSON goes in as a string.
            let data = Data(text.utf8)
            return (try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)) != nil ? text : quoted(text)
        case .text(let text)?, .moment(let text)?: return quoted(text)
        case .binary?: return quoted(value?.copyText ?? "")
        }
    }

    /// A number JSON can hold as written: no "NaN", no leading "+", no leading zeros.
    private static func isJSONNumber(_ text: String) -> Bool {
        text.range(of: #"^-?(0|[1-9][0-9]*)(\.[0-9]+)?([eE][+-]?[0-9]+)?$"#, options: .regularExpression) != nil
    }

    private static func quoted(_ text: String) -> String {
        var out = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if scalar.value < 0x20 {
                    out += String(format: "\\u%04x", scalar.value)
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        return out + "\""
    }

    // MARK: HTML

    private static func html(columns: [String], rows: [[GridValue?]]) -> String {
        func escaped(_ text: String) -> String {
            text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
        }
        var lines = ["<table>", "  <thead>", "    <tr>" + columns.map { "<th>\(escaped($0))</th>" }.joined() + "</tr>", "  </thead>", "  <tbody>"]
        for row in rows {
            lines.append("    <tr>" + row.map { "<td>\(escaped($0?.copyText ?? "DEFAULT"))</td>" }.joined() + "</tr>")
        }
        lines += ["  </tbody>", "</table>"]
        return lines.joined(separator: "\n")
    }

    // MARK: Markdown

    private static func markdown(columns: [String], rows: [[GridValue?]]) -> String {
        func cell(_ text: String) -> String {
            oneLine(text).replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "|", with: "\\|")
        }
        var lines = ["| " + columns.map(cell).joined(separator: " | ") + " |", "|" + columns.map { _ in " --- |" }.joined()]
        for row in rows {
            lines.append("| " + row.map { cell($0?.copyText ?? "DEFAULT") }.joined(separator: " | ") + " |")
        }
        return lines.joined(separator: "\n")
    }

    // MARK: CSV

    private static func csvLine(_ row: [GridValue?]) -> String {
        row.map { csvField($0?.copyText ?? "DEFAULT") }.joined(separator: ",")
    }

    /// A field with a comma, a quote, a line break or outer spaces goes in quotes, with quotes doubled.
    private static func csvField(_ text: String) -> String {
        let needsQuotes = text.contains { $0 == "," || $0 == "\"" || $0.isNewline } || text.first == " " || text.last == " "
        return needsQuotes ? "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : text
    }
}
