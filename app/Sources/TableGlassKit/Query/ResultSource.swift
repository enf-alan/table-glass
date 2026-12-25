import Foundation

/// The one table a SELECT reads, and which columns of its result are plain columns of that table.
/// Anything this does not understand for certain gives no source: the result then stays read only.
public struct ResultSource: Equatable, Sendable {
    public enum Item: Equatable, Sendable {
        /// `*` or `t.*`
        case all
        /// A column under its own name.
        case column(String)
        /// An expression, or a column under another name.
        case other
    }

    public var schema: String?
    public var table: String
    public var items: [Item]

    /// `foldsNames`: names without quotes are lower case (PostgreSQL).
    public static func find(in sql: String, foldsNames: Bool, backslashEscapes: Bool = false) -> ResultSource? {
        let text = sql as NSString
        struct Part { var kind: SQLScanner.Kind; var text: String }
        var parts: [Part] = []
        // The scanner leaves signs out: they are what stands between its tokens.
        var end = 0
        func signs(upTo place: Int) {
            parts += text.substring(with: NSRange(location: end, length: place - end)).filter { !$0.isWhitespace }.map { Part(kind: .other, text: String($0)) }
        }
        for token in SQLScanner.tokens(in: sql, backslashEscapes: backslashEscapes) {
            signs(upTo: token.range.location)
            end = token.range.upperBound
            if token.kind != .comment { parts.append(Part(kind: token.kind, text: text.substring(with: token.range))) }
        }
        signs(upTo: text.length)
        while parts.last?.kind == .semicolon { parts.removeLast() }

        func word(_ at: Int) -> String? { parts.indices.contains(at) && parts[at].kind == .word ? parts[at].text.lowercased() : nil }
        func sign(_ at: Int) -> String? { parts.indices.contains(at) && parts[at].kind == .other ? parts[at].text : nil }
        func name(_ at: Int) -> String? {
            guard parts.indices.contains(at) else { return nil }
            let text = parts[at].text
            if parts[at].kind == .word { return foldsNames ? text.lowercased() : text }
            guard parts[at].kind == .quotedName, text.count >= 2, let quote = text.first else { return nil }
            return text.dropFirst().dropLast().replacingOccurrences(of: "\(quote)\(quote)", with: String(quote))
        }

        guard word(0) == "select", let first = word(1).map({ !["distinct", "all", "into"].contains($0) }) ?? (parts.count > 1 ? true : nil), first else { return nil }
        // FROM outside of any brackets.
        var depth = 0
        var from: Int?
        var commas: [Int] = []
        for at in 1..<parts.count {
            switch sign(at) {
            case "(", "[": depth += 1
            case ")", "]": depth -= 1
            case "," where depth == 0: commas.append(at)
            default: break
            }
            // `extract(x from y)` stands in brackets.
            if depth == 0, word(at) == "into" { return nil }
            if depth == 0, word(at) == "from", sign(at - 1) != "." { from = at; break }
        }
        guard depth == 0, let from, from > 1, let firstName = name(from + 1), parts[from + 1].kind != .word || !reserved.contains(firstName.lowercased()) else { return nil }

        var next = from + 2
        var source = ResultSource(schema: nil, table: firstName, items: [])
        if sign(next) == "." {
            guard let second = name(next + 1) else { return nil }
            source.schema = firstName
            source.table = second
            next += 2
        }
        var known = [source.table]
        if word(next) == "as" {
            guard let alias = name(next + 1) else { return nil }
            known = [alias]
            next += 2
        } else if let alias = name(next), parts[next].kind == .quotedName || !reserved.contains(alias.lowercased()) {
            known = [alias]
            next += 1
        }
        // Then only what picks and orders rows.
        guard next == parts.count || ["where", "order", "limit", "offset", "fetch", "for"].contains(word(next) ?? "") else { return nil }
        depth = 0
        for at in next..<max(parts.count, next) {
            if sign(at) == "(" { depth += 1 }
            if sign(at) == ")" { depth -= 1 }
            if depth == 0, ["union", "intersect", "except", "group", "having", "into", "window", "procedure"].contains(word(at) ?? "") { return nil }
        }

        var start = 1
        for end in commas.filter({ $0 < from }) + [from] {
            source.items.append(item(Array(start..<end), known: known))
            start = end + 1
        }
        return source

        func item(_ at: [Int], known: [String]) -> Item {
            var at = at
            // `t.` in front.
            if at.count >= 3, sign(at[1]) == ".", let table = name(at[0]), known.contains(table) { at.removeFirst(2) }
            if at.count == 1, sign(at[0]) == "*" { return .all }
            guard let first = at.first, let column = name(first), parts[first].kind == .quotedName || !["null", "true", "false", "default"].contains(column.lowercased()) else { return .other }
            if at.count == 1 { return .column(column) }
            // `id AS id`
            let alias = at.count == 3 && word(at[1]) == "as" ? name(at[2]) : at.count == 2 ? name(at[1]) : nil
            return alias == column ? .column(column) : .other
        }
    }

    private static let reserved: Set<String> = [
        "where", "order", "limit", "offset", "fetch", "for", "join", "inner", "left", "right", "full", "cross", "natural", "on", "using", "group", "having",
        "union", "intersect", "except", "window", "only", "lateral", "partition", "use", "force", "ignore", "indexed", "not", "tablesample", "select", "straight_join",
        "returning", "into", "unnest", "values", "table", "as", "procedure", "lock",
    ]

    /// Which columns of the result can be changed; `nil` when its rows cannot be found again in the table.
    func editableColumns(_ columns: [GridColumn], info: [GridColumnInfo]) -> Set<Int>? {
        let keys = info.filter(\.isPrimaryKey).map(\.name)
        guard !keys.isEmpty, Set(columns.map(\.name)).count == columns.count else { return nil }
        var found: [String?] = []
        for item in items {
            switch item {
            case .all: found += info.map(\.name)
            case .column(let name): found.append(name)
            case .other: found.append(nil)
            }
        }
        guard found.count == columns.count else { return nil }
        let names = Set(info.map(\.name))
        var editable = Set<Int>()
        for (index, name) in found.enumerated() {
            guard let name else { continue }
            // Not what was expected: then nothing here is certain.
            guard name == columns[index].name else { return nil }
            if names.contains(name) { editable.insert(index) }
        }
        let shown = Set(editable.map { columns[$0].name })
        return keys.allSatisfy(shown.contains) ? editable : nil
    }
}

/// Says in which schema or database a table is that was named without one.
protocol TableResolving: Sendable {
    /// Names without quotes are lower case.
    var foldsNames: Bool { get }
    /// `nil` when there is no such table.
    func home(of table: String, schema: String?) async throws -> String?
}
