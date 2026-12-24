import Foundation

/// One cell of the data grid, as it is shown.
public enum GridValue: Equatable, Hashable, Sendable {
    case null
    case text(String)
    case number(String)
    case bool(Bool)
    case binary(Data)
    case json(String)
    /// A date, time or timestamp, as the server wrote it.
    case moment(String)
    /// A field its document does not have. Only a change holds it: Commit takes the field away.
    case absent

    /// What the cell shows. NULL and empty text show a placeholder word.
    public var display: String {
        switch self {
        case .null: "NULL"
        case .absent: "NO FIELD"
        case .text(let text): text.isEmpty ? "EMPTY" : text
        case .number(let text), .json(let text), .moment(let text): text
        case .bool(let value): value ? "TRUE" : "FALSE"
        case .binary(let data):
            data.isEmpty ? "EMPTY" : "0x" + data.prefix(32).map { String(format: "%02X", $0) }.joined() + (data.count > 32 ? "…" : "")
        }
    }

    /// True when `display` is a placeholder word and not the value itself.
    public var isPlaceholder: Bool {
        switch self {
        case .null, .absent: true
        case .text(let text): text.isEmpty
        case .binary(let data): data.isEmpty
        default: false
        }
    }

    /// The value as copied text: NULL is the word NULL, empty text is empty.
    public var copyText: String {
        switch self {
        case .null: "NULL"
        case .absent: ""
        case .text(let text): text
        case .binary(let data): data.isEmpty ? "" : "0x" + data.map { String(format: "%02X", $0) }.joined()
        default: display
        }
    }
}

public struct GridColumn: Equatable, Sendable {
    public let name: String
    public let typeName: String

    public init(name: String, typeName: String) {
        self.name = name
        self.typeName = typeName
    }
}

public struct GridPage: Equatable, Sendable {
    public var columns: [GridColumn]
    public var rows: [[GridValue]]
    /// The rows as documents, from a database that has them.
    public var documents: [JSONValue]

    public init(columns: [GridColumn], rows: [[GridValue]], documents: [JSONValue] = []) {
        self.columns = columns
        self.rows = rows
        self.documents = documents
    }
}

public struct GridSort: Equatable, Sendable {
    public let column: String
    public let descending: Bool

    public init(column: String, descending: Bool) {
        self.column = column
        self.descending = descending
    }
}

/// How a filter line compares its column with its value.
public enum GridFilterOperator: String, CaseIterable, Sendable {
    case equal = "="
    case notEqual = "<>"
    case less = "<"
    case greater = ">"
    case lessOrEqual = "<="
    case greaterOrEqual = ">="
    case inList = "IN"
    case notInList = "NOT IN"
    case isNull = "IS NULL"
    case isNotNull = "IS NOT NULL"
    case between = "BETWEEN"
    case notBetween = "NOT BETWEEN"
    case like = "LIKE"
    case notLike = "NOT LIKE"
    case iLike = "ILIKE"
    case notILike = "NOT ILIKE"
    case contains = "Contains"
    case notContains = "Not contains"
    case hasPrefix = "Has prefix"
    case hasSuffix = "Has suffix"
    case iContains = "Contains (Case insensitive)"
    case notIContains = "Not contains (Case insensitive)"
    case hasIPrefix = "Has prefix (Case insensitive)"
    case hasISuffix = "Has suffix (Case insensitive)"

    /// The operators without regard to case, which only PostgreSQL needs: LIKE is that way elsewhere.
    public static let anyCase: Set<GridFilterOperator> = [.iLike, .notILike, .iContains, .notIContains, .hasIPrefix, .hasISuffix]

    /// How many value fields the line shows.
    public var fieldCount: Int {
        switch self {
        case .isNull, .isNotNull: 0
        case .between, .notBetween: 2
        default: 1
        }
    }
}

/// One condition on the rows of a table. Conditions are joined with AND, or all of them with OR.
public struct GridFilter: Equatable, Sendable {
    public enum Condition: Equatable, Sendable {
        case compare(column: String, GridFilterOperator, values: [String])
        /// A condition written by hand, used as it is.
        case rawSQL(String)
        /// "Any column": the comparison holds for one of the columns (for a negative operator: for none).
        case anyColumn(columns: [String], GridFilterOperator, values: [String])
    }

    public let condition: Condition
    /// Joined to the condition before it with OR instead of AND.
    public let orPrevious: Bool

    public init(_ condition: Condition, orPrevious: Bool = false) {
        self.condition = condition
        self.orPrevious = orPrevious
    }
}

/// What the grid needs to know about a column to edit its cells.
/// The row a foreign key column points at.
public struct GridReference: Equatable, Sendable {
    public let table: String
    public let schema: String?
    public let column: String

    public init(table: String, schema: String?, column: String) {
        self.table = table
        self.schema = schema
        self.column = column
    }
}

public struct GridColumnInfo: Equatable, Sendable {
    public let name: String
    public let isPrimaryKey: Bool
    public let isNullable: Bool
    /// Set when the column alone is a foreign key.
    public let reference: GridReference?
    /// The values an enum column takes; empty for any other column.
    public let choices: [String]

    public init(name: String, isPrimaryKey: Bool, isNullable: Bool, reference: GridReference? = nil, choices: [String] = []) {
        self.choices = choices
        self.name = name
        self.isPrimaryKey = isPrimaryKey
        self.isNullable = isNullable
        self.reference = reference
    }
}

public struct GridCell: Equatable, Sendable {
    public let column: String
    public let value: GridValue

    public init(_ column: String, _ value: GridValue) {
        self.column = column
        self.value = value
    }
}

/// One change to a table that waits for Commit.
public enum GridEdit: Equatable, Sendable {
    /// `key` finds the row; `changes` are its new values.
    case update(key: [GridCell], changes: [GridCell])
    /// A new row. Columns that are left out take their default.
    case insert(values: [GridCell])
    case delete(key: [GridCell])
}

/// The changes of one table. `keyIsPrimary` is false when the table has no primary
/// key and rows are found by all their values.
public struct GridEditSet: Equatable, Sendable {
    public var keyIsPrimary: Bool
    public var edits: [GridEdit]

    public init(keyIsPrimary: Bool, edits: [GridEdit]) {
        self.keyIsPrimary = keyIsPrimary
        self.edits = edits
    }
}

/// A database that can say which queries a page of a table comes from.
public protocol PageQueryPreviewing: Sendable {
    /// The page's query and the count's, as text. Nothing is run.
    func previewPage(table: String, schema: String?, filters: [GridFilter], sorts: [GridSort], limit: Int, offset: Int) throws -> [String]
    /// LIKE tells upper from lower case, so that ILIKE is worth offering.
    var likeMindsCase: Bool { get }
}

extension PageQueryPreviewing {
    public var likeMindsCase: Bool { false }
}

/// A database that has a guess at a table's rows without counting them.
public protocol RowEstimating: Sendable {
    /// `nil` when it has none.
    func estimateRows(table: String, schema: String?) async throws -> Int?
}

/// Reads the rows of tables, a page at a time, and writes changes to them.
public protocol TableBrowsing: Sendable {
    func columnInfo(table: String, schema: String?) async throws -> [GridColumnInfo]
    /// The statements Commit would run, as text.
    func previewEdits(table: String, schema: String?, edits: GridEditSet) throws -> [String]
    /// Runs the changes, all or none.
    func applyEdits(table: String, schema: String?, edits: GridEditSet) async throws
    func fetchPage(table: String, schema: String?, filters: [GridFilter], sorts: [GridSort], limit: Int, offset: Int) async throws -> GridPage
    func countRows(table: String, schema: String?, filters: [GridFilter]) async throws -> Int
}
