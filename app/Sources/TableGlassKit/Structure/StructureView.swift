import AppKit
import SwiftUI

/// The switch between the rows, the columns and the indexes of a table, in the bar under all three.
struct TableModePicker: View {
    @Bindable var grid: TableGridModel

    var body: some View {
        Picker("View", selection: Binding(
            get: { !grid.showsStructure ? 0 : grid.structure?.section == .indexes ? 2 : 1 },
            set: { choice in
                if choice > 0 { grid.structure?.section = choice == 2 ? .indexes : .columns }
                grid.showsStructure = choice > 0
            }
        )) {
            Text("Data").tag(0)
            Text("Structure").tag(1)
            // A view has no indexes of its own.
            if grid.structure?.readOnlyReason == nil { Text("Index").tag(2) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
        .disabled(grid.structure == nil)
        .help("Show the rows (⌃⌘[), the structure (⌃⌘]) or the indexes of the table")
    }
}

/// The structure of a table: its name, its columns and its indexes, all changeable; Commit makes the changes.
struct StructureView: View {
    @Bindable var model: StructureModel
    /// The table's rows, for the Data | Structure switch; a table that is still to be made has none.
    let grid: TableGridModel?
    let style: AppStyle

    private enum Width {
        static let number: CGFloat = 38
        static let name: CGFloat = 140
        static let type: CGFloat = 150
        static let nullable: CGFloat = 76
        static let value: CGFloat = 130
        static let key: CGFloat = 120
        static let foreign: CGFloat = 140
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            Divider()
            content
            Divider()
            bottomBar
        }
        .sheet(isPresented: Binding(get: { model.preview != nil }, set: { if !$0 { model.preview = nil } })) {
            previewSheet
        }
        .sheet(isPresented: $model.showsTriggers) {
            if let triggers = model.triggers {
                TriggersView(model: triggers, style: style) { model.showsTriggers = false }
            }
        }
        .task(id: ObjectIdentifier(model)) {
            if model.isFirstLoad { await model.load() }
            await model.triggers?.load()
        }
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            Text("Name")
                .foregroundStyle(style.secondary)
            TextField("Table name", text: $model.tableName)
                .textFieldStyle(.roundedBorder)
                .frame(width: 220)
                .disabled(!model.isEditable)
                .uiID("structure.tableName")
            if model.section == .columns {
                // The columns of the primary key, as the reference app shows them next to the name.
                let key = model.primaryKeyText
                Text("Primary")
                    .foregroundStyle(style.secondary)
                Text(key.isEmpty ? "None" : key)
                    .foregroundStyle(key.isEmpty ? style.secondary : style.foreground.color)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.horizontal, 8)
                    .frame(minWidth: 60, maxWidth: 260, minHeight: 20, alignment: .leading)
                    .background(style.foreground.color.opacity(0.06), in: RoundedRectangle(cornerRadius: 5))
                    .help(key.isEmpty ? "This table has no primary key" : "The primary key: \(key)")
                    .uiID("structure.primary", text: key)
            }
            Spacer()
            TextField(model.section == .columns ? "Search for column..." : "Search for index...", text: $model.search)
                .textFieldStyle(.roundedBorder)
                .frame(width: 200)
                .uiID("structure.search")
        }
        .controlSize(.small)
        .padding(.horizontal, 10)
        .frame(height: 34)
    }

    @ViewBuilder private var content: some View {
        if model.isFirstLoad {
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let error = model.error {
            VStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 30, weight: .light))
                    .foregroundStyle(.red)
                Text("The structure of \(model.table) could not be read")
                    .font(.headline)
                Text(error)
                    .font(.callout)
                    .foregroundStyle(style.secondary)
                    .multilineTextAlignment(.center)
                    .textSelection(.enabled)
                    .uiID("structure.failure", text: error)
                Button("Try again") { Task { await model.load() } }
                    .uiID("structure.retry")
            }
            .padding(30)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ZStack(alignment: .bottom) {
                VStack(spacing: 0) {
                    header
                    Divider()
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            switch model.section {
                            case .columns:
                                ForEach(Array(model.visibleColumns.enumerated()), id: \.element.id) { index, row in
                                    ColumnLine(model: model, row: row, index: index, style: style)
                                    Divider().opacity(0.5)
                                }
                            case .indexes:
                                ForEach(Array(model.visibleIndexes.enumerated()), id: \.element.id) { index, row in
                                    IndexLine(model: model, row: row, index: index, style: style)
                                    Divider().opacity(0.5)
                                }
                            }
                        }
                    }
                    .overlay(alignment: .top) { emptyNote }
                }
                if let problem = model.problem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                        .padding(8)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                        .padding(.horizontal, 20)
                        .padding(.bottom, 12)
                        .onTapGesture { model.problem = nil }
                        .help("Click to hide")
                        .uiID("structure.problem", text: problem)
                }
            }
        }
    }

    @ViewBuilder private var emptyNote: some View {
        let searching = !model.search.trimmingCharacters(in: .whitespaces).isEmpty
        let existing: String? = switch model.section {
        case .columns where model.visibleColumns.isEmpty: searching ? "No column has \"\(model.search)\" in its name" : "This table has no columns"
        case .indexes where model.visibleIndexes.isEmpty: searching ? "No index has \"\(model.search)\" in its name" : "This table has no indexes"
        default: nil
        }
        let fresh: String? = switch model.section {
        case .columns where model.columns.isEmpty: "Type the table's name above, add its columns with + Column (⌘I), then commit with ⌘S"
        case .indexes where model.indexes.isEmpty: "No indexes yet. Add one with + Index (⌘I)"
        default: nil
        }
        let text = model.isNew && !searching ? fresh : existing
        if let text {
            Text(text)
                .font(.callout)
                .foregroundStyle(style.secondary)
                .padding(.top, 60)
                .uiID("structure.empty", text: text)
        }
    }

    private var header: some View {
        HStack(spacing: 0) {
            switch model.section {
            case .columns:
                title("#", Width.number)
                title("column_name", Width.name)
                title("data_type", Width.type)
                title("is_nullable", Width.nullable)
                title("column_default", Width.value)
                if model.isNew { title("key", Width.key) } else if model.hasAutoIncrement { title("extra", Width.key) }
                title("foreign_key", Width.foreign)
                if model.hasColumnComments { title("comment", nil) } else { Spacer(minLength: 0) }
            case .indexes:
                title("index_name", Width.name + 60)
                title("index_algorithm", 120)
                title("is_unique", Width.nullable)
                title("column_name", nil)
            }
        }
        .frame(height: 24)
        .background(style.foreground.color.opacity(0.05))
    }

    private func title(_ text: String, _ width: CGFloat?) -> some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .foregroundStyle(style.secondary)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .frame(width: width, alignment: .leading)
            .frame(maxWidth: width == nil ? .infinity : nil, alignment: .leading)
    }

    private var bottomBar: some View {
        HStack(spacing: 10) {
            if let grid {
                TableModePicker(grid: grid)
            } else {
                // A table that is still being made has no rows to show yet.
                Picker("View", selection: $model.section) {
                    Text("Structure").tag(StructureModel.Section.columns)
                    Text("Index").tag(StructureModel.Section.indexes)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            if model.isLoading, !model.isFirstLoad || model.isCommitting {
                ProgressView().controlSize(.small)
            }
            Button { model.add() } label: {
                Label(model.section == .columns ? "Column" : "Index", systemImage: "plus")
            }
            .disabled(!model.isEditable)
            .help(model.readOnlyReason ?? (model.section == .columns ? "Add a column (⌘I)" : "Add an index (⌘I)"))
            .uiID("structure.add")
            if model.section == .columns, let triggers = model.triggers, !model.isFirstLoad, model.error == nil {
                let title = triggers.triggers.isEmpty ? "Triggers" : "Triggers (\(triggers.triggers.count))"
                Button("Triggers") { model.showsTriggers = true }
                    .help("See, add, change and delete the triggers of \(model.table)")
                    .uiID("structure.triggers", text: title)
            }
            if model.hasChanges {
                let count = model.changeCount
                Text(count == 1 ? "1 change · ⌘S commits" : "\(count) changes · ⌘S commits")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .uiID("structure.pending", text: "\(count)")
            }
            Spacer()
            if let reason = model.readOnlyReason {
                Text(reason)
                    .font(.callout)
                    .foregroundStyle(style.secondary)
                    .lineLimit(1)
                    .uiID("structure.readOnly", text: reason)
            }
            let count = model.section == .columns
                ? "\(model.columns.count) \(model.columns.count == 1 ? "column" : "columns")"
                : "\(model.indexes.count) \(model.indexes.count == 1 ? "index" : "indexes")"
            Text(count)
                .font(.callout)
                .foregroundStyle(style.secondary)
                .monospacedDigit()
                .uiID("structure.count", text: count)
        }
        .controlSize(.small)
        .padding(.horizontal, 10)
        .frame(height: 30)
    }

    private var previewSheet: some View {
        let text = (model.preview ?? []).joined(separator: "\n")
        return VStack(alignment: .leading, spacing: 12) {
            Text("Preview of the changes")
                .font(.headline)
            ScrollView {
                Text(text)
                    .font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .uiID("preview.sql", text: text)
            }
            .frame(minHeight: 160)
            .background(style.foreground.color.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
            HStack {
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                }
                .uiID("preview.copy")
                Spacer()
                Button("Close") { model.preview = nil }
                    .keyboardShortcut(.cancelAction)
                    .uiID("preview.close")
                Button("Commit") {
                    model.preview = nil
                    Task { await model.commit() }
                }
                .keyboardShortcut(.defaultAction)
                .uiID("preview.commit")
            }
        }
        .padding(18)
        .frame(width: 620, height: 340)
    }

    /// The colour behind a line that has a change waiting, as in the data grid.
    fileprivate static func tint(_ state: StructureModel.RowState) -> Color {
        switch state {
        case .same: .clear
        case .changed: Color.yellow.opacity(0.22)
        case .new: Color.green.opacity(0.20)
        case .deleted: Color.red.opacity(0.20)
        }
    }

    private struct ColumnLine: View {
        let model: StructureModel
        @Bindable var row: StructureModel.ColumnRow
        let index: Int
        let style: AppStyle

        var body: some View {
            let locked = !model.isEditable || row.isDeleted
            HStack(spacing: 0) {
                Text("\(index + 1)")
                    .font(.caption)
                    .foregroundStyle(style.secondary)
                    .monospacedDigit()
                    .frame(width: Width.number - 16, alignment: .trailing)
                    .padding(.horizontal, 8)
                    .uiID("structure.row.\(index)", text: row.state.rawValue)
                field("Name", $row.name, Width.name, "structure.name.\(index)")
                HStack(spacing: 2) {
                    TextField("Type", text: $row.dataType)
                        .textFieldStyle(.plain)
                        .uiID("structure.type.\(index)")
                    Menu {
                        ForEach(model.dataTypes, id: \.self) { type in
                            Button(type) { row.dataType = type }
                        }
                    } label: {
                        Image(systemName: "chevron.up.chevron.down")
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("Choose a data type")
                    .accessibilityLabel("Data types")
                    .uiID("structure.typeMenu.\(index)")
                }
                .padding(.horizontal, 8)
                .frame(width: Width.type, alignment: .leading)
                Menu {
                    Button("YES") { row.isNullable = true }
                    Button("NO") { row.isNullable = false }
                } label: {
                    Text(row.isNullable ? "YES" : "NO")
                        .foregroundStyle(style.foreground.color)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                // The primary key is never NULL.
                .disabled(row.isPrimaryKey)
                .help("Whether the column may be empty (NULL)")
                .accessibilityLabel("Nullable")
                .uiID("structure.null.\(index)", text: row.isNullable ? "YES" : "NO")
                .padding(.horizontal, 8)
                .frame(width: Width.nullable, alignment: .leading)
                field("No default", $row.defaultText, Width.value, "structure.default.\(index)")
                if model.isNew {
                    // While the table is being made, the key is chosen here.
                    Menu {
                        Toggle("Primary key", isOn: $row.isPrimaryKey)
                        if model.hasAutoIncrement {
                            Toggle("Auto increment", isOn: $row.isAutoIncrement)
                        }
                    } label: {
                        Text(keyText.isEmpty ? "None" : keyText)
                            .font(.callout)
                            .foregroundStyle(keyText.isEmpty ? style.secondary : style.foreground.color)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("Primary key of the new table")
                    .accessibilityLabel("Key")
                    .uiID("structure.key.\(index)", text: keyText)
                    .padding(.horizontal, 8)
                    .frame(width: Width.key, alignment: .leading)
                } else if model.hasAutoIncrement {
                    // "auto_increment", "on update CURRENT_TIMESTAMP": what the server says besides the type.
                    Text(extraText)
                        .font(.callout)
                        .foregroundStyle(style.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(extraText)
                        .padding(.horizontal, 8)
                        .frame(width: Width.key, alignment: .leading)
                        .uiID("structure.key.\(index)", text: extraText)
                }
                foreignKeyCell
                if model.hasColumnComments {
                    field("", $row.comment, nil, "structure.comment.\(index)")
                } else {
                    Spacer(minLength: 0)
                }
            }
            .strikethrough(row.isDeleted)
            .disabled(locked)
            .frame(height: 26)
            .background(StructureView.tint(row.state))
            .contentShape(Rectangle())
            .contextMenu {
                Button("New Column") { model.add() }
                    .disabled(!model.isEditable)
                Button("Duplicate") { model.duplicate(row) }
                    .disabled(!model.isEditable)
                Divider()
                if row.isDeleted {
                    Button("Restore") { model.restore(row) }
                } else {
                    Button("Delete") { model.delete(row) }
                        .disabled(!model.isEditable)
                }
                Divider()
                Button("Copy name") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(row.name, forType: .string)
                }
            }
        }

        /// The key this column points with; a click opens its popover.
        private var foreignKeyCell: some View {
            let key = model.foreignKey(of: row)
            let text = model.referenceText(of: row)
            let state = key?.state ?? .same
            return Button {
                model.openForeignKey(for: row)
            } label: {
                Text(text.isEmpty ? "None" : text)
                    .font(.callout)
                    .foregroundStyle(text.isEmpty ? style.secondary : style.foreground.color)
                    .strikethrough(state == .deleted)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(text.isEmpty ? "Add a foreign key from this column" : "Foreign key to \(text)")
            .accessibilityLabel("Foreign key")
            .uiID("structure.fk.\(index)", text: text.isEmpty ? "" : "\(text) \(state.rawValue)")
            .padding(.horizontal, 8)
            .frame(width: Width.foreign, height: 26, alignment: .leading)
            .background(StructureView.tint(state))
            .popover(
                isPresented: Binding(
                    get: { model.keyColumn == row.id },
                    set: { shown in if !shown, model.keyColumn == row.id { model.closeForeignKey() } }
                ),
                arrowEdge: .bottom
            ) {
                ForeignKeyPopover(model: model)
            }
        }

        private var extraText: String {
            if let extra = row.original?.extra, !extra.isEmpty { return extra }
            return row.isAutoIncrement ? "auto_increment" : ""
        }

        private var keyText: String {
            var parts: [String] = []
            if row.isPrimaryKey { parts.append("PRIMARY") }
            if row.isAutoIncrement { parts.append("auto") }
            return parts.joined(separator: " · ")
        }

        private func field(_ prompt: String, _ text: Binding<String>, _ width: CGFloat?, _ id: String) -> some View {
            TextField(prompt, text: text)
                .textFieldStyle(.plain)
                .padding(.horizontal, 8)
                .frame(width: width, alignment: .leading)
                .frame(maxWidth: width == nil ? .infinity : nil, alignment: .leading)
                .uiID(id)
        }
    }

    private struct IndexLine: View {
        let model: StructureModel
        @Bindable var row: StructureModel.IndexRow
        let index: Int
        let style: AppStyle

        var body: some View {
            let locked = !model.isEditable || row.isDeleted || row.isPrimary
            HStack(spacing: 0) {
                TextField("Name", text: $row.name)
                    .textFieldStyle(.plain)
                    .padding(.horizontal, 8)
                    .frame(width: Width.name + 60, alignment: .leading)
                    .uiID("index.name.\(index)")
                Text((row.original?.method ?? "").uppercased())
                    .font(.callout)
                    .foregroundStyle(style.secondary)
                    .padding(.horizontal, 8)
                    .frame(width: 120, height: 26, alignment: .leading)
                    .contentShape(Rectangle())
                    .uiID("index.row.\(index)", text: row.state.rawValue)
                Menu {
                    Button("TRUE") { row.isUnique = true }
                    Button("FALSE") { row.isUnique = false }
                } label: {
                    Text(row.isUnique ? "TRUE" : "FALSE")
                        .foregroundStyle(style.foreground.color)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Whether the index allows each value once only")
                .accessibilityLabel("Unique")
                .uiID("index.unique.\(index)", text: row.isUnique ? "YES" : "NO")
                .padding(.horizontal, 8)
                .frame(width: Width.nullable, alignment: .leading)
                TextField("Columns, with commas between them", text: $row.columnsText)
                    .textFieldStyle(.plain)
                    .padding(.horizontal, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .uiID("index.columns.\(index)")
            }
            .strikethrough(row.isDeleted)
            .disabled(locked)
            .help(row.isPrimary ? "The index of the primary key is changed with the key" : "")
            .frame(height: 26)
            .background(StructureView.tint(row.state))
            .contentShape(Rectangle())
            .contextMenu {
                Button("New Index") { model.add() }
                    .disabled(!model.isEditable)
                Button("Duplicate") { model.duplicate(row) }
                    .disabled(!model.isEditable || row.isPrimary)
                Divider()
                if row.isDeleted {
                    Button("Restore") { model.restore(row) }
                } else {
                    Button("Delete") { model.delete(row) }
                        .disabled(!model.isEditable || row.isPrimary)
                }
                Divider()
                Button("Copy name") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(row.name, forType: .string)
                }
            }
        }
    }
}
