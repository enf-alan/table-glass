import Foundation

/// How the rows of a table must be written so that they can be put in again.
public struct InsertRules: Equatable, Sendable {
    /// Columns the server works out by itself; a value for them is refused.
    public var computed: Set<String> = []
    /// PostgreSQL takes numbers for a GENERATED ALWAYS column only when the statement says so.
    public var overridesIdentity = false
    public init(computed: Set<String> = [], overridesIdentity: Bool = false) {
        self.computed = computed
        self.overridesIdentity = overridesIdentity
    }
}

/// What a SQL export asks a database besides the rows and the CREATE statements.
public protocol InsertRuling: Sendable {
    func insertRules(table: String, schema: String?) async throws -> InsertRules
}

/// The statements around the rows of one table or view in a SQL export.
struct ExportScript {
    let item: SidebarItem
    let browser: TableBrowsing

    var isView: Bool { item.kind == .view }

    /// The schema the statements name: PostgreSQL's. MySQL's is the database itself, and a file that names it would
    /// drop and fill the tables of that database, whichever one it is imported into.
    static func schema(_ schema: String?, _ browser: TableBrowsing) -> String? {
        (browser as? StructureEditing)?.hasSequences == true ? schema : nil
    }

    /// Whether this database can say how its tables are made (not MongoDB).
    static func isOffered(_ browser: TableBrowsing) -> Bool { browser is TableScripting && browser is ItemManaging }

    /// What starts a comment: the statements of MongoDB are JavaScript.
    static func comment(_ browser: TableBrowsing) -> String { browser is DocumentBrowsing ? "//" : "--" }

    /// MySQL and SQLite check foreign keys while a file runs; the check is put off until its end.
    static func start(_ browser: TableBrowsing) -> String {
        guard let editor = browser as? StructureEditing, !editor.hasSequences else { return "" }
        return editor.hasAutoIncrement ? "SET FOREIGN_KEY_CHECKS = 0;\n" : "PRAGMA foreign_keys = OFF;\n"
    }

    static func end(_ browser: TableBrowsing) -> String {
        guard let editor = browser as? StructureEditing, !editor.hasSequences else { return "" }
        return editor.hasAutoIncrement ? "\nSET FOREIGN_KEY_CHECKS = 1;\n" : "\nPRAGMA foreign_keys = ON;\n"
    }

    var drop: String {
        let kind = item.group == "Materialized Views" ? "MATERIALIZED VIEW" : isView ? "VIEW" : "TABLE"
        let plain = SidebarItem(name: item.name, kind: item.kind, group: item.group, schema: Self.schema(item.schema, browser))
        return "DROP \(kind) IF EXISTS \((browser as? ItemManaging)?.quotedName(of: plain) ?? item.name);\n"
    }

    /// The CREATE statements, each ended; first the types of its own that a PostgreSQL table uses.
    func structure() async throws -> String {
        guard !isView else {
            guard let reader = browser as? DefinitionReading, reader.hasDefinition(item) else { throw unknown }
            return Self.ended(try await reader.definition(of: item))
        }
        guard let reader = browser as? TableScripting else { throw unknown }
        return try await types() + Self.ended(try await reader.tableScript(table: item.name, schema: item.schema))
    }

    private var unknown: ConnectionFailure { ConnectionFailure("This database does not say how \(item.name) is made.") }

    static func ended(_ text: String) -> String {
        let whole = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return whole + (whole.hasSuffix(";") ? "\n" : ";\n")
    }

    private func types() async throws -> String {
        guard let editor = browser as? StructureEditing, editor.hasSequences, let reader = browser as? DefinitionReading else { return "" }
        var out = ""
        var seen: Set<String> = []
        for column in try await editor.definition(table: item.name, schema: item.schema).columns {
            var name = column.dataType
            while name.hasSuffix("[]") { name = String(name.dropLast(2)) }
            var schema = item.schema
            if let dot = name.firstIndex(of: "."), !name.hasPrefix("\"") {
                schema = String(name[..<dot])
                name = String(name[name.index(after: dot)...])
            }
            name = name.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            // The server's own types are not found in the table's schema, and need no statement.
            guard seen.insert("\(schema ?? "").\(name)").inserted,
                  let text = try? await reader.definition(of: SidebarItem(name: name, kind: .type, group: "Types", schema: schema)),
                  text.range(of: #"^\s*CREATE (TYPE|DOMAIN)"#, options: .regularExpression) != nil else { continue }
            // A type has no IF NOT EXISTS: one that is there already is left as it is.
            out += "DO $tableglass$ BEGIN\n\(Self.ended(text))EXCEPTION WHEN duplicate_object THEN NULL;\nEND $tableglass$;\n"
        }
        return out
    }

    func rules() async throws -> InsertRules {
        try await (browser as? InsertRuling)?.insertRules(table: item.name, schema: item.schema) ?? InsertRules()
    }

    /// PostgreSQL's counters know nothing of rows that bring their own numbers: this puts them behind the highest one.
    func counter() async throws -> String {
        guard !isView, let editor = browser as? StructureEditing, editor.hasSequences,
              let column = try await editor.definition(table: item.name, schema: item.schema).columns.first(where: \.isAutoIncrement)
        else { return "" }
        let table = (browser as? ItemManaging)?.quotedName(of: item) ?? item.name
        func text(_ name: String) -> String { "'" + name.replacingOccurrences(of: "'", with: "''") + "'" }
        let quoted = "\"" + column.name.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        return "SELECT setval(pg_get_serial_sequence(\(text(table)), \(text(column.name))), COALESCE(MAX(\(quoted)), 1), MAX(\(quoted)) IS NOT NULL) FROM \(table);\n"
    }

    /// The INSERT statements as this table takes them.
    static func inserts(_ statements: [String], _ rules: InsertRules) -> [String] {
        guard rules.overridesIdentity else { return statements }
        return statements.map { statement in
            guard let place = statement.range(of: ") VALUES (") else { return statement }
            return statement.replacingCharacters(in: place, with: ") OVERRIDING SYSTEM VALUE VALUES (")
        }
    }

    /// The items with every table behind the ones its foreign keys point at, and views last. A circle stays as it was.
    static func ordered(_ items: [SidebarItem], browser: TableBrowsing) async throws -> [SidebarItem] {
        guard let editor = browser as? StructureEditing else { return items }
        let tables = items.filter { $0.kind == .table }
        let names = Set(tables.map(\.name))
        var needs: [String: Set<String>] = [:]
        for table in tables {
            needs[table.name] = Set(try await editor.definition(table: table.name, schema: table.schema).foreignKeys.map(\.referencedTable))
                .intersection(names).subtracting([table.name])
        }
        var out: [SidebarItem] = []
        var done: Set<String> = []
        var open: Set<String> = []
        func add(_ table: SidebarItem) {
            guard !done.contains(table.name), open.insert(table.name).inserted else { return }
            for other in tables where needs[table.name]?.contains(other.name) == true { add(other) }
            done.insert(table.name)
            out.append(table)
        }
        tables.forEach(add)
        return out + items.filter { $0.kind != .table }
    }
}
