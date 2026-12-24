import SwiftUI

/// A foreign key as the structure view shows and changes it.
public struct StructureForeignKey: Equatable, Sendable {
    /// Empty for a key the database names itself.
    public var name: String
    public var columns: [String]
    /// `nil` for the schema of the table itself.
    public var referencedSchema: String?
    public var referencedTable: String
    public var referencedColumns: [String]
    /// "NO ACTION", "RESTRICT", "CASCADE", "SET NULL" or "SET DEFAULT".
    public var onUpdate: String
    public var onDelete: String

    public init(
        name: String = "", columns: [String], referencedSchema: String? = nil, referencedTable: String, referencedColumns: [String],
        onUpdate: String = "NO ACTION", onDelete: String = "NO ACTION"
    ) {
        self.name = name
        self.columns = columns
        self.referencedSchema = referencedSchema
        self.referencedTable = referencedTable
        self.referencedColumns = referencedColumns
        self.onUpdate = onUpdate
        self.onDelete = onDelete
    }
}

/// The fields of the foreign key popover while it is open.
public struct ForeignKeyDraft: Equatable, Sendable {
    public var name = ""
    /// This table's columns, with commas between them.
    public var columnsText = ""
    public var referencedTable = ""
    public var referencedColumnsText = ""
    public var onUpdate = "NO ACTION"
    public var onDelete = "NO ACTION"

    public init() {}

    static func names(_ text: String) -> [String] {
        text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
}

extension StructureModel {
    /// A foreign key line. `original` is the key as it is in the database; `nil` for a new one.
    @MainActor
    @Observable
    public final class ForeignKeyRow: Identifiable {
        public let id = UUID()
        public let original: StructureForeignKey?
        public var value: StructureForeignKey { didSet { owner?.keysChanged() } }
        public var isDeleted = false { didSet { owner?.keysChanged() } }
        @ObservationIgnored weak var owner: StructureModel?

        init(original: StructureForeignKey?, value: StructureForeignKey) {
            self.original = original
            self.value = value
        }

        public var state: RowState {
            guard let original else { return .new }
            if isDeleted { return .deleted }
            return value == original ? .same : .changed
        }
    }

    /// The key a column takes part in: the one that is not marked for deletion first.
    public func foreignKey(of column: ColumnRow) -> ForeignKeyRow? {
        let names = [column.name.trimmingCharacters(in: .whitespaces), column.original?.name ?? ""].filter { !$0.isEmpty }
        let mine = foreignKeys.filter { key in key.value.columns.contains { names.contains($0) } }
        return mine.first { !$0.isDeleted } ?? mine.first
    }

    /// What the foreign key cell of a column says: "customers(id)".
    public func referenceText(of column: ColumnRow) -> String {
        guard let key = foreignKey(of: column)?.value else { return "" }
        let names = [column.name.trimmingCharacters(in: .whitespaces), column.original?.name ?? ""]
        let position = key.columns.firstIndex { names.contains($0) } ?? 0
        let target = position < key.referencedColumns.count ? key.referencedColumns[position] : key.referencedColumns.joined(separator: ", ")
        // With the schema where the server has schemas ("public.customers(id)"), as the reference app writes it.
        // MySQL and MariaDB (the engines with auto increment) name the database there, which the reference app leaves out.
        let schema = self.schema == nil || hasAutoIncrement ? "" : key.referencedSchema.map { $0.isEmpty ? "" : $0 + "." } ?? ""
        return "\(schema)\(key.referencedTable)(\(target))"
    }

    /// Whether the keys of this table can be changed: always while it is being made; not on a SQLite table that exists.
    public var canChangeForeignKeys: Bool { isNew || backendChangesForeignKeys }

    /// Opens the popover of a column: its key, or a new one from this column.
    public func openForeignKey(for column: ColumnRow) {
        guard !isFirstLoad, error == nil else { return }
        keyProblem = nil
        referencedColumnChoices = []
        var draft = ForeignKeyDraft()
        if let key = foreignKey(of: column) {
            keyRow = key.id
            draft.name = key.value.name
            draft.columnsText = key.value.columns.joined(separator: ", ")
            draft.referencedTable = key.value.referencedTable
            draft.referencedColumnsText = key.value.referencedColumns.joined(separator: ", ")
            draft.onUpdate = key.value.onUpdate
            draft.onDelete = key.value.onDelete
        } else {
            keyRow = nil
            let name = column.name.trimmingCharacters(in: .whitespaces)
            let owner = tableName.trimmingCharacters(in: .whitespaces)
            draft.name = owner.isEmpty || name.isEmpty ? "" : "\(owner)_\(name)_fkey"
            draft.columnsText = name
        }
        keyDraft = draft
        keyColumn = column.id
        if !draft.referencedTable.isEmpty {
            Task { await loadReferencedColumns(fill: false) }
        }
    }

    public func closeForeignKey() {
        keyColumn = nil
        keyRow = nil
        keyProblem = nil
    }

    /// The key the open popover shows; `nil` while it makes a new one.
    public var openedForeignKey: ForeignKeyRow? { foreignKeys.first { $0.id == keyRow } }

    /// The tables a key can point at.
    public var referencedTableChoices: [String] { tableNames?() ?? [] }

    public func chooseReferencedTable(_ name: String) async {
        keyDraft.referencedTable = name
        keyProblem = nil
        await loadReferencedColumns(fill: true)
    }

    /// Reads the columns of the table the key points at; `fill` puts its primary key into the field.
    private func loadReferencedColumns(fill: Bool) async {
        let wanted = keyDraft.referencedTable.trimmingCharacters(in: .whitespaces)
        guard !wanted.isEmpty else { return }
        let own = wanted == table && !isNew
        let definition: TableDefinition? = own
            ? TableDefinition(columns: columns.map(\.current), indexes: [])
            : try? await structureBackend.definition(table: wanted, schema: openedForeignKey?.value.referencedSchema ?? schema)
        guard keyColumn != nil, keyDraft.referencedTable.trimmingCharacters(in: .whitespaces) == wanted else { return }
        referencedColumnChoices = definition?.columns.map(\.name) ?? []
        if fill, let definition {
            let key = definition.columns.filter(\.isPrimaryKey).map(\.name)
            if !key.isEmpty { keyDraft.referencedColumnsText = key.joined(separator: ", ") }
        }
    }

    /// A column picked from the list: it is the only one for a one-column key, else it is added to the end.
    public func chooseReferencedColumn(_ name: String) {
        var names = ForeignKeyDraft.names(keyDraft.referencedColumnsText)
        if ForeignKeyDraft.names(keyDraft.columnsText).count <= 1 {
            names = [name]
        } else if !names.contains(name) {
            names.append(name)
        }
        keyDraft.referencedColumnsText = names.joined(separator: ", ")
    }

    /// "OK": the fields become the key, which then waits for Commit.
    public func acceptForeignKey() {
        guard isEditable, canChangeForeignKeys else { return closeForeignKey() }
        let mine = ForeignKeyDraft.names(keyDraft.columnsText)
        let theirs = ForeignKeyDraft.names(keyDraft.referencedColumnsText)
        let known = columns.filter { !$0.isDeleted }.map { $0.name.trimmingCharacters(in: .whitespaces) }
        let target = keyDraft.referencedTable.trimmingCharacters(in: .whitespaces)
        if mine.isEmpty {
            keyProblem = "Name at least one column of this table."
        } else if let unknown = mine.first(where: { !known.contains($0) }) {
            keyProblem = "This table has no column \"\(unknown)\"."
        } else if target.isEmpty {
            keyProblem = "Choose the table the key points at."
        } else if theirs.isEmpty {
            keyProblem = "Name the column of \(target) the key points at."
        } else if theirs.count != mine.count {
            keyProblem = "\(mine.count) of this table's columns cannot point at \(theirs.count) of \(target). Name the same number on both sides."
        } else {
            var value = openedForeignKey?.value ?? StructureForeignKey(columns: [], referencedTable: "", referencedColumns: [])
            if value.referencedTable != target { value.referencedSchema = nil }
            value.name = keyDraft.name.trimmingCharacters(in: .whitespaces)
            value.columns = mine
            value.referencedTable = target
            value.referencedColumns = theirs
            value.onUpdate = keyDraft.onUpdate
            value.onDelete = keyDraft.onDelete
            if let row = openedForeignKey {
                row.isDeleted = false
                row.value = value
            } else {
                let row = ForeignKeyRow(original: nil, value: value)
                row.owner = self
                foreignKeys.append(row)
            }
            problem = nil
            closeForeignKey()
            keysChanged()
        }
    }

    /// "Delete": a new key goes away at once; a key of the database is marked and dropped by Commit.
    public func deleteForeignKey() {
        guard isEditable, canChangeForeignKeys, let row = openedForeignKey else { return closeForeignKey() }
        if row.original == nil {
            foreignKeys.removeAll { $0.id == row.id }
        } else {
            row.isDeleted = true
        }
        closeForeignKey()
        keysChanged()
    }

    public func restoreForeignKey() {
        openedForeignKey?.isDeleted = false
        closeForeignKey()
    }
}

/// The popover under the foreign key cell of a column.
struct ForeignKeyPopover: View {
    @Bindable var model: StructureModel

    var body: some View {
        let locked = !model.isEditable || !model.canChangeForeignKeys
        let existing = model.openedForeignKey
        VStack(alignment: .leading, spacing: 12) {
            Text(existing == nil ? "New foreign key" : "Foreign key")
                .font(.headline)
                .uiID("fk.title", text: existing == nil ? "New foreign key" : "Foreign key")
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 8) {
                GridRow {
                    label("Name")
                    TextField(locked ? "No name" : "Named by the database", text: $model.keyDraft.name)
                        .textFieldStyle(.roundedBorder)
                        .uiID("fk.name")
                }
                GridRow {
                    label("Columns")
                    TextField("Columns of this table, with commas between them", text: $model.keyDraft.columnsText)
                        .textFieldStyle(.roundedBorder)
                        .uiID("fk.columns")
                }
                GridRow {
                    label("Referenced Table")
                    HStack(spacing: 4) {
                        TextField("Table", text: $model.keyDraft.referencedTable)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit { Task { await model.chooseReferencedTable(model.keyDraft.referencedTable) } }
                            .uiID("fk.table")
                        Menu {
                            ForEach(model.referencedTableChoices, id: \.self) { name in
                                Button(name) { Task { await model.chooseReferencedTable(name) } }
                            }
                        } label: {
                            Image(systemName: "chevron.up.chevron.down")
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .help("Choose a table")
                        .accessibilityLabel("Tables")
                        .uiID("fk.tableMenu")
                    }
                }
                GridRow {
                    label("Referenced Columns")
                    HStack(spacing: 4) {
                        TextField("Columns of that table", text: $model.keyDraft.referencedColumnsText)
                            .textFieldStyle(.roundedBorder)
                            .uiID("fk.refColumns")
                        Menu {
                            ForEach(model.referencedColumnChoices, id: \.self) { name in
                                Button(name) { model.chooseReferencedColumn(name) }
                            }
                        } label: {
                            Image(systemName: "chevron.up.chevron.down")
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .disabled(model.referencedColumnChoices.isEmpty)
                        .help(model.referencedColumnChoices.isEmpty ? "Choose the table first" : "Choose a column")
                        .accessibilityLabel("Columns of the referenced table")
                        .uiID("fk.refMenu")
                    }
                }
                GridRow {
                    label("On Update")
                    actions($model.keyDraft.onUpdate, "fk.onUpdate")
                }
                GridRow {
                    label("On Delete")
                    actions($model.keyDraft.onDelete, "fk.onDelete")
                }
            }
            .disabled(locked)
            if !model.canChangeForeignKeys {
                note("SQLite cannot add or remove a foreign key on a table that exists.", "info.circle", .secondary, "fk.note")
            } else if let reason = model.readOnlyReason {
                note(reason, "info.circle", .secondary, "fk.note")
            }
            if let problem = model.keyProblem {
                note(problem, "exclamationmark.triangle.fill", .red, "fk.problem")
            }
            HStack {
                if let existing, !locked {
                    if existing.isDeleted {
                        Button("Restore") { model.restoreForeignKey() }
                            .uiID("fk.restore")
                    } else {
                        Button("Delete", role: .destructive) { model.deleteForeignKey() }
                            .uiID("fk.delete")
                    }
                }
                Spacer()
                Button("Cancel") { model.closeForeignKey() }
                    .keyboardShortcut(.cancelAction)
                    .uiID("fk.cancel")
                Button("OK") { model.acceptForeignKey() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(locked)
                    .uiID("fk.ok")
            }
        }
        .padding(16)
        .frame(width: 440)
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .font(.callout)
            .gridColumnAlignment(.trailing)
    }

    private func note(_ text: String, _ symbol: String, _ colour: Color, _ id: String) -> some View {
        Label(text, systemImage: symbol)
            .font(.callout)
            .foregroundStyle(colour)
            .fixedSize(horizontal: false, vertical: true)
            .uiID(id, text: text)
    }

    private func actions(_ selection: Binding<String>, _ id: String) -> some View {
        // A value the database gave that is not in the list is still shown.
        let choices = model.foreignKeyActions.contains(selection.wrappedValue) ? model.foreignKeyActions : model.foreignKeyActions + [selection.wrappedValue]
        return Picker("", selection: selection) {
            ForEach(choices, id: \.self) { Text($0).tag($0) }
        }
        .labelsHidden()
        .fixedSize()
        .uiID(id, text: selection.wrappedValue)
    }
}
