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
public final class ResultRows: TableBrowsing {
    public let columns: [GridColumn]
    public let rows: [[GridValue]]

    public init(columns: [GridColumn], rows: [[GridValue]]) {
        self.columns = columns
        self.rows = rows
    }

    public static let readOnlyReason = "A query result cannot be changed here. Change the rows in their table."

    public func columnInfo(table: String, schema: String?) async throws -> [GridColumnInfo] { [] }

    public func previewEdits(table: String, schema: String?, edits: GridEditSet) throws -> [String] {
        throw ConnectionFailure("INSERT statements are written for the rows of a table. Open the table to copy its rows that way.")
    }

    public func applyEdits(table: String, schema: String?, edits: GridEditSet) async throws {
        throw ConnectionFailure(Self.readOnlyReason)
    }

    public func fetchPage(table: String, schema: String?, filters: [GridFilter], sorts: [GridSort], limit: Int, offset: Int) async throws -> GridPage {
        guard filters.isEmpty else { throw ConnectionFailure("Filters work on tables. Put the condition in the query.") }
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
