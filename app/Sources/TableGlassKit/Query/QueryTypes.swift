import Foundation

/// Rows a statement gave back, or how many rows it changed.
public struct QueryResult: Equatable, Sendable {
    public var columns: [GridColumn]
    public var rows: [[GridValue]]
    public var rowsAffected: Int?
    /// More rows came than the limit; the rest were left out.
    public var truncated: Bool
    public var elapsedMs: Double

    public init(columns: [GridColumn] = [], rows: [[GridValue]] = [], rowsAffected: Int? = nil, truncated: Bool = false, elapsedMs: Double = 0) {
        self.columns = columns
        self.rows = rows
        self.rowsAffected = rowsAffected
        self.truncated = truncated
        self.elapsedMs = elapsedMs
    }
}

public struct QueryOutcome: Equatable, Sendable {
    public var results: [QueryResult]
    /// Why it stopped, when it did.
    public var failure: String?
    public var cancelled: Bool

    /// `use name` of the MongoDB shell: the workspace goes on with this database.
    public var opensDatabase: String?

    public init(results: [QueryResult] = [], failure: String? = nil, cancelled: Bool = false, opensDatabase: String? = nil) {
        self.opensDatabase = opensDatabase
        self.results = results
        self.failure = failure
        self.cancelled = cancelled
    }
}

/// Runs SQL typed by the user.
public protocol QueryRunning: Sendable {
    /// `maxRows`: keep at most this many rows of each statement; `nil` keeps all.
    func run(sql: String, maxRows: Int?) async -> QueryOutcome
    /// Stops the statement that is running. Safe when none is.
    func cancelQuery() async
    /// MySQL's way of writing strings and comments.
    var usesBackslashEscapes: Bool { get }
    /// What to write before a statement to ask for its plan; `nil` when the engine has none.
    var explainPrefix: String? { get }
    /// True when each line is a command of its own (Redis, Valkey) and not SQL ended by a semicolon.
    var splitsByLine: Bool { get }
    /// What the editor's text is written in.
    var language: QueryLanguage { get }
    /// The statements of an editor's text, for an engine with its own rules (MongoDB); `nil` for SQL.
    func statementRanges(in text: String) -> [NSRange]?
}

extension QueryRunning {
    public var explainPrefix: String? { nil }
    public var splitsByLine: Bool { false }
    public var language: QueryLanguage { .sql }
    public func statementRanges(in text: String) -> [NSRange]? { nil }
}

/// The rows of a query result as the grid reads a table: all in memory, ordered here.
/// When they come from one table with its primary key, they can be changed there.
public final class ResultRows: TableBrowsing, @unchecked Sendable {
    /// The table the rows are from.
    struct Target: Sendable {
        var table: String
        var schema: String?
        /// Writes INSERT statements for it, and its changes.
        var writer: TableBrowsing
        /// Its columns, once its rows can be changed.
        var info: [GridColumnInfo] = []
    }

    public let columns: [GridColumn]
    private let lock = NSLock()
    private var kept: [[GridValue]]
    private var place: Target?
    private var failure: String?
    /// Runs the query once more, after its rows were changed.
    var readAgain: (@Sendable () async -> QueryOutcome)?

    public var rows: [[GridValue]] { lock.withLock { kept } }
    var target: Target? {
        get { lock.withLock { place } }
        set { lock.withLock { place = newValue } }
    }

    public init(columns: [GridColumn], rows: [[GridValue]]) {
        self.columns = columns
        kept = rows
    }

    /// The same query gave these rows now.
    func replace(_ rows: [[GridValue]]) { lock.withLock { kept = rows } }

    public static let readOnlyReason = "This result cannot be changed here: only the rows of one table can, when the query reads its primary key too."

    public func columnInfo(table: String, schema: String?) async throws -> [GridColumnInfo] { target?.info ?? [] }

    public func previewEdits(table: String, schema: String?, edits: GridEditSet) throws -> [String] {
        guard let target else {
            throw ConnectionFailure("INSERT statements are written for the rows of a table. Open the table to copy its rows that way.")
        }
        var edits = edits
        if !target.info.isEmpty {
            // What the query works out is no column of the table: an INSERT with it would fail.
            let names = Set(target.info.map(\.name))
            edits.edits = edits.edits.map { edit in
                guard case .insert(let values) = edit else { return edit }
                return .insert(values: values.filter { names.contains($0.column) })
            }
        }
        return try target.writer.previewEdits(table: target.table, schema: target.schema, edits: edits)
    }

    public func applyEdits(table: String, schema: String?, edits: GridEditSet) async throws {
        guard let target, !target.info.isEmpty else { throw ConnectionFailure(Self.readOnlyReason) }
        try await target.writer.applyEdits(table: target.table, schema: target.schema, edits: edits)
        guard let readAgain else { return }
        // The changes are saved now, whatever happens here.
        let outcome = await StatementLog.$isTyped.withValue(false) { await readAgain() }
        lock.withLock {
            if let result = outcome.results.first, outcome.failure == nil, result.columns.map(\.name) == columns.map(\.name) {
                kept = result.rows
            } else {
                failure = "The changes are saved, but the query could not be run again: \(outcome.failure ?? "its columns are others now"). Run it once more to see them."
            }
        }
    }

    public func fetchPage(table: String, schema: String?, filters: [GridFilter], sorts: [GridSort], limit: Int, offset: Int) async throws -> GridPage {
        guard filters.isEmpty else { throw ConnectionFailure("Filters work on tables. Put the condition in the query.") }
        if let failure = lock.withLock({ failure }) { throw ConnectionFailure(failure) }
        var ordered = rows
        if !sorts.isEmpty {
            let keys = sorts.compactMap { sort in columns.firstIndex { $0.name == sort.column }.map { ($0, sort.descending) } }
            ordered.sort { a, b in
                for (index, descending) in keys {
                    let order = Self.compare(a[index], b[index])
                    if order != .orderedSame { return descending ? order == .orderedDescending : order == .orderedAscending }
                }
                return false
            }
        }
        return GridPage(columns: columns, rows: Array(ordered.dropFirst(offset).prefix(limit)))
    }

    public func countRows(table: String, schema: String?, filters: [GridFilter]) async throws -> Int { rows.count }

    /// NULL first, numbers by value, the rest as text the way Finder orders names.
    static func compare(_ a: GridValue, _ b: GridValue) -> ComparisonResult {
        switch (a, b) {
        case (.null, .null): return .orderedSame
        case (.null, _): return .orderedAscending
        case (_, .null): return .orderedDescending
        case (.number(let x), .number(let y)):
            if let dx = Decimal(string: x), let dy = Decimal(string: y) {
                return dx == dy ? .orderedSame : dx < dy ? .orderedAscending : .orderedDescending
            }
            return x.localizedStandardCompare(y)
        default:
            return a.copyText.localizedStandardCompare(b.copyText)
        }
    }
}

/// What a query tab's text is written in: SQL, Redis commands, or MongoDB shell statements.
public enum QueryLanguage: Equatable, Sendable {
    case sql, redis, mongo
}
