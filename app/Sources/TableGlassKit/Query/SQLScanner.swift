import Foundation

/// Reads SQL text piece by piece: enough to find where statements end and what to colour.
/// It does not check that the SQL is right.
public enum SQLScanner {
    public enum Kind: Equatable, Sendable {
        case word, number, string, quotedName, comment, semicolon, other
    }

    public struct Token: Equatable, Sendable {
        public let kind: Kind
        /// In UTF-16 units, as text views count.
        public let range: NSRange
    }

    /// The text on one line where that says the same: after a comment that runs to the end of its line,
    /// or inside a quoted text, a line break has a meaning and stays.
    public static func oneLine(_ sql: String) -> String {
        guard sql.contains(where: \.isNewline) else { return sql }
        let text = sql as NSString
        let keeps = tokens(in: sql).contains { token in
            switch token.kind {
            case .comment: text.substring(with: token.range).hasPrefix("--")
            case .string, .quotedName: text.rangeOfCharacter(from: .newlines, range: token.range).location != NSNotFound
            default: false
            }
        }
        return keeps || sql.contains("#") ? sql : sql.replacingOccurrences(of: "\n", with: " ")
    }

    /// `backslashEscapes`: MySQL reads `\'` inside a string as a quote, and `#` as a comment.
    public static func tokens(in text: String, backslashEscapes: Bool = false) -> [Token] {
        let units = Array(text.utf16)
        var tokens: [Token] = []
        var index = 0
        func unit(_ at: Int) -> UInt16? { at < units.count ? units[at] : nil }
        func isWordStart(_ u: UInt16) -> Bool { (u >= 65 && u <= 90) || (u >= 97 && u <= 122) || u == 95 || u > 127 }
        func isDigit(_ u: UInt16) -> Bool { u >= 48 && u <= 57 }
        let quote: UInt16 = 39, doubleQuote: UInt16 = 34, backtick: UInt16 = 96, backslash: UInt16 = 92
        let dash: UInt16 = 45, slash: UInt16 = 47, star: UInt16 = 42, hash: UInt16 = 35, dollar: UInt16 = 36, newline: UInt16 = 10

        while index < units.count {
            let start = index
            let u = units[index]
            var kind = Kind.other
            if u == dash, unit(index + 1) == dash {
                kind = .comment
                while index < units.count, units[index] != newline { index += 1 }
            } else if u == hash, backslashEscapes {
                kind = .comment
                while index < units.count, units[index] != newline { index += 1 }
            } else if u == slash, unit(index + 1) == star {
                kind = .comment
                index += 2
                while index < units.count, !(units[index] == star && unit(index + 1) == slash) { index += 1 }
                index = min(index + 2, units.count)
            } else if u == quote || u == doubleQuote || u == backtick {
                kind = u == quote ? .string : .quotedName
                index += 1
                while index < units.count {
                    if units[index] == backslash, backslashEscapes, u != backtick {
                        index += 2
                        continue
                    }
                    if units[index] == u {
                        // A doubled quote is a quote inside the text.
                        if unit(index + 1) == u {
                            index += 2
                            continue
                        }
                        index += 1
                        break
                    }
                    index += 1
                }
                index = min(index, units.count)
            } else if u == dollar, let tagEnd = dollarTagEnd(units, index) {
                // PostgreSQL: $tag$ ... $tag$, with semicolons inside.
                kind = .string
                let tag = Array(units[index...tagEnd])
                index = tagEnd + 1
                while index < units.count {
                    if units[index] == dollar, index + tag.count <= units.count, Array(units[index..<(index + tag.count)]) == tag {
                        index += tag.count
                        break
                    }
                    index += 1
                }
            } else if isDigit(u) {
                kind = .number
                while index < units.count, isDigit(units[index]) || units[index] == 46 || isWordStart(units[index]) { index += 1 }
            } else if isWordStart(u) {
                kind = .word
                while index < units.count, isWordStart(units[index]) || isDigit(units[index]) || units[index] == dollar { index += 1 }
            } else if u == 59 {
                kind = .semicolon
                index += 1
            } else {
                index += 1
            }
            if kind != .other {
                tokens.append(Token(kind: kind, range: NSRange(location: start, length: index - start)))
            }
        }
        return tokens
    }

    /// The index of the closing `$` of a dollar-quote tag that opens at `start`, if one does.
    private static func dollarTagEnd(_ units: [UInt16], _ start: Int) -> Int? {
        var index = start + 1
        while index < units.count {
            let u = units[index]
            if u == 36 { return index }
            let isTagCharacter = (u >= 65 && u <= 90) || (u >= 97 && u <= 122) || u == 95 || (u >= 48 && u <= 57 && index > start + 1)
            if !isTagCharacter { return nil }
            index += 1
        }
        return nil
    }

    /// The statements of the text, without their semicolons and outer space. Comments alone are not a statement.
    public static func statements(in text: String, backslashEscapes: Bool = false) -> [NSRange] {
        let units = Array(text.utf16)
        var ranges: [NSRange] = []
        var start = 0
        func close(at end: Int, meaningful: Bool) {
            guard meaningful else { return }
            var from = start, to = end
            func isSpace(_ u: UInt16) -> Bool { u == 32 || u == 9 || u == 10 || u == 13 }
            while from < to, isSpace(units[from]) { from += 1 }
            while to > from, isSpace(units[to - 1]) { to -= 1 }
            if to > from { ranges.append(NSRange(location: from, length: to - from)) }
        }
        var meaningful = false
        var cursor = 0
        for token in tokens(in: text, backslashEscapes: backslashEscapes) {
            // Anything between tokens that is not space (operators, brackets) makes a statement too.
            if !meaningful, cursor < token.range.location {
                meaningful = units[cursor..<token.range.location].contains { !($0 == 32 || $0 == 9 || $0 == 10 || $0 == 13) }
            }
            cursor = token.range.location + token.range.length
            switch token.kind {
            case .semicolon:
                close(at: token.range.location, meaningful: meaningful)
                start = cursor
                meaningful = false
            case .comment:
                break
            default:
                meaningful = true
            }
        }
        if !meaningful, cursor < units.count {
            meaningful = units[cursor...].contains { !($0 == 32 || $0 == 9 || $0 == 10 || $0 == 13) }
        }
        close(at: units.count, meaningful: meaningful)
        return ranges
    }

    /// The statement the caret is in or just behind: the first one that ends at or after the caret, else the last.
    public static func statement(at caret: Int, in text: String, backslashEscapes: Bool = false) -> NSRange? {
        let all = statements(in: text, backslashEscapes: backslashEscapes)
        let units = Array(text.utf16)
        for range in all {
            // The semicolon, and the rest of its line, still belong to the statement.
            var end = range.location + range.length
            while end < units.count, units[end] != 10 {
                let u = units[end]
                if u == 59 || u == 32 || u == 9 || u == 13 { end += 1 } else { break }
            }
            if caret <= end { return range }
        }
        return all.last
    }

    public static let keywords: Set<String> = [
        "add", "all", "alter", "analyze", "and", "any", "as", "asc", "begin", "between", "by", "call", "cascade", "case", "check",
        "column", "commit", "constraint", "create", "cross", "current_date", "current_time", "current_timestamp", "database",
        "default", "delete", "desc", "distinct", "do", "drop", "else", "end", "except", "exists", "explain", "false", "fetch",
        "for", "foreign", "from", "full", "function", "grant", "group", "having", "if", "ilike", "in", "index", "inner", "insert",
        "intersect", "into", "is", "join", "key", "left", "like", "limit", "materialized", "not", "null", "offset", "on", "or",
        "order", "outer", "over", "partition", "primary", "procedure", "references", "returning", "revoke", "right", "rollback",
        "schema", "select", "set", "show", "table", "then", "to", "transaction", "trigger", "true", "truncate", "union", "unique",
        "update", "use", "using", "vacuum", "values", "view", "when", "where", "window", "with",
    ]
}
