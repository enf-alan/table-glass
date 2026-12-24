import Foundation

/// Shows the documents of a collection as rows, one column per top level field.
public final class MongoBrowser: DocumentBrowsing, @unchecked Sendable {
    private let link: MongoCommanding
    private let lock = NSLock()
    /// By collection: the `_id` of each row that was read, by the text its cell shows.
    private var ids: [String: [String: JSONValue]] = [:]
    private var kinds: [String: [String: MongoKind]] = [:]

    public init(link: MongoCommanding) {
        self.link = link
    }

    private func locked<T>(_ work: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return work()
    }

    public var fieldsAreOpen: Bool { true }

    /// The structure changed: fields that were renamed or deleted are not offered any more.
    public func forget(_ table: String) {
        locked {
            ids[table] = nil
            kinds[table] = nil
        }
    }

    public func jsonValue(of cell: GridValue, table: String, column: String) throws -> JSONValue {
        try MongoText.value(cell, as: locked { kinds[table]?[column] } ?? .unknown, field: column)
    }

    public func cell(of value: JSONValue) -> GridValue { MongoText.cell(value) }

    public func columnInfo(table: String, schema: String?) async throws -> [GridColumnInfo] {
        let known = locked { kinds[table] ?? [:] }
        return [GridColumnInfo(name: "_id", isPrimaryKey: true, isNullable: false)]
            + known.keys.filter { $0 != "_id" }.sorted().map { GridColumnInfo(name: $0, isPrimaryKey: false, isNullable: true) }
    }

    public func fetchPage(table: String, schema: String?, filters: [GridFilter], sorts: [GridSort], limit: Int, offset: Int) async throws -> GridPage {
        let known = locked { kinds[table] ?? [:] }
        let texts = try await link.find(
            collection: table, filter: try MongoText.filter(filters, kinds: known), projection: nil,
            sort: MongoText.sort(sorts), skip: offset, limit: limit
        )
        let documents = try texts.map { try JSONValue(parsing: $0) }
        let found = MongoText.kinds(of: documents)
        locked {
            // A kind seen once stays, so an empty page does not forget how to read its fields.
            kinds[table, default: [:]].merge(found) { old, _ in old }
            for document in documents {
                if let id = document["_id"] { ids[table, default: [:]][MongoText.cell(id).copyText] = id }
            }
        }
        let all = locked { kinds[table] ?? [:] }
        var names = MongoText.columns(of: documents)
        if names.isEmpty { names = ["_id"] }
        return GridPage(
            columns: names.map { GridColumn(name: $0, typeName: MongoText.typeName(all[$0] ?? .unknown)) },
            rows: MongoText.rows(of: documents, columns: names), documents: documents
        )
    }

    public func countRows(table: String, schema: String?, filters: [GridFilter]) async throws -> Int {
        let known = locked { kinds[table] ?? [:] }
        return try await link.count(collection: table, filter: try MongoText.filter(filters, kinds: known))
    }

    private func writes(_ table: String, _ edits: GridEditSet) throws -> [MongoWrite] {
        let (rows, known) = locked { (ids[table] ?? [:], kinds[table] ?? [:]) }
        return try MongoText.writes(collection: table, edits: edits, ids: rows, kinds: known)
    }

    public func previewEdits(table: String, schema: String?, edits: GridEditSet) throws -> [String] {
        try writes(table, edits).map(\.shell)
    }

    /// Sends the changes one after the other. A server without transactions cannot take them back,
    /// so a failure says how many were made before it.
    public func applyEdits(table: String, schema: String?, edits: GridEditSet) async throws {
        let all = try writes(table, edits)
        for (index, write) in all.enumerated() {
            let made = index == 0 ? "" : " \(index) of the \(all.count) changes were made before this one; reload to see them."
            do {
                let reply = try JSONValue(parsing: try await link.command(write.command, admin: false))
                if let refusal = MongoText.refusal(in: reply, needsMatch: write.needsMatch) { throw ConnectionFailure(refusal) }
            } catch {
                throw ConnectionFailure(error.localizedDescription + made)
            }
        }
    }
}

/// Runs the statements typed in a query tab: shell style, or a command document.
public struct MongoRunner: QueryRunning {
    let link: MongoCommanding

    public init(link: MongoCommanding) {
        self.link = link
    }

    public var usesBackslashEscapes: Bool { true }
    public var language: QueryLanguage { .mongo }

    public func statementRanges(in text: String) -> [NSRange]? {
        MongoText.statements(in: text)
    }

    public func run(sql: String, maxRows: Int?) async -> QueryOutcome {
        let began = Date()
        do {
            var result: QueryResult
            switch try MongoText.request(sql, database: link.databaseName, rowLimit: maxRows) {
            case .find(let collection, let filter, let projection, let sort, let skip, let limit):
                // One more than the limit, to know that there is more.
                let wanted = [limit, maxRows.map { $0 + 1 }].compactMap { $0 }.min() ?? 0
                let texts = try await link.find(collection: collection, filter: filter, projection: projection, sort: sort, skip: skip, limit: wanted)
                result = MongoText.result(of: try texts.map { try JSONValue(parsing: $0) })
            case .count(let collection, let filter):
                let count = try await link.count(collection: collection, filter: filter)
                result = QueryResult(columns: [GridColumn(name: "count", typeName: "")], rows: [[.number(String(count))]])
            case .command(let json, let admin):
                result = try MongoText.result(ofReply: try await link.command(json, admin: admin))
            case .commands(let all):
                var changed = 0
                for (index, json) in all.enumerated() {
                    do {
                        changed += try MongoText.result(ofReply: try await link.command(json, admin: false)).rowsAffected ?? 0
                    } catch {
                        // The server stops at the first that fails, too.
                        throw ConnectionFailure("Entry \(index + 1) of \(all.count): \(error.localizedDescription)" + (index == 0 ? "" : " The \(index) before it \(index == 1 ? "was" : "were") made."))
                    }
                }
                result = QueryResult(rowsAffected: changed)
            case .output(let text):
                result = QueryResult(columns: [GridColumn(name: "output", typeName: "")], rows: [[.text(text)]])
            case .use(let name):
                return QueryOutcome(results: [QueryResult(columns: [GridColumn(name: "output", typeName: "")], rows: [[.text("switched to db \(name)")]])], opensDatabase: name)
            case .collections:
                result = QueryResult(columns: [GridColumn(name: "collection", typeName: "")], rows: try await link.collectionNames().map { [.text($0)] })
            case .databases:
                result = QueryResult(columns: [GridColumn(name: "database", typeName: "")], rows: try await link.databaseNames().map { [.text($0)] })
            }
            if let maxRows, result.rows.count > maxRows {
                result.rows = Array(result.rows.prefix(maxRows))
                result.truncated = true
            }
            result.elapsedMs = Date().timeIntervalSince(began) * 1000
            return QueryOutcome(results: [result])
        } catch {
            return QueryOutcome(failure: error.localizedDescription, cancelled: error.localizedDescription.lowercased().contains("cancel"))
        }
    }

    public func cancelQuery() async {
        link.cancel()
    }
}
