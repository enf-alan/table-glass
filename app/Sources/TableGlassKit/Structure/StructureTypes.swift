import Foundation

/// A column as the structure view shows and changes it.
public struct StructureColumn: Equatable, Sendable {
    public var name: String
    public var dataType: String
    public var isNullable: Bool
    /// A number, a text or an expression; `nil` for no default.
    public var defaultValue: String?
    public var comment: String?
    public var isPrimaryKey: Bool
    public var isAutoIncrement: Bool
    /// What else MySQL says about the column ("on update CURRENT_TIMESTAMP").
    public var extra: String?
    /// The column a one-column foreign key points at, as "table(column)".
    public var reference: String?

    public init(
        name: String, dataType: String, isNullable: Bool = true, defaultValue: String? = nil, comment: String? = nil,
        isPrimaryKey: Bool = false, isAutoIncrement: Bool = false, extra: String? = nil, reference: String? = nil
    ) {
        self.name = name
        self.dataType = dataType
        self.isNullable = isNullable
        self.defaultValue = defaultValue
        self.comment = comment
        self.isPrimaryKey = isPrimaryKey
        self.isAutoIncrement = isAutoIncrement
        self.extra = extra
        self.reference = reference
    }
}

public struct StructureIndex: Equatable, Sendable {
    public var name: String
    public var columns: [String]
    public var isUnique: Bool
    public var isPrimary: Bool
    /// "btree", "hash", ...; `nil` when the engine has one kind only.
    public var method: String?

    public init(name: String, columns: [String], isUnique: Bool = false, isPrimary: Bool = false, method: String? = nil) {
        self.name = name
        self.columns = columns
        self.isUnique = isUnique
        self.isPrimary = isPrimary
        self.method = method
    }
}

public struct TableDefinition: Equatable, Sendable {
    public var columns: [StructureColumn]
    public var indexes: [StructureIndex]

    public init(columns: [StructureColumn], indexes: [StructureIndex]) {
        self.columns = columns
        self.indexes = indexes
    }
}

/// One change to a table that waits for Commit.
public enum StructureEdit: Equatable, Sendable {
    case addColumn(StructureColumn)
    case changeColumn(from: StructureColumn, to: StructureColumn)
    case dropColumn(String)
    case addIndex(StructureIndex)
    case changeIndex(from: StructureIndex, to: StructureIndex)
    case dropIndex(String)
    case renameTable(String)
    /// Makes the table itself, with its key (the columns marked as primary key) and its indexes.
    case createTable(columns: [StructureColumn], indexes: [StructureIndex])
}

/// What the structure view needs from a database.
public protocol StructureEditing: Sendable {
    func definition(table: String, schema: String?) async throws -> TableDefinition
    /// The statements Commit would run, as text.
    func previewStructure(table: String, schema: String?, edits: [StructureEdit]) throws -> [String]
    func applyStructure(table: String, schema: String?, edits: [StructureEdit]) async throws
    /// The types offered in the type list of a column.
    var dataTypes: [String] { get }
    /// Whether a column can carry a comment.
    var hasColumnComments: Bool { get }
    /// Whether a column of a new table can be marked "auto increment" (MySQL). Elsewhere the type says it (serial, INTEGER PRIMARY KEY).
    var hasAutoIncrement: Bool { get }
}

extension StructureEditing {
    public var hasAutoIncrement: Bool { false }
}
