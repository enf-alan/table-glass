import Foundation
import Observation

/// The structure of one table: its columns and indexes, and the changes to them that wait for Commit.
@MainActor
@Observable
public final class StructureModel {
    public enum Section: Hashable, Sendable { case columns, indexes }
    public enum RowState: String, Sendable { case same, changed, new, deleted }

    /// A column line. `original` is the column as it is in the database; `nil` for a new one.
    @MainActor
    @Observable
    public final class ColumnRow: Identifiable {
        public let id = UUID()
        public let original: StructureColumn?
        public var name: String { didSet { owner?.rowChanged() } }
        public var dataType: String { didSet { owner?.rowChanged() } }
        public var isNullable: Bool { didSet { owner?.rowChanged() } }
        /// Empty means no default.
        public var defaultText: String { didSet { owner?.rowChanged() } }
        public var comment: String { didSet { owner?.rowChanged() } }
        public var isDeleted = false { didSet { owner?.rowChanged() } }
        /// Part of the primary key. Set by hand only while the table is being made.
        public var isPrimaryKey: Bool {
            didSet {
                if isPrimaryKey, isNullable { isNullable = false }
                owner?.rowChanged()
            }
        }
        public var isAutoIncrement: Bool { didSet { owner?.rowChanged() } }
        /// A sequence Commit makes first, when the default takes its values from it.
        public internal(set) var newSequence: String?
        @ObservationIgnored weak var owner: StructureModel?

        init(original: StructureColumn?, draft: StructureColumn) {
            self.original = original
            isPrimaryKey = draft.isPrimaryKey
            isAutoIncrement = draft.isAutoIncrement
            name = draft.name
            dataType = draft.dataType
            isNullable = draft.isNullable
            defaultText = draft.defaultValue ?? ""
            comment = draft.comment ?? ""
        }

        /// The column as the line says it now.
        public var current: StructureColumn {
            var column = original ?? StructureColumn(name: "", dataType: "")
            column.name = name.trimmingCharacters(in: .whitespaces)
            column.dataType = dataType.trimmingCharacters(in: .whitespaces)
            column.isNullable = isNullable
            // An untouched default stays exactly as the database gave it (also an empty text).
            column.defaultValue = defaultText == (original?.defaultValue ?? "") ? original?.defaultValue : defaultText.isEmpty ? nil : defaultText
            column.comment = comment.isEmpty ? nil : comment
            column.isPrimaryKey = isPrimaryKey
            column.isAutoIncrement = isAutoIncrement
            return column
        }

        public var state: RowState {
            guard let original else { return .new }
            if isDeleted { return .deleted }
            var before = original
            before.comment = before.comment?.isEmpty == true ? nil : before.comment
            return current == before ? .same : .changed
        }
    }

    @MainActor
    @Observable
    public final class IndexRow: Identifiable {
        public let id = UUID()
        public let original: StructureIndex?
        public var name: String { didSet { owner?.rowChanged() } }
        /// The columns, with commas between them.
        public var columnsText: String { didSet { owner?.rowChanged() } }
        public var isUnique: Bool { didSet { owner?.rowChanged() } }
        public var isDeleted = false { didSet { owner?.rowChanged() } }
        @ObservationIgnored weak var owner: StructureModel?

        init(original: StructureIndex?, draft: StructureIndex) {
            self.original = original
            name = draft.name
            columnsText = draft.columns.joined(separator: ",")
            isUnique = draft.isUnique
        }

        /// The index of the primary key is changed with the key, not here.
        public var isPrimary: Bool { original?.isPrimary == true }

        public var current: StructureIndex {
            var index = original ?? StructureIndex(name: "", columns: [])
            index.name = name.trimmingCharacters(in: .whitespaces)
            index.columns = columnsText.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            index.isUnique = isUnique
            return index
        }

        public var state: RowState {
            guard let original else { return .new }
            if isDeleted { return .deleted }
            return current == original ? .same : .changed
        }
    }

    public private(set) var table: String { didSet { triggers?.table = table } }
    public let schema: String?
    /// Why the structure cannot be changed (a view); `nil` when it can.
    public let readOnlyReason: String?
    @ObservationIgnored private var backend: StructureEditing

    /// Each of the two lists has its own search: changing the list empties the field.
    public var section = Section.columns { didSet { if section != oldValue { search = ""; pickedRows = []; currentCell = nil } } }
    public internal(set) var columns: [ColumnRow] = []
    public internal(set) var indexes: [IndexRow] = []
    public internal(set) var foreignKeys: [ForeignKeyRow] = []
    public internal(set) var checks: [CheckRow] = []
    /// True while the popover with the checks is open (see Checks.swift).
    public var showsChecks = false
    public var checkSearch = ""
    /// The columns of the primary key as typed in the field "Primary"; `nil` while nobody changed them.
    public internal(set) var primaryDraft: String? { didSet { rowChanged() } }
    /// The column whose "Advanced" default window is open, and what is typed in it.
    public internal(set) var defaultColumn: UUID?
    public var defaultDraft = DefaultDraft()
    /// The rows picked by their numbers; Copy, Duplicate and Delete take all of them.
    public internal(set) var pickedRows: Set<UUID> = []
    /// The cell used last: Copy and Paste of cells work on it, in every picked row (see StructureCells.swift).
    public var currentCell: StructureCell?
    /// The columns whose place changes with Commit, and the names in the order the database has them.
    public internal(set) var movedRows: Set<UUID> = []
    @ObservationIgnored var hasMoved = false
    @ObservationIgnored private(set) var loadedNames: [String] = []
    /// The column whose list of types is open.
    public var typeList: UUID? { didSet { if typeList != nil { typeSearch = TypeListState() } } }
    @ObservationIgnored var typeSearch = TypeListState()
    /// A column being dragged, and the line it is over.
    public struct Dragged: Equatable, Sendable { public let row: UUID, to: Int }
    public var dragged: Dragged?
    /// Counts up when ⌘F asks for the search field.
    public private(set) var searchRequest = 0
    public func focusSearch() { searchRequest += 1 }
    /// The column whose foreign key popover is open, and the key it shows (`nil` for a new one).
    public internal(set) var keyColumn: UUID?
    public internal(set) var keyRow: UUID?
    /// Editing a field takes the last complaint away.
    public var keyDraft = ForeignKeyDraft() { didSet { if keyDraft != oldValue { keyProblem = nil } } }
    public var keyProblem: String?
    /// The columns of the table the open key points at.
    public internal(set) var referencedColumnChoices: [String] = []
    /// The tables of the database, for the list in the foreign key popover.
    @ObservationIgnored public var tableNames: (() -> [String])?
    /// The table's name as typed in the field at the top.
    public var tableName: String { didSet { rowChanged() } }
    public var search = ""
    public private(set) var isLoading = false
    public private(set) var isFirstLoad = true
    public private(set) var isCommitting = false
    /// Why the structure could not be read.
    public private(set) var error: String?
    /// Why a change could not be previewed or committed.
    public var problem: String?
    /// The statements Commit would run, while the preview is shown.
    public var preview: [String]?

    /// Told when changes start or stop waiting for Commit.
    @ObservationIgnored public var onPendingChanged: ((Bool) -> Void)?
    /// Told after a commit, with the table's new name when it was renamed.
    @ObservationIgnored public var onCommitted: ((String?) -> Void)?
    /// Asked before changes are sent; `false` keeps them waiting (the connection's safe mode).
    @ObservationIgnored public var confirm: (([String]) async -> Bool)?
    @ObservationIgnored private var wasPending = false
    @ObservationIgnored private var attempt = 0

    /// True while this is a table that does not exist yet: Commit creates it.
    public private(set) var isNew = false

    /// The triggers of the table, where the database has triggers; `nil` for a table that is still to be made.
    public private(set) var triggers: TriggersModel?
    /// The CREATE statement of the table and its size; `nil` for a view and a table that is still to be made.
    public private(set) var script: TableScriptModel?
    /// True while the triggers of the table are shown.
    public var showsTriggers = false

    /// A table that is still to be made, in this schema.
    public convenience init(newTableIn schema: String?, backend: StructureEditing) {
        self.init(table: "", schema: schema, backend: backend)
        isNew = true
        isFirstLoad = false
        triggers = nil
        script = nil
    }

    public init(table: String, schema: String?, backend: StructureEditing, readOnlyReason: String? = nil) {
        self.table = table
        self.schema = schema
        self.backend = backend
        self.readOnlyReason = readOnlyReason
        tableName = table
        if backend is TableScripting, !table.isEmpty, readOnlyReason == nil {
            script = TableScriptModel { [weak self] in
                guard let self, let reader = self.backend as? TableScripting else { throw ConnectionFailure("There is no connection.") }
                return (reader, self.table, self.schema)
            }
        }
        if backend is TriggerEditing, !table.isEmpty {
            let triggers = TriggersModel(table: table, schema: schema) { [weak self] in self?.backend as? TriggerEditing }
            triggers.confirm = { [weak self] statements in
                guard let self, let confirm = self.confirm else { return true }
                // The question is a sheet of the window: the triggers step aside while it is asked.
                self.showsTriggers = false
                let goOn = await confirm(statements)
                self.showsTriggers = true
                return goOn
            }
            self.triggers = triggers
        }
    }

    /// Goes on with another connection to the same database (after a reconnect).
    public func use(_ backend: StructureEditing) { self.backend = backend }

    public var isEditable: Bool { readOnlyReason == nil && !isFirstLoad && error == nil }
    /// The name can be changed on its own where the rest cannot: that of a view.
    public var canRename: Bool { isEditable || (readOnlyReason != nil && backend.renamesViews && !isFirstLoad && error == nil) }
    public var dataTypes: [String] { backend.dataTypes }
    public var hasColumnComments: Bool { backend.hasColumnComments }
    public var hasAutoIncrement: Bool { backend.hasAutoIncrement }
    public var foreignKeyActions: [String] { backend.foreignKeyActions }
    var backendChangesForeignKeys: Bool { backend.changesForeignKeys }
    var structureBackend: StructureEditing { backend }
    /// Whether the checks can be changed: always while the table is being made; not on a SQLite table that exists.
    public var canChangeChecks: Bool { isNew || backend.changesChecks }
    public var defaultChoices: [String] { backend.defaultChoices }
    public var hasSequences: Bool { backend.hasSequences }
    public var columnsAreFields: Bool { backend.columnsAreFields }
    /// What a line of the first list is, and what the whole is, in the words of this database.
    public var columnWord: String { columnsAreFields ? "field" : "column" }
    public var tableWord: String { columnsAreFields ? "collection" : "table" }
    /// A new collection has no documents yet, so it has no fields to add.
    public var canAdd: Bool { isEditable && !(isNew && columnsAreFields && section == .columns) }

    public var visibleColumns: [ColumnRow] {
        let query = search.trimmingCharacters(in: .whitespaces)
        return query.isEmpty ? columns : columns.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }

    public var visibleIndexes: [IndexRow] {
        let query = search.trimmingCharacters(in: .whitespaces)
        return query.isEmpty ? indexes : indexes.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }

    // MARK: Reading

    public func load() async {
        // A table that is not made yet has nothing to read.
        if isNew { return }
        attempt += 1
        let mine = attempt
        isLoading = true
        defer { if mine == attempt { isLoading = false } }
        do {
            let definition = try await backend.definition(table: table, schema: schema)
            guard mine == attempt else { return }
            loadedNames = definition.columns.map(\.name)
            columns = definition.columns.map { row(for: $0, original: $0) }
            indexes = definition.indexes.map { row(for: $0, original: $0) }
            foreignKeys = definition.foreignKeys.map { row(for: $0) }
            checks = definition.checks.map { checkRow($0, original: $0) }
            forgetDrafts()
            closeForeignKey()
            tableName = table
            error = nil
        } catch {
            guard mine == attempt else { return }
            self.error = error.localizedDescription
        }
        isFirstLoad = false
        rowChanged()
    }

    /// Reads the structure again. Changes that wait are kept safe: it asks to commit or discard them first.
    public func reload() async {
        if isNew { return }
        if hasChanges {
            problem = "Commit or discard the changes before reading the structure again."
            return
        }
        problem = nil
        await load()
    }

    func row(for column: StructureColumn, original: StructureColumn?) -> ColumnRow {
        let row = ColumnRow(original: original, draft: column)
        row.owner = self
        return row
    }

    func row(for index: StructureIndex, original: StructureIndex?) -> IndexRow {
        let row = IndexRow(original: original, draft: index)
        row.owner = self
        return row
    }

    private func row(for key: StructureForeignKey) -> ForeignKeyRow {
        let row = ForeignKeyRow(original: key, value: key)
        row.owner = self
        return row
    }

    // MARK: Changing

    func keysChanged() { rowChanged() }

    func rowChanged() {
        let moved = Set(findMoved())
        if moved != movedRows { movedRows = moved }
        let pending = hasChanges
        if pending != wasPending {
            wasPending = pending
            onPendingChanged?(pending)
        }
    }

    public var changeCount: Int {
        if isNew {
            return columns.count + indexes.count + foreignKeys.count + checks.count + (newName.isEmpty ? 0 : 1)
        }
        return columns.filter { $0.state != .same }.count + indexes.filter { $0.state != .same }.count
            + foreignKeys.filter { $0.state != .same }.count + checks.filter { $0.state != .same }.count
            + movedRows.count { id in columns.contains { $0.id == id && $0.state == .same } }
            + (isRenamed ? 1 : 0) + (changesPrimaryKey ? 1 : 0)
    }

    public var hasChanges: Bool { changeCount > 0 }

    private var newName: String { tableName.trimmingCharacters(in: .whitespaces) }

    private var isRenamed: Bool {
        !isNew && !isFirstLoad && tableName.trimmingCharacters(in: .whitespaces) != table
    }

    /// Adds a line to the list on screen: a column or an index.
    public func add() {
        guard canAdd else { return }
        problem = nil
        search = ""
        switch section {
        case .columns:
            columns.append(row(for: StructureColumn(name: freeName("new_\(columnWord)", among: columns.map(\.name)), dataType: dataTypes.first ?? ""), original: nil))
        case .indexes:
            indexes.append(row(for: StructureIndex(name: freeName("\(isNew ? (newName.isEmpty ? "table" : newName) : table)_index", among: indexes.map(\.name)), columns: []), original: nil))
        }
        rowChanged()
    }

    func freeName(_ base: String, among taken: [String]) -> String {
        guard taken.contains(base) else { return base }
        var number = 2
        while taken.contains("\(base)_\(number)") { number += 1 }
        return "\(base)_\(number)"
    }

    public func duplicate(_ row: ColumnRow) {
        guard isEditable else { return }
        var copy = row.current
        copy.name = freeName(copy.name.isEmpty ? "new_column" : copy.name + "_copy", among: columns.map(\.name))
        // The copy is an ordinary column: the key and the counter stay with the first one.
        copy.isPrimaryKey = false
        copy.isAutoIncrement = false
        copy.reference = nil
        let made = self.row(for: copy, original: nil)
        columns.insert(made, at: (columns.firstIndex { $0.id == row.id } ?? columns.count - 1) + 1)
        rowChanged()
    }

    public func duplicate(_ row: IndexRow) {
        guard isEditable, !row.isPrimary else { return }
        var copy = row.current
        copy.name = freeName(copy.name.isEmpty ? "\(table)_index" : copy.name + "_copy", among: indexes.map(\.name))
        let made = self.row(for: copy, original: nil)
        indexes.insert(made, at: (indexes.firstIndex { $0.id == row.id } ?? indexes.count - 1) + 1)
        rowChanged()
    }

    /// A new line goes away at once; a column or index of the database is marked and dropped by Commit.
    public func delete(_ row: ColumnRow) {
        guard isEditable else { return }
        if row.original == nil {
            columns.removeAll { $0.id == row.id }
            rowChanged()
        } else {
            row.isDeleted = true
        }
    }

    public func delete(_ row: IndexRow) {
        guard isEditable else { return }
        if row.isPrimary {
            problem = "The index of the primary key cannot be deleted here."
        } else if row.original == nil {
            indexes.removeAll { $0.id == row.id }
            rowChanged()
        } else {
            row.isDeleted = true
        }
    }

    public func restore(_ row: ColumnRow) { row.isDeleted = false }
    public func restore(_ row: IndexRow) { row.isDeleted = false }

    public func discard() {
        problem = nil
        columns = columns.compactMap(\.original)
            .sorted { (loadedNames.firstIndex(of: $0.name) ?? 0) < (loadedNames.firstIndex(of: $1.name) ?? 0) }
            .map { row(for: $0, original: $0) }
        indexes = indexes.compactMap { $0.original.map { row(for: $0, original: $0) } }
        foreignKeys = foreignKeys.compactMap { $0.original.map { row(for: $0) } }
        checks = checks.compactMap { $0.original.map { checkRow($0, original: $0) } }
        forgetDrafts()
        closeForeignKey()
        tableName = table
        rowChanged()
    }

    /// The changes in the order they are made: foreign keys and indexes that go, columns,
    /// indexes and foreign keys that come, the new name. A changed key goes and comes again.
    public func edits() -> [StructureEdit] {
        if isNew {
            return newSequences + [.createTable(
                columns: columns.map(\.current), indexes: indexes.map(\.current), foreignKeys: foreignKeys.map(\.value), checks: checks.map(\.current)
            )]
        }
        var out: [StructureEdit] = newSequences
        // A check that goes may name a column that goes as well.
        for row in checks where row.state == .deleted {
            out.append(.dropCheck(row.original?.name ?? row.name))
        }
        for row in foreignKeys where row.state == .deleted || row.state == .changed {
            out.append(.dropForeignKey(row.original?.name ?? row.value.name))
        }
        for row in indexes where row.state == .deleted {
            out.append(.dropIndex(row.original?.name ?? row.name))
        }
        for row in columns where row.state == .changed {
            if let original = row.original { out.append(.changeColumn(from: original, to: row.current)) }
        }
        for row in columns where row.state == .new {
            out.append(.addColumn(row.current))
        }
        out += moveEdits
        if changesPrimaryKey {
            out.append(.changePrimaryKey(oldName: primaryIndex?.name, columns: primaryColumns))
        }
        for row in columns where row.state == .deleted {
            out.append(.dropColumn(row.original?.name ?? row.name))
        }
        for row in indexes {
            switch row.state {
            case .changed:
                if let original = row.original { out.append(.changeIndex(from: original, to: row.current)) }
            case .new:
                out.append(.addIndex(row.current))
            case .same, .deleted:
                break
            }
        }
        for row in foreignKeys where row.state == .new || row.state == .changed {
            out.append(.addForeignKey(row.value))
        }
        for row in checks {
            if row.state == .new { out.append(.addCheck(row.current)) }
            if row.state == .changed, let original = row.original { out.append(.changeCheck(from: original, to: row.current)) }
        }
        if isRenamed {
            out.append(.renameTable(tableName.trimmingCharacters(in: .whitespaces)))
        }
        return out
    }

    /// What must be put right before the changes can be written out.
    private var mistake: String? {
        unknownKeyColumn.map { "The table has no column \"\($0)\" for its primary key." }
    }

    public func showPreview() {
        guard hasChanges else { return }
        if let mistake {
            problem = mistake
            return
        }
        do {
            preview = try backend.previewStructure(table: isNew ? newName : table, schema: schema, edits: edits())
            problem = nil
        } catch {
            problem = error.localizedDescription
        }
    }

    public func commit() async {
        guard hasChanges, !isCommitting else { return }
        if let mistake {
            problem = mistake
            return
        }
        let edits = edits()
        let target = isNew ? newName : table
        let statements: [String]
        do {
            // Written out first, so wrong input is named before anything runs.
            statements = try backend.previewStructure(table: target, schema: schema, edits: edits)
        } catch {
            problem = error.localizedDescription
            return
        }
        isCommitting = true
        defer { isCommitting = false }
        if let confirm, !(await confirm(statements)) { return }
        do {
            try await backend.applyStructure(table: target, schema: schema, edits: edits)
        } catch {
            problem = error.localizedDescription
            return
        }
        problem = nil
        let newName = isNew || isRenamed ? newName : nil
        if let newName { table = newName }
        isNew = false
        await load()
        onCommitted?(newName)
    }
}
