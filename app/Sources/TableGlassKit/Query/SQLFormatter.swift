import Foundation

/// Reformats SQL: Beautify lays it out over lines, Uglify squeezes it onto one.
/// It works on the words and signs of the text and does not need to understand the statement.
public enum SQLFormatter {
    public struct Failure: LocalizedError, Equatable {
        public let message: String
        public var errorDescription: String? { message }
    }

    /// How Beautify lays the clauses out.
    public enum Layout: String, CaseIterable, Sendable {
        case standard = "Standard"
        /// The keywords in a column of ten characters, the rest beside them.
        case tabularLeft = "Tabular Left"
        case tabularRight = "Tabular Right"
    }

    /// Words written in capitals by Beautify. Only words that cannot be a plain table or column name.
    static let reserved: Set<String> = [
        "add", "all", "alter", "and", "as", "asc", "between", "by", "case", "column", "constraint", "create", "cross", "default",
        "delete", "desc", "distinct", "drop", "else", "end", "except", "exists", "false", "foreign", "from", "full", "group",
        "having", "in", "inner", "insert", "intersect", "into", "is", "join", "left", "like", "limit", "natural", "not", "null",
        "offset", "on", "or", "order", "outer", "primary", "references", "returning", "right", "select", "set", "table", "then",
        "true", "union", "unique", "update", "using", "values", "when", "where", "with",
    ]

    /// Start a line of their own; what follows is indented under them.
    private static let clauses: Set<String> = [
        "SELECT", "FROM", "WHERE", "GROUP BY", "ORDER BY", "HAVING", "LIMIT", "OFFSET", "VALUES", "SET", "RETURNING",
        "INSERT INTO", "UPDATE", "DELETE FROM",
    ]
    private static let setOperations: Set<String> = ["UNION", "UNION ALL", "EXCEPT", "INTERSECT"]

    private static let operators = [
        "->>", "#>>", "!~*", "<=", ">=", "<>", "!=", "||", "::", "->", "#>", "@>", "<@", ":=", "==", "<<", ">>", "&&", "~*", "!~",
    ]
    private static let spacedSigns: Set<Character> = ["+", "-", "*", "/", "%", "=", "<", ">", "|", "&", "^", "~"]

    private enum Kind: Equatable {
        case word            // a name
        case keyword         // a reserved word, or several that belong together ("GROUP BY")
        case literal         // number, string, quoted name
        case lineComment
        case blockComment
        case sign            // operators and brackets
    }

    private struct Piece {
        var kind: Kind
        var text: String
        /// Capitals, for keywords.
        var upper: String
        /// The source had space before it.
        var gapBefore: Bool
    }

    private static func pieces(_ sql: String, backslashEscapes: Bool) throws -> [Piece] {
        let whole = sql as NSString
        var result: [Piece] = []
        var cursor = 0
        func isSpace(_ u: unichar) -> Bool { u == 32 || u == 9 || u == 10 || u == 13 }

        func addSigns(upTo end: Int) {
            var gap = false
            while cursor < end {
                let u = whole.character(at: cursor)
                if isSpace(u) {
                    gap = true
                    cursor += 1
                    continue
                }
                let rest = whole.substring(with: NSRange(location: cursor, length: min(3, end - cursor)))
                let sign = operators.first { rest.hasPrefix($0) } ?? String(rest.prefix(1))
                result.append(Piece(kind: .sign, text: sign, upper: sign, gapBefore: gap || (result.isEmpty && cursor > 0)))
                cursor += (sign as NSString).length
                gap = false
            }
        }

        for token in SQLScanner.tokens(in: sql, backslashEscapes: backslashEscapes) {
            let hadGap = token.range.location > cursor && isSpace(whole.character(at: token.range.location - 1))
            addSigns(upTo: token.range.location)
            let text = whole.substring(with: token.range)
            let kind: Kind
            switch token.kind {
            case .word:
                kind = reserved.contains(text.lowercased()) ? .keyword : .word
            case .number:
                kind = .literal
            case .string, .quotedName:
                let closed: Bool
                if text.hasPrefix("$") {
                    closed = text.count >= 4 && text.hasSuffix("$")
                } else {
                    closed = text.count >= 2 && text.last == text.first
                }
                guard closed else { throw Failure(message: "This text cannot be formatted: a quote is not closed.") }
                kind = .literal
            case .comment:
                if text.hasPrefix("/*") {
                    guard text.count >= 4, text.hasSuffix("*/") else { throw Failure(message: "This text cannot be formatted: a comment is not closed.") }
                    kind = .blockComment
                } else {
                    kind = .lineComment
                }
            case .semicolon, .other:
                kind = .sign
            }
            result.append(Piece(kind: kind, text: text, upper: text.uppercased(), gapBefore: hadGap))
            cursor = token.range.location + token.range.length
        }
        addSigns(upTo: whole.length)
        return joinKeywords(result)
    }

    /// "group" "by" becomes one keyword, and so do the kinds of join.
    private static func joinKeywords(_ pieces: [Piece]) -> [Piece] {
        let pairs: [[String]] = [
            ["GROUP", "BY"], ["ORDER", "BY"], ["INSERT", "INTO"], ["DELETE", "FROM"], ["UNION", "ALL"],
            ["LEFT", "OUTER", "JOIN"], ["RIGHT", "OUTER", "JOIN"], ["FULL", "OUTER", "JOIN"],
            ["PRIMARY", "KEY"], ["FOREIGN", "KEY"],
            ["LEFT", "JOIN"], ["RIGHT", "JOIN"], ["FULL", "JOIN"], ["INNER", "JOIN"], ["CROSS", "JOIN"], ["NATURAL", "JOIN"],
        ]
        var result: [Piece] = []
        var index = 0
        while index < pieces.count {
            var joined = false
            if pieces[index].kind == .keyword {
                for words in pairs where index + words.count <= pieces.count {
                    let slice = pieces[index..<(index + words.count)]
                    if slice.allSatisfy({ $0.kind == .keyword || $0.kind == .word }), slice.map(\.upper) == words {
                        let text = slice.map(\.text).joined(separator: " ")
                        result.append(Piece(kind: .keyword, text: text, upper: words.joined(separator: " "), gapBefore: pieces[index].gapBefore))
                        index += words.count
                        joined = true
                        break
                    }
                }
            }
            if !joined {
                result.append(pieces[index])
                index += 1
            }
        }
        return result
    }

    // MARK: Beautify

    private enum Bracket {
        /// A function call, a list of values: stays on the line.
        case inline
        /// A query in brackets: its own indented block. Holds what to go back to.
        case query(level: Int, inClause: Bool, closeAt: Int)
        /// The columns of CREATE TABLE: one per line.
        case list(level: Int)
    }

    public static func beautify(_ sql: String, backslashEscapes: Bool = false, uppercaseKeywords: Bool = true, indent: String = "  ", layout: Layout = .standard) throws -> String {
        let tabular = layout != .standard
        let indent = tabular ? String(repeating: " ", count: 10) : indent
        /// The first word of a long keyword fills the column: "LEFT      JOIN".
        func column(_ keyword: String) -> String {
            guard tabular else { return keyword }
            var words = [keyword]
            if keyword.count >= 10 { words = keyword.split(separator: " ", maxSplits: 1).map(String.init) }
            let gap = String(repeating: " ", count: max(0, 9 - words[0].count))
            words[0] = layout == .tabularLeft ? words[0] + gap : gap + words[0]
            return words.joined(separator: " ")
        }
        let all = try pieces(sql, backslashEscapes: backslashEscapes)
        var out = ""
        var lineIsEmpty = true
        var level = 0
        var inClause = false
        var stack: [Bracket] = []
        /// A line break owed before the next piece: its indent, and whether a blank line comes first.
        var pending: (level: Int, blank: Bool)?
        var glueNext = false
        var betweenOpen = false
        var statementStart = 0

        func breakLine(_ to: Int, blank: Bool = false) {
            while out.hasSuffix(" ") { out.removeLast() }
            if !out.isEmpty { out += blank ? "\n\n" : "\n" }
            out += String(repeating: indent, count: to)
            lineIsEmpty = true
        }
        func emit(_ text: String, space: Bool = true) {
            if let owed = pending {
                breakLine(owed.level, blank: owed.blank)
                pending = nil
            }
            if !lineIsEmpty, space, !glueNext { out += " " }
            out += text
            lineIsEmpty = false
            glueNext = false
        }
        var contentLevel: Int { inClause ? level + 1 : level }
        var inInline: Bool {
            if case .inline = stack.last { return true }
            return false
        }

        for (index, piece) in all.enumerated() {
            let previous = index > 0 ? all[index - 1] : nil
            let next = index + 1 < all.count ? all[index + 1] : nil
            let afterOpener = previous?.kind == .sign && ["(", ".", "::", "["].contains(previous?.text ?? "")
            switch piece.kind {
            case .lineComment:
                emit(piece.text)
                pending = (contentLevel, false)
            case .blockComment:
                emit(piece.text)
            case .literal, .word:
                emit(piece.text, space: !afterOpener)
            case .keyword:
                let text = uppercaseKeywords ? piece.upper : piece.text
                if inInline {
                    emit(text, space: !afterOpener)
                } else if clauses.contains(piece.upper), !(piece.upper == "SET" && previous?.upper == "DEFAULT") {
                    if !lineIsEmpty, pending == nil { breakLine(level) } else if let owed = pending { pending = (level, owed.blank) }
                    emit(column(text))
                    inClause = true
                    // SELECT DISTINCT stays together.
                    if !tabular, !(piece.upper == "SELECT" && (next?.upper == "DISTINCT" || next?.upper == "ALL")) {
                        pending = (level + 1, false)
                    }
                } else if piece.upper == "DISTINCT" || piece.upper == "ALL", previous?.upper == "SELECT" {
                    emit(text)
                    if !tabular { pending = (level + 1, false) }
                } else if setOperations.contains(piece.upper) {
                    pending = nil
                    breakLine(level)
                    emit(text)
                    inClause = false
                } else if piece.upper.hasSuffix("JOIN") {
                    pending = nil
                    breakLine(tabular ? level : level + 1)
                    emit(column(text))
                } else if piece.upper == "AND" || piece.upper == "OR" {
                    if piece.upper == "AND", betweenOpen {
                        betweenOpen = false
                        emit(text)
                    } else {
                        pending = nil
                        breakLine(tabular && inClause ? level : contentLevel)
                        emit(tabular && inClause ? column(text) : text)
                    }
                } else {
                    if piece.upper == "BETWEEN" { betweenOpen = true }
                    emit(text, space: !afterOpener)
                }
            case .sign:
                switch piece.text {
                case "(":
                    let opensQuery = next?.upper == "SELECT" || next?.upper == "WITH"
                    let isColumnList = stack.isEmpty && !inClause
                        && all[statementStart..<index].prefix(3).map(\.upper).starts(with: ["CREATE", "TABLE"])
                        && !all[statementStart..<index].contains { $0.text == "(" }
                    // A name right before the bracket is a function or a type: no space.
                    let call = previous?.kind == .word && !piece.gapBefore
                    emit("(", space: !(call || afterOpener) || isColumnList)
                    if opensQuery {
                        stack.append(.query(level: level, inClause: inClause, closeAt: contentLevel))
                        level = contentLevel + 1
                        inClause = false
                        pending = (level, false)
                    } else if isColumnList {
                        stack.append(.list(level: level))
                        pending = (level + 1, false)
                    } else {
                        stack.append(.inline)
                        glueNext = true
                    }
                case ")":
                    guard let open = stack.popLast() else { throw Failure(message: "This text cannot be formatted: there is a \")\" too many.") }
                    switch open {
                    case .inline:
                        emit(")", space: false)
                    case .query(let oldLevel, let oldClause, let closeAt):
                        level = oldLevel
                        inClause = oldClause
                        pending = nil
                        breakLine(closeAt)
                        emit(")")
                    case .list(let oldLevel):
                        pending = nil
                        breakLine(oldLevel)
                        emit(")")
                    }
                case ",":
                    emit(",", space: false)
                    switch stack.last {
                    case .inline?: break
                    case .list(let listLevel)?: pending = (listLevel + 1, false)
                    case .query?, nil: if inClause { pending = (level + 1, false) }
                    }
                case ";":
                    guard stack.isEmpty else { throw Failure(message: "This text cannot be formatted: a bracket is not closed.") }
                    pending = nil
                    emit(";", space: false)
                    level = 0
                    inClause = false
                    betweenOpen = false
                    statementStart = index + 1
                    pending = (0, true)
                case ".", "::":
                    emit(piece.text, space: false)
                    glueNext = true
                default:
                    if piece.text.count > 1 || spacedSigns.contains(piece.text.first ?? " ") {
                        if piece.text == "*", afterOpener {
                            emit("*", space: false)
                        } else if piece.text == "-" || piece.text == "+", previous == nil || previous?.kind == .keyword
                            || (previous?.kind == .sign && previous?.text != ")" && previous?.text != "]") {
                            // A sign of a number, not a subtraction.
                            emit(piece.text, space: !afterOpener)
                            glueNext = true
                        } else {
                            emit(piece.text)
                        }
                    } else {
                        // A sign this formatter has no rule for ($1, :name, @var, [1]): kept as it was written.
                        emit(piece.text, space: piece.gapBefore)
                        glueNext = !(next?.gapBefore ?? true)
                    }
                }
            }
        }
        guard stack.isEmpty else { throw Failure(message: "This text cannot be formatted: a bracket is not closed.") }
        while out.hasSuffix(" ") || out.hasSuffix("\n") { out.removeLast() }
        return out
    }

    // MARK: Uglify

    public static func uglify(_ sql: String, backslashEscapes: Bool = false) throws -> String {
        let all = try pieces(sql, backslashEscapes: backslashEscapes)
        var out = ""
        var previous: Piece?
        func isName(_ piece: Piece) -> Bool { piece.kind == .word || piece.kind == .keyword || piece.kind == .literal }
        for piece in all {
            var text = piece.text
            if piece.kind == .lineComment {
                // A line comment would swallow the rest of the one line.
                let body = text.drop { $0 == "-" || $0 == "#" }.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "*/", with: "* /")
                text = "/* \(body) */"
            }
            if let previous {
                let comment = piece.kind == .lineComment || piece.kind == .blockComment || previous.kind == .lineComment || previous.kind == .blockComment
                // Two names need a space; signs do not, except where the source kept two signs apart ("- -1").
                if (isName(previous) && isName(piece)) || comment || (previous.kind == .sign && piece.kind == .sign && piece.gapBefore
                    && !["(", ")", ",", ";"].contains(previous.text) && !["(", ")", ",", ";"].contains(piece.text)) {
                    out += " "
                }
            }
            out += text
            previous = piece
        }
        return out
    }
}
