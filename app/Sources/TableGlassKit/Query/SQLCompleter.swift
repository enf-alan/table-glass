import Foundation

/// The names the editor can suggest: what the database has.
/// A saved query that a keyword brings up.
public struct QuerySnippet: Equatable, Sendable {
    public var word: String
    public var name: String
    public var file: URL
}

public struct CompletionCatalog: Equatable, Sendable {
    /// Tables and views.
    public var tables: [String]
    public var functions: [String]
    /// The columns of each table, by the table's name in small letters.
    public var columns: [String: [String]]
    /// The other schemas.
    public var schemas: [String] = []
    /// The databases of the server.
    public var databases: [String] = []
    /// The names are MongoDB collections.
    public var isMongo = false
    /// Written before a suggested table, when the setting asks for it.
    public var prefix: String?
    public var snippets: [QuerySnippet] = []

    public init(tables: [String] = [], functions: [String] = [], columns: [String: [String]] = [:]) {
        self.tables = tables
        self.functions = functions
        self.columns = columns
    }
}

/// What the user wants suggested.
public struct CompletionOptions: Equatable, Sendable {
    public var tables = true
    public var functions = true
    public var keywords = true

    public init(tables: Bool = true, functions: Bool = true, keywords: Bool = true) {
        self.tables = tables
        self.functions = functions
        self.keywords = keywords
    }

    public var nothing: Bool { !tables && !functions && !keywords }
}

/// Works out what to suggest at the caret.
public enum SQLCompleter {
    public struct Suggestions: Equatable, Sendable {
        /// The part of the word typed so far; a suggestion replaces it.
        public var range: NSRange
        public var items: [String]
        /// The suggestions that stand for a saved query.
        public var snippets: [String: URL] = [:]
    }

    static let commonFunctions = [
        "abs", "avg", "cast", "coalesce", "concat", "count", "length", "lower", "max", "min", "now", "nullif", "replace",
        "round", "substring", "sum", "trim", "upper",
    ]

    private static let tableWords: Set<String> = ["from", "join", "into", "update", "table"]
    public static let limit = 60

    /// `forced`: asked for by hand (Esc), so also with nothing typed yet.
    public static func suggestions(
        text: String, caret: Int, catalog: CompletionCatalog, options: CompletionOptions = CompletionOptions(),
        backslashEscapes: Bool = false, forced: Bool = false
    ) -> Suggestions? {
        guard !options.nothing else { return nil }
        let whole = text as NSString
        let caret = min(max(caret, 0), whole.length)
        func isWord(_ u: unichar) -> Bool { (u >= 65 && u <= 90) || (u >= 97 && u <= 122) || (u >= 48 && u <= 57) || u == 95 || u > 127 }

        var start = caret
        while start > 0, isWord(whole.character(at: start - 1)) { start -= 1 }
        let partial = whole.substring(with: NSRange(location: start, length: caret - start))
        // A number is not the start of a name.
        if let first = partial.unicodeScalars.first, first.value >= 48, first.value <= 57 { return nil }

        // Nothing is suggested inside a string or a comment.
        let tokens = SQLScanner.tokens(in: text, backslashEscapes: backslashEscapes)
        for token in tokens where token.kind == .string || token.kind == .comment || token.kind == .quotedName {
            let end = token.range.location + token.range.length
            // At the end of a token that is not closed (a line comment, an open quote) the caret is still inside it.
            if caret > token.range.location, caret < end || (caret == end && isOpen(whole.substring(with: token.range))) { return nil }
        }

        let statement = SQLScanner.statement(at: caret, in: text, backslashEscapes: backslashEscapes) ?? NSRange(location: 0, length: whole.length)
        let aliases = Self.aliases(in: whole.substring(with: statement), backslashEscapes: backslashEscapes)
        let range = NSRange(location: start, length: caret - start)
        let needle = partial.lowercased()
        func matching(_ names: [String]) -> [String] {
            names.filter { needle.isEmpty || $0.lowercased().hasPrefix(needle) }
        }

        // After "name.": the columns of that table or alias.
        if start > 0, whole.character(at: start - 1) == 46 {
            var qualifierStart = start - 1
            while qualifierStart > 0, isWord(whole.character(at: qualifierStart - 1)) { qualifierStart -= 1 }
            let qualifier = whole.substring(with: NSRange(location: qualifierStart, length: start - 1 - qualifierStart)).lowercased()
            guard options.tables, !qualifier.isEmpty else { return nil }
            let table = aliases[qualifier] ?? qualifier
            guard let columns = catalog.columns[table] else { return nil }
            let items = matching(columns)
            return items.isEmpty ? nil : Suggestions(range: range, items: Array(items.prefix(limit)))
        }

        guard forced || !partial.isEmpty else { return nil }

        // The word before the one being typed decides what fits.
        var before = start
        while before > 0, [32, 9, 10, 13].contains(whole.character(at: before - 1)) { before -= 1 }
        var wordStart = before
        while wordStart > 0, isWord(whole.character(at: wordStart - 1)) { wordStart -= 1 }
        let previous = whole.substring(with: NSRange(location: wordStart, length: before - wordStart)).lowercased()

        // By the table's own name, also when the schema is put before it.
        let tables = matching(catalog.tables).map { name in catalog.prefix.map { "\($0).\(name)" } ?? name } + matching(catalog.schemas) + matching(catalog.databases)
        var snippets: [String: URL] = [:]
        for snippet in catalog.snippets where !needle.isEmpty && snippet.word.lowercased().hasPrefix(needle) {
            snippets["\(snippet.word) (\(snippet.name))"] = snippet.file
        }

        var items: [String] = snippets.keys.sorted()
        if tableWords.contains(previous) {
            if options.tables { items += tables }
        } else {
            if options.tables {
                // Columns of the tables this statement names come first.
                var seen = Set<String>()
                for table in aliases.values.sorted() where seen.insert(table).inserted {
                    items += matching(catalog.columns[table] ?? [])
                }
                items += matching(aliases.keys.filter { aliases[$0] != $0 }.sorted())
                items += tables
            }
            if options.functions {
                items += matching(catalog.functions)
                items += matching(commonFunctions)
            }
            if options.keywords {
                // Written the way the user is writing: small letters or capitals.
                let capitals = !partial.isEmpty && partial == partial.uppercased()
                items += matching(SQLScanner.keywords.sorted()).map { capitals ? $0.uppercased() : $0 }
            }
        }
        var seen = Set<String>()
        items = items.filter { seen.insert($0.lowercased()).inserted }
        // The word is already complete and nothing else starts with it.
        if items.count == 1, items[0].lowercased() == needle { return nil }
        return items.isEmpty ? nil : Suggestions(range: range, items: Array(items.prefix(limit)), snippets: snippets)
    }

    private static func isOpen(_ token: String) -> Bool {
        if token.hasPrefix("--") || token.hasPrefix("#") { return true }
        if token.hasPrefix("/*") { return !(token.count >= 4 && token.hasSuffix("*/")) }
        if token.hasPrefix("$") { return !(token.count >= 4 && token.hasSuffix("$")) }
        return token.count < 2 || token.last != token.first
    }

    /// The tables a statement names, by alias and by their own name, all in small letters.
    static func aliases(in statement: String, backslashEscapes: Bool = false) -> [String: String] {
        let whole = statement as NSString
        let tokens = SQLScanner.tokens(in: statement, backslashEscapes: backslashEscapes).filter { $0.kind != .comment }
        var result: [String: String] = [:]
        func name(_ token: SQLScanner.Token) -> String {
            var text = whole.substring(with: token.range)
            if token.kind == .quotedName, text.count >= 2 {
                text = String(text.dropFirst().dropLast())
            }
            return text.lowercased()
        }
        func isName(_ token: SQLScanner.Token) -> Bool {
            token.kind == .quotedName || (token.kind == .word && !SQLScanner.keywords.contains(name(token)))
        }
        var index = 0
        while index < tokens.count {
            let token = tokens[index]
            guard token.kind == .word, ["from", "join", "update", "into"].contains(name(token)) else {
                index += 1
                continue
            }
            let listed = name(token) == "from"
            index += 1
            // One table, or for FROM a list of them with commas between.
            while index < tokens.count, isName(tokens[index]) {
                var table = name(tokens[index])
                var end = tokens[index].range.location + tokens[index].range.length
                index += 1
                // schema.table: the table is the last part.
                while index < tokens.count, isName(tokens[index]), tokens[index].range.location == end + 1, whole.character(at: end) == 46 {
                    table = name(tokens[index])
                    end = tokens[index].range.location + tokens[index].range.length
                    index += 1
                }
                result[table] = table
                if index < tokens.count, tokens[index].kind == .word, name(tokens[index]) == "as" { index += 1 }
                if index < tokens.count, isName(tokens[index]), !followsComma(tokens, index, whole) {
                    result[name(tokens[index])] = table
                    end = tokens[index].range.location + tokens[index].range.length
                    index += 1
                }
                guard listed, index < tokens.count, isName(tokens[index]), whole.substring(with: NSRange(location: end, length: tokens[index].range.location - end)).contains(",") else { break }
            }
        }
        return result
    }

    /// Whether a comma stands between the token before `index` and the token at `index`.
    private static func followsComma(_ tokens: [SQLScanner.Token], _ index: Int, _ whole: NSString) -> Bool {
        guard index > 0 else { return false }
        let end = tokens[index - 1].range.location + tokens[index - 1].range.length
        return whole.substring(with: NSRange(location: end, length: tokens[index].range.location - end)).contains(",")
    }
}
