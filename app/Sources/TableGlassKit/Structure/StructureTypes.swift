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

/// A check constraint of a table.
public struct StructureCheck: Equatable, Sendable {
    /// Empty for a new check that the database names itself.
    public var name: String
    /// The condition, without CHECK and the brackets around it.
    public var expression: String
    /// What the server keeps besides the condition: "NOT VALID", "NO INHERIT", "NOT ENFORCED".
    public var options: String

    public init(name: String = "", expression: String, options: String = "") {
        self.name = name
        self.expression = expression
        self.options = options
    }
}

public struct TableDefinition: Equatable, Sendable {
    public var columns: [StructureColumn]
    public var indexes: [StructureIndex]
    public var foreignKeys: [StructureForeignKey]
    public var checks: [StructureCheck]

    public init(columns: [StructureColumn], indexes: [StructureIndex], foreignKeys: [StructureForeignKey] = [], checks: [StructureCheck] = []) {
        self.checks = checks
        self.columns = columns
        self.indexes = indexes
        self.foreignKeys = foreignKeys
    }
}

/// One change to a table that waits for Commit.
public enum StructureEdit: Equatable, Sendable {
    case addColumn(StructureColumn)
    case changeColumn(from: StructureColumn, to: StructureColumn)
    case dropColumn(String)
    /// Puts a column behind another one, or first (MySQL).
    case moveColumn(StructureColumn, after: String?)
    case addIndex(StructureIndex)
    case changeIndex(from: StructureIndex, to: StructureIndex)
    case dropIndex(String)
    case renameTable(String)
    case addForeignKey(StructureForeignKey)
    case dropForeignKey(String)
    case addCheck(StructureCheck)
    case changeCheck(from: StructureCheck, to: StructureCheck)
    case dropCheck(String)
    /// Makes a sequence unless it is there (PostgreSQL).
    case createSequence(String)
    /// Puts the key on these columns; `oldName` is the constraint that goes, `nil` when there is none.
    case changePrimaryKey(oldName: String?, columns: [String])
    /// Makes the table itself, with its key (the columns marked as primary key), its indexes and its foreign keys.
    case createTable(columns: [StructureColumn], indexes: [StructureIndex], foreignKeys: [StructureForeignKey] = [], checks: [StructureCheck] = [])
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
    /// Whether a foreign key can be added to or removed from a table that exists (not on SQLite).
    var changesForeignKeys: Bool { get }
    /// What a foreign key can do on update and on delete.
    var foreignKeyActions: [String] { get }
    /// Whether the checks of a table that exists are listed and can be changed (not on SQLite).
    var changesChecks: Bool { get }
    /// The defaults offered in the menu of a column.
    var defaultChoices: [String] { get }
    /// Whether a default can come from a sequence (PostgreSQL).
    var hasSequences: Bool { get }
    /// Whether the "columns" are the fields found in the documents (MongoDB): they have no type of their own to change.
    var columnsAreFields: Bool { get }
    /// Whether a column of a table that exists can be put in another place (MySQL).
    var movesColumns: Bool { get }
    /// Whether a view can get another name (not on SQLite).
    var renamesViews: Bool { get }
    /// Whether there is a database to make a table in.
    var canCreateTables: Bool { get }
}

extension StructureEditing {
    public var hasAutoIncrement: Bool { false }
    public var changesForeignKeys: Bool { true }
    public var changesChecks: Bool { true }
    public var defaultChoices: [String] { ["CURRENT_TIMESTAMP"] }
    public var hasSequences: Bool { false }
    public var columnsAreFields: Bool { false }
    public var movesColumns: Bool { false }
    public var renamesViews: Bool { false }
    public var canCreateTables: Bool { true }
    public var foreignKeyActions: [String] { ["NO ACTION", "RESTRICT", "CASCADE", "SET NULL", "SET DEFAULT"] }
}
