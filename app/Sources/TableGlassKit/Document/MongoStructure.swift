import Foundation

/// The structure of a collection: the fields its documents have, and its indexes. Collections are made,
/// renamed, emptied, copied and dropped here too. Every change is a shell statement, and what
/// Preview shows is what Commit sends.
public final class MongoStructure: @unchecked Sendable {
    /// How many documents are read to learn the fields.
    static let sampleSize = 1000

    private let link: MongoCommanding
    /// Told which collection changed, so that its rows are read afresh.
    private let changed: @Sendable (String) -> Void
    private let lock = NSLock()
    /// By collection and index: what the server said about the index.
    private var specs: [String: [String: JSONValue]] = [:]

    public init(link: MongoCommanding, changed: @escaping @Sendable (String) -> Void = { _ in }) {
        self.link = link
        self.changed = changed
    }

    // MARK: Reading

    private func readSpecs(_ table: String) async throws -> [JSONValue] {
        var found: [JSONValue] = []
        do {
            let reply = try JSONValue(parsing: try await link.command(JSONValue.object(["listIndexes": .string(table), "cursor": .object(["batchSize": .number("1000")])]).text, admin: false))
            found = reply["cursor"]?["firstBatch"]?.items ?? []
        } catch {
            // A view has no indexes, and a collection that was dropped meanwhile has none either.
            let text = error.localizedDescription.lowercased()
            guard text.contains("is a view") || text.contains("on view") || text.contains("ns does not exist") || text.contains("namespacenotfound") else { throw error }
        }
        let byName = Dictionary(found.compactMap { spec in spec["name"]?.stringValue.map { ($0, spec) } }) { first, _ in first }
        lock.withLock { specs[table] = byName }
        return found
    }

    /// The fields in the order they are first met, each with its types and how many of the documents have it.
    static func fields(of documents: [JSONValue]) -> [StructureColumn] {
        var order: [String] = []
        var types: [String: [String]] = [:]
        var seen: [String: Int] = [:]
        var empty: Set<String> = []
        for document in documents {
            for field in document.fields ?? [] {
                if seen[field.name] == nil { order.append(field.name) }
                seen[field.name, default: 0] += 1
                if field.value == .null { empty.insert(field.name); continue }
                let type = DocumentViewModel.kindName(field.value)
                if types[field.name]?.contains(type) != true { types[field.name, default: []].append(type) }
            }
        }
        if let place = order.firstIndex(of: "_id") { order.insert(order.remove(at: place), at: 0) }
        return order.map { name in
            StructureColumn(
                name: name, dataType: types[name]?.joined(separator: ", ") ?? "Null",
                isNullable: empty.contains(name) || (seen[name] ?? 0) < documents.count, isPrimaryKey: name == "_id",
                extra: "\((seen[name] ?? 0).formatted()) of \(documents.count.formatted())"
            )
        }
    }

    /// An index as the list shows it: `email`, `created DESC`, `body text`, `place 2dsphere`.
    static func index(_ spec: JSONValue) -> StructureIndex {
        let name = spec["name"]?.stringValue ?? ""
        var columns: [String] = []
        var method = "btree"
        for field in spec["key"]?.fields ?? [] {
            if field.name == "_fts" {
                method = "text"
                columns += (spec["weights"]?.fields ?? []).map { "\($0.name) text" }
            } else if field.name == "_ftsx" {
                continue
            } else if let kind = field.value.stringValue {
                method = kind
                columns.append("\(field.name) \(kind)")
            } else {
                columns.append(field.value.text.hasPrefix("-") ? "\(field.name) DESC" : field.name)
            }
        }
        if spec["sparse"] == .bool(true) { method += ", sparse" }
        if let seconds = spec["expireAfterSeconds"]?.intValue { method += ", ttl \(seconds)" }
        if spec["partialFilterExpression"] != nil { method += ", partial" }
        return StructureIndex(name: name, columns: columns, isUnique: spec["unique"] == .bool(true) || name == "_id_", isPrimary: name == "_id_", method: method)
    }

    // MARK: Statements

    private static func quoted(_ text: String) -> String { JSONValue.string(text).text }

    private static let kinds = ["text", "2dsphere", "2d", "hashed"]

    /// What an index needs besides its keys and its name, taken from the index it replaces.
    private static func kept(_ spec: JSONValue?, sameColumns: Bool) -> [JSONField] {
        let left = ["v", "key", "ns", "name", "unique", "textIndexVersion", "2dsphereIndexVersion"]
        return (spec?.fields ?? []).filter { !left.contains($0.name) && (sameColumns || $0.name != "weights") }
    }

    static func createIndex(_ index: StructureIndex, on table: String, keeping old: [JSONField] = []) throws -> String {
        guard !index.name.isEmpty else { throw ConnectionFailure("An index needs a name.") }
        guard !index.columns.isEmpty else { throw ConnectionFailure("The index \"\(index.name)\" needs a field, such as email or created DESC.") }
        var keys: [JSONField] = []
        for column in index.columns {
            var name = column
            var value = JSONValue.number("1")
            // The last word can be the direction or the kind.
            if let space = column.lastIndex(of: " ") {
                let word = String(column[column.index(after: space)...])
                let before = column[..<space].trimmingCharacters(in: .whitespaces)
                switch word.lowercased() {
                case "asc", "1": name = before
                case "desc", "-1": name = before; value = .number("-1")
                case let kind where kinds.contains(kind): name = before; value = .string(kind)
                default: break
                }
            }
            guard !keys.contains(where: { $0.name == name }) else { throw ConnectionFailure("The index \"\(index.name)\" has the field \"\(name)\" twice.") }
            keys.append(JSONField(name, value))
        }
        var options = [JSONField("name", .string(index.name))]
        if index.isUnique { options.append(JSONField("unique", .bool(true))) }
        return "\(MongoText.reference(table)).createIndex(\(JSONValue.object(keys).text), \(JSONValue.object(options + old).text))"
    }

    private static func checkField(_ name: String) throws {
        if name.isEmpty { throw ConnectionFailure("A field needs a name.") }
        if name == "_id" { throw ConnectionFailure("Every document has its _id already.") }
        if name.contains(".") || name.hasPrefix("$") { throw ConnectionFailure("\"\(name)\" cannot be the name of a field here: no dots, and no $ in front.") }
    }

    private static func has(_ name: String, _ exists: Bool) -> String {
        JSONValue.object([JSONField(name, .object(["$exists": .bool(exists)]))]).text
    }

    /// A default is a value of the field's type; quotes around a text are not part of it.
    private static func value(ofDefault text: String?, type: String, field: String) throws -> JSONValue {
        guard var text, !text.isEmpty, text.uppercased() != "NULL" else { return .null }
        if text.count > 1, let quote = text.first, quote == "'" || quote == "\"", text.last == quote { text = String(text.dropFirst().dropLast()) }
        let kind: MongoKind = switch type.lowercased() {
        case "objectid": .objectId
        case "date": .date
        case "decimal128": .decimal
        case "long": .long
        case "number": .number
        case "boolean": .bool
        case "object", "array": .document
        default: .string
        }
        return try MongoText.value(text, as: kind, field: field)
    }

    static func statements(for edits: [StructureEdit], table: String, specs: [String: JSONValue]) throws -> [String] {
        let here = MongoText.reference(table)
        var out: [String] = []
        for edit in edits {
            switch edit {
            case .createTable(_, let indexes, _, _):
                try checkCollection(table)
                out.append("db.createCollection(\(quoted(table)))")
                out += try indexes.map { try createIndex($0, on: table) }
            case .addColumn(let field):
                try checkField(field.name)
                let value = try value(ofDefault: field.defaultValue, type: field.dataType, field: field.name)
                out.append("\(here).updateMany(\(has(field.name, false)), \(JSONValue.object(["$set": .object([JSONField(field.name, value)])]).text))")
            case .changeColumn(let old, let new):
                guard old.name != new.name else { throw ConnectionFailure("Only the name of the field \"\(old.name)\" can be changed here. Change its values in the Data view or with a statement.") }
                if old.name == "_id" { throw ConnectionFailure("The field _id cannot be renamed.") }
                try checkField(new.name)
                out.append("\(here).updateMany(\(has(old.name, true)), \(JSONValue.object(["$rename": .object([JSONField(old.name, .string(new.name))])]).text))")
            case .dropColumn(let name):
                if name == "_id" { throw ConnectionFailure("The field _id cannot be deleted.") }
                out.append("\(here).updateMany(\(has(name, true)), \(JSONValue.object(["$unset": .object([JSONField(name, .string(""))])]).text))")
            case .addIndex(let index):
                out.append(try createIndex(index, on: table))
            case .changeIndex(let old, let new):
                out.append("\(here).dropIndex(\(quoted(old.name)))")
                out.append(try createIndex(new, on: table, keeping: kept(specs[old.name], sameColumns: old.columns == new.columns)))
            case .dropIndex(let name):
                out.append("\(here).dropIndex(\(quoted(name)))")
            case .renameTable(let name):
                try checkCollection(name)
                out.append("\(here).renameCollection(\(quoted(name)))")
            case .moveColumn, .addForeignKey, .dropForeignKey, .addCheck, .changeCheck, .dropCheck, .createSequence, .changePrimaryKey:
                throw ConnectionFailure("A collection has no foreign keys, checks or keys of its own.")
            }
        }
        return out
    }

    static func checkCollection(_ name: String) throws {
        if name.isEmpty { throw ConnectionFailure("The collection needs a name.") }
        if name.contains("$") || name.hasPrefix(".") || name.hasSuffix(".") || name.hasPrefix("system.") {
            throw ConnectionFailure("\"\(name)\" cannot be the name of a collection: no $, no dot at an end, and not system. in front.")
        }
    }

    /// Sends a shell statement of this file.
    private func send(_ statement: String) async throws {
        guard case .command(let json, let admin) = try MongoText.request(statement, database: link.databaseName, rowLimit: nil) else { return }
        let reply = try JSONValue(parsing: try await link.command(json, admin: admin))
        if let refusal = MongoText.refusal(in: reply, needsMatch: false) { throw ConnectionFailure(refusal) }
    }

    /// Sends them one after the other. Nothing can be taken back, so a failure says how many were made.
    private func send(_ statements: [String], undoing: [Int: String] = [:]) async throws {
        for (index, statement) in statements.enumerated() {
            do {
                try await send(statement)
            } catch {
                var note = index == 0 ? "" : " \(index) of the \(statements.count) changes were made before this one; reload to see them."
                // The old index is gone and the new one was refused: the old one comes back.
                if let undo = undoing[index], (try? await send(undo)) != nil { note += " The old index is back." }
                throw ConnectionFailure(error.localizedDescription + note)
            }
        }
    }
}

extension MongoStructure: StructureEditing {
    public func definition(table: String, schema: String?) async throws -> TableDefinition {
        let texts = try await link.find(collection: table, filter: nil, projection: nil, sort: nil, skip: 0, limit: Self.sampleSize)
        let fields = Self.fields(of: try texts.map { try JSONValue(parsing: $0) })
        return TableDefinition(columns: fields, indexes: try await readSpecs(table).map(Self.index))
    }

    public func previewStructure(table: String, schema: String?, edits: [StructureEdit]) throws -> [String] {
        try Self.statements(for: edits, table: table, specs: lock.withLock { specs[table] ?? [:] })
    }

    public func applyStructure(table: String, schema: String?, edits: [StructureEdit]) async throws {
        let known = lock.withLock { specs[table] ?? [:] }
        let all = try Self.statements(for: edits, table: table, specs: known)
        var undoing: [Int: String] = [:]
        var position = 0
        for edit in edits {
            if case .changeIndex(let old, _) = edit {
                undoing[position + 1] = try? Self.createIndex(old, on: table, keeping: Self.kept(known[old.name], sameColumns: true))
            }
            position += (try Self.statements(for: [edit], table: table, specs: known)).count
        }
        defer { changed(table) }
        try await send(all, undoing: undoing)
    }

    public var dataTypes: [String] { ["String", "Number", "Long", "Decimal128", "Boolean", "Date", "ObjectId", "Object", "Array"] }
    public var hasColumnComments: Bool { false }
    public var changesForeignKeys: Bool { false }
    public var changesChecks: Bool { false }
    public var defaultChoices: [String] { [] }
    public var columnsAreFields: Bool { true }
}

extension MongoStructure: ItemManaging {
    private static func statements(for operation: ItemOperationRequest) throws -> [String] {
        let here = MongoText.reference(operation.item.name)
        switch operation.action {
        case .delete: return ["\(here).drop()"]
        case .truncate: return ["\(here).deleteMany({})"]
        case .resetCounter: throw ConnectionFailure("A collection has no counter.")
        case .clone(let name, let withRows):
            try checkCollection(name)
            return [withRows ? "\(here).aggregate([{\"$match\": {}}, {\"$out\": \(quoted(name))}])" : "db.createCollection(\(quoted(name)))"]
        }
    }

    public func previewItemOperations(_ operations: [ItemOperationRequest]) throws -> [String] {
        try operations.flatMap(Self.statements)
    }

    public func applyItemOperations(_ operations: [ItemOperationRequest]) async throws {
        for operation in operations {
            var all = try Self.statements(for: operation)
            if case .clone(let name, _) = operation.action {
                // $out would put the copy in the place of a collection that has the name already.
                guard !(try await link.collectionNames().contains(name)) else { throw ConnectionFailure("There is already a collection \"\(name)\".") }
                for spec in try await readSpecs(operation.item.name) where spec["name"]?.stringValue != "_id_" {
                    all.append(try Self.createIndex(Self.index(spec), on: name, keeping: Self.kept(spec, sameColumns: true)))
                }
            }
            defer { changed(operation.item.name) }
            try await send(all)
        }
    }

    public var itemOptions: ItemOptions { ItemOptions() }
    public func quotedName(of item: SidebarItem) -> String { MongoText.reference(item.name) }
    public func selectStatement(for item: SidebarItem) -> String { "\(MongoText.reference(item.name)).find({}).limit(100)" }
}
