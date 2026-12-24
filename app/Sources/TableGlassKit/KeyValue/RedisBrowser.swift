import Foundation

/// Shows the keys of a Redis or Valkey database as rows: key, value, type, ttl.
public final class RedisBrowser: DocumentBrowsing, @unchecked Sendable {
    /// A scan stops after this many keys.
    public static let cap = 100_000

    private let link: RedisCommanding
    private let lock = NSLock()
    private var listings: [String: (keys: [RedisKey], at: Date)] = [:]
    private var known: [String: RedisRow] = [:]

    public init(link: RedisCommanding) {
        self.link = link
    }

    private func locked<T>(_ work: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return work()
    }

    private var running: [String: Task<[RedisKey], Error>] = [:]

    /// Every key the query asks for. Two callers that ask at once share one scan.
    func scan(_ query: RedisKeyQuery) async throws -> [RedisKey] {
        let task = locked { () -> Task<[RedisKey], Error> in
            if let task = running[query.id] { return task }
            let task = Task { try await self.read(query) }
            running[query.id] = task
            return task
        }
        defer { locked { running[query.id] = nil } }
        return try await task.value
    }

    /// Reads the keys from the server step by step.
    private func read(_ query: RedisKeyQuery) async throws -> [RedisKey] {
        var keys: [RedisKey] = []
        var seen = Set<String>()
        var cursor: UInt64 = 0
        repeat {
            let step = try await link.scan(cursor: cursor, pattern: query.pattern, type: query.type)
            for key in step.keys where query.keep(key) && seen.insert(key.name).inserted { keys.append(key) }
            cursor = step.next
        } while cursor != 0 && keys.count < Self.cap
        let found = keys
        locked { listings[query.id] = (found, Date()) }
        return keys
    }

    /// The names of every key, for the sidebar.
    public func allNames() async throws -> [String] {
        try await scan(RedisText.query(table: RedisText.allKeys, filters: [])).map(\.name)
    }

    public var fieldsAreOpen: Bool { false }

    public func jsonValue(of cell: GridValue, table: String, column: String) throws -> JSONValue {
        switch cell {
        case .null, .absent: .null
        case .bool(let flag): .bool(flag)
        case .number(let text): JSONTree.isNumber(text) ? .number(text) : .string(text)
        case .json(let text): try JSONValue(parsing: text)
        case .text, .moment, .binary: .string(cell.copyText)
        }
    }

    public func cell(of value: JSONValue) -> GridValue {
        switch value {
        case .null: .null
        case .bool(let flag): .bool(flag)
        case .number(let text): .number(text)
        case .string(let text): .text(text)
        case .array, .object: .json(value.text)
        }
    }

    public func columnInfo(table: String, schema: String?) async throws -> [GridColumnInfo] {
        [
            GridColumnInfo(name: "key", isPrimaryKey: true, isNullable: false),
            GridColumnInfo(name: "value", isPrimaryKey: false, isNullable: false),
            GridColumnInfo(name: "type", isPrimaryKey: false, isNullable: false),
            GridColumnInfo(name: "ttl", isPrimaryKey: false, isNullable: true),
        ]
    }

    public func fetchPage(table: String, schema: String?, filters: [GridFilter], sorts: [GridSort], limit: Int, offset: Int) async throws -> GridPage {
        let query = try RedisText.query(table: table, filters: filters)
        // The first page reads the keys anew; later pages go on in the same list.
        let cached = offset > 0 ? locked { listings[query.id]?.keys } : nil
        let keys: [RedisKey]
        if let cached { keys = cached } else { keys = try await scan(query) }
        let page = RedisText.sorted(keys, by: sorts).dropFirst(offset).prefix(limit)
        var rows: [[GridValue]] = []
        for key in page {
            var value = GridValue.null
            if let command = RedisText.readCommand(key: key.name, type: key.type) {
                // A key can be gone or of another type by now; its row then shows no value.
                if let answer = try? await link.send(command) { value = RedisText.cell(type: key.type, answer: answer) }
            }
            let row = RedisRow(type: key.type, value: value.copyText, ttl: key.ttl)
            locked { known[key.name] = row }
            rows.append([.text(key.name), value, .text(key.type), .number(String(key.ttl ?? -1))])
        }
        let types = ["key": "string", "value": "", "type": "string", "ttl": "seconds"]
        return GridPage(columns: RedisText.columns.map { GridColumn(name: $0, typeName: types[$0] ?? "") }, rows: rows, documents: try rows.map { row in
            .object(try zip(RedisText.columns, row).map { JSONField($0, try jsonValue(of: $1, table: table, column: $0)) })
        })
    }

    public func countRows(table: String, schema: String?, filters: [GridFilter]) async throws -> Int {
        let query = try RedisText.query(table: table, filters: filters)
        if let listing = locked({ listings[query.id] }), Date().timeIntervalSince(listing.at) < 60 { return listing.keys.count }
        return try await scan(query).count
    }

    public func previewEdits(table: String, schema: String?, edits: GridEditSet) throws -> [String] {
        let rows = locked { known }
        return try RedisText.plan(for: edits, known: rows).commands.map(RedisText.line)
    }

    /// Sends the changes in one transaction: all of them or none.
    public func applyEdits(table: String, schema: String?, edits: GridEditSet) async throws {
        let rows = locked { known }
        let plan = try RedisText.plan(for: edits, known: rows)
        guard !plan.commands.isEmpty else { return }
        for name in plan.mustNotExist {
            if case .int(let count) = try await link.send(["EXISTS", name]), count > 0 {
                throw ConnectionFailure("The key \"\(name)\" already exists.")
            }
        }
        let answers = try await link.transact(plan.commands)
        // RENAMENX answers 0 when another client made the new key in the meantime.
        for (command, answer) in zip(plan.commands, answers) where command.first == "RENAMENX" && answer == .int(0) {
            throw ConnectionFailure("The key \"\(command[2])\" already exists. \"\(command[1])\" was not renamed; the other changes were made.")
        }
        locked { listings = [:] }
    }
}

/// Runs the commands typed in a query tab, one a line.
public struct RedisRunner: QueryRunning {
    let link: RedisCommanding
    /// Sends one typed line; the server's client rules say how it splits into words.
    let sendLine: @Sendable (String) async throws -> RedisValue

    public init(link: RedisCommanding, sendLine: @escaping @Sendable (String) async throws -> RedisValue) {
        self.link = link
        self.sendLine = sendLine
    }

    public var usesBackslashEscapes: Bool { false }
    public var splitsByLine: Bool { true }
    public var language: QueryLanguage { .redis }

    public func run(sql: String, maxRows: Int?) async -> QueryOutcome {
        var outcome = QueryOutcome()
        for line in RedisText.commandLines(in: sql) {
            let began = Date()
            do {
                let answer = try await sendLine(line)
                var (columns, rows) = RedisText.result(of: answer, command: line)
                var truncated = false
                if let maxRows, rows.count > maxRows {
                    rows = Array(rows.prefix(maxRows))
                    truncated = true
                }
                outcome.results.append(QueryResult(columns: columns, rows: rows, truncated: truncated, elapsedMs: Date().timeIntervalSince(began) * 1000))
            } catch {
                outcome.failure = error.localizedDescription
                break
            }
        }
        return outcome
    }

    public func cancelQuery() async {
        link.cancel()
    }
}
