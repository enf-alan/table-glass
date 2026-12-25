import AppKit
import SwiftUI

/// The switch between the rows, the columns and the indexes of a table, in the bar under all three.
struct TableModePicker: View {
    @Bindable var grid: TableGridModel

    var body: some View {
        Picker("View", selection: Binding(
            get: { grid.shownRows == .json ? 4 : grid.shownRows == .tree ? 5 : grid.showsDefinition ? 3 : !grid.showsStructure ? 0 : grid.structure?.section == .indexes ? 2 : 1 },
            set: { choice in
                grid.documentView?.show(choice == 4 ? .json : choice == 5 ? .tree : .data)
                if choice > 3 { return }
                grid.showsDefinition = choice == 3
                if choice == 3 {
                    grid.showsStructure = false
                    return
                }
                if choice > 0 { grid.structure?.section = choice == 2 ? .indexes : .columns }
                grid.showsStructure = choice > 0
            }
        )) {
            Text("Data").tag(0)
            if grid.documentView != nil {
                Text("Json").tag(4)
                Text("Tree").tag(5)
            }
            if grid.structure != nil || grid.documentView == nil {
                Text("Structure").tag(1)
                // A view has no indexes of its own.
                if grid.structure?.readOnlyReason == nil { Text("Index").tag(2) }
            }
            if grid.viewDefinition != nil { Text("DDL").tag(3) }
        }
        .modifier(ModeStyle())
        .labelsHidden()
        .fixedSize()
        .disabled(grid.structure == nil && grid.documentView == nil)
        .uiID("grid.mode", text: grid.shownRows.rawValue)
        .help("Show the rows (⌃⌘[), the structure (⌃⌘]) or the indexes of the table")
    }
}

/// Segments, or a menu where the pane is narrow.
private struct ModeStyle: ViewModifier {
    @Environment(\.isNarrow) private var isNarrow

    func body(content: Content) -> some View {
        if isNarrow { content.pickerStyle(.menu) } else { content.pickerStyle(.segmented) }
    }
}

/// The structure of a table: its name, its columns and its indexes, all changeable; Commit makes the changes.
struct StructureView: View {
    @Bindable var model: StructureModel
    /// The table's rows, for the Data | Structure switch; a table that is still to be made has none.
    let grid: TableGridModel?
    let style: AppStyle
    @FocusState private var searching: Bool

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
            TextField("\(model.tableWord.capitalized) name", text: $model.tableName)
                .textFieldStyle(.roundedBorder)
                .frame(minWidth: 70, idealWidth: 220, maxWidth: 220)
                .disabled(!model.canRename)
                .uiID("structure.tableName")
            if model.section == .columns, !model.columnsAreFields {
                // The columns of the primary key, as the reference app shows them next to the name.
                let key = model.primaryKeyText
                Text("Primary")
                    .foregroundStyle(style.secondary)
                ItemTokenField(tokens: $model.primaryKeyTokens, names: model.columns.filter { !$0.isDeleted }.map(\.name), identifier: "structure.primary", prompt: "None", isOneLine: true)
                    .frame(minWidth: 60, maxWidth: 240)
                    .frame(height: 22)
                    .disabled(!model.isEditable)
                    .help(key.isEmpty ? "This table has no primary key. Type its columns, each with a comma after it" : "The columns of the primary key; type a comma after each")
                    .uiID("structure.primary", text: key)
            }
            Spacer()
            TextField(model.section == .columns ? "Search for \(model.columnWord)..." : "Search for index...", text: $model.search)
                .textFieldStyle(.roundedBorder)
                .frame(minWidth: 70, idealWidth: 200, maxWidth: 200)
                .focused($searching)
                .onChange(of: model.searchRequest) { if !model.showsChecks { searching = true } }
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
                    .foregroundStyle(style[.failure])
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
                GeometryReader { room in
                // A narrow pane scrolls sideways; the columns keep their widths.
                ScrollView(.horizontal, showsIndicators: room.size.width < neededWidth) {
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
                .frame(width: max(room.size.width, neededWidth), height: room.size.height)
                }
                }
                if let problem = model.problem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(style[.failure])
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

    private var neededWidth: CGFloat {
        switch model.section {
        case .columns:
            Width.number + Width.name + Width.type + Width.nullable + Width.value
                + (model.columnsAreFields ? 140 : Width.foreign + (model.isNew || model.hasAutoIncrement ? Width.key : 0))
                + (model.hasColumnComments ? 120 : 0) + 20
        case .indexes: Width.number + Width.name + 60 + 120 + Width.nullable + 160
        }
    }

    @ViewBuilder private var emptyNote: some View {
        let searching = !model.search.trimmingCharacters(in: .whitespaces).isEmpty
        let existing: String? = switch model.section {
        case .columns where model.visibleColumns.isEmpty: searching ? "No \(model.columnWord) has \"\(model.search)\" in its name" : model.columnsAreFields ? "The collection has no documents, so it has no fields" : "This table has no columns"
        case .indexes where model.visibleIndexes.isEmpty: searching ? "No index has \"\(model.search)\" in its name" : "This \(model.tableWord) has no indexes"
        default: nil
        }
        let fresh: String? = switch model.section {
        case .columns where model.columnsAreFields: "Type the collection's name above, then commit with ⌘S. Its fields come with its documents"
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
                title("\(model.columnWord)_name", Width.name)
                title("data_type", Width.type)
                title("is_nullable", Width.nullable)
                title(model.columnsAreFields ? "value_to_set" : "column_default", Width.value)
                if model.columnsAreFields {
                    title("documents_with_it", nil)
                        .help("How many of the first \(MongoStructure.sampleSize.formatted()) documents have the field")
                } else {
                    if model.isNew { title("key", Width.key) } else if model.hasAutoIncrement { title("extra", Width.key) }
                    title("foreign_key", Width.foreign)
                }
                if model.hasColumnComments { title("comment", nil) } else { Spacer(minLength: 0) }
            case .indexes:
                title("#", Width.number)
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
        ViewThatFits(in: .horizontal) {
            bar
            bar.environment(\.isNarrow, true)
            ScrollView(.horizontal, showsIndicators: false) { bar.environment(\.isNarrow, true) }
        }
        .frame(height: 30)
    }

    private var bar: some View {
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
                Label(model.section == .columns ? model.columnWord.capitalized : "Index", systemImage: "plus")
            }
            .disabled(!model.canAdd)
            .help(model.readOnlyReason ?? (model.section == .columns ? "Add a \(model.columnWord) (⌘I)" : "Add an index (⌘I)"))
            .uiID("structure.add")
            if model.section == .columns, let triggers = model.triggers, !model.isFirstLoad, model.error == nil {
                let title = triggers.triggers.isEmpty ? "Triggers" : "Triggers (\(triggers.triggers.count))"
                Button("Triggers") { model.showsTriggers = true }
                    .help("See, add, change and delete the triggers of \(model.table)")
                    .uiID("structure.triggers", text: title)
            }
            if model.section == .columns, let script = model.script, !model.isFirstLoad, model.error == nil {
                Button("DDL") { script.isShown = true }
                    .help("Show the CREATE statement of \(model.table) and its size")
                    .uiID("structure.ddl")
                    .popover(isPresented: Binding(get: { script.isShown }, set: { script.isShown = $0 }), arrowEdge: .top) {
                        TableScriptPopover(model: script, style: style)
                    }
            }
            if model.section == .indexes, !model.columnsAreFields, model.readOnlyReason == nil, !model.isFirstLoad, model.error == nil {
                Button("Checks") { model.showsChecks = true }
                    .help("See, add, change and delete the check constraints of the table")
                    .uiID("structure.checks", text: model.checks.isEmpty ? "Checks" : "Checks (\(model.checks.count))")
                    .popover(isPresented: $model.showsChecks, arrowEdge: .top) { ChecksPopover(model: model, style: style) }
            }
            if model.hasChanges {
                let count = model.changeCount
                Text(count == 1 ? "1 change · ⌘S commits" : "\(count) changes · ⌘S commits")
                    .font(.callout)
                    .foregroundStyle(style[.warning])
                    .uiID("structure.pending", text: "\(count)")
            }
            Spacer()
            if let reason = model.readOnlyReason {
                Text(reason)
                    .font(.callout)
                    .foregroundStyle(style.secondary)
                    .lineLimit(1)
                    .frame(idealWidth: 160, alignment: .leading)
                    .help(reason)
                    .uiID("structure.readOnly", text: reason)
            }
            let count = model.section == .columns
                ? "\(model.columns.count) \(model.columnWord)\(model.columns.count == 1 ? "" : "s")"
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
    static func tint(_ state: StructureModel.RowState, _ style: AppStyle) -> Color {
        switch state {
        case .same: .clear
        case .changed: style[.modifiedCell]
        case .new: style[.insertedRow]
        case .deleted: style[.deletedRow]
        }
    }

    /// The number of a line; a click picks the line, ⌘ adds it and ⇧ picks up to it.
    private struct RowNumber: View {
        let model: StructureModel
        let id: UUID
        let index: Int
        let style: AppStyle

        var body: some View {
            let isPicked = model.pickedRows.contains(id)
            Button {
                // The keyboard leaves the field it was in: Space and the arrow keys now work on the row.
                (NSApp.currentEvent?.window ?? NSApp.keyWindow)?.makeFirstResponder(nil)
                let keys = NSApp.currentEvent?.modifierFlags ?? []
                model.pick(id, adding: keys.contains(.command), extending: keys.contains(.shift))
            } label: {
                Text("\(index + 1)")
                    .font(.caption)
                    .foregroundStyle(isPicked ? Color.white : style.secondary)
                    .monospacedDigit()
                    .frame(width: Width.number - 16, height: 26, alignment: .trailing)
                    .padding(.horizontal, 8)
                    .background(isPicked ? Color.accentColor : .clear)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .simultaneousGesture(DragGesture(minimumDistance: 6, coordinateSpace: .global).onChanged { drag in
                guard model.canMoveColumns else { return }
                model.dragged = StructureModel.Dragged(row: id, to: target(drag))
            }.onEnded { drag in
                guard model.canMoveColumns else { return }
                model.dragged = nil
                model.move(id, to: target(drag))
            })
            .help("Click to pick the row; ⌘ or ⇧ picks several. Space shows its form" + (model.canMoveColumns ? ". Drag to move the column" : ""))
            .accessibilityLabel("Row \(index + 1)")
        }

        /// The line a drag is over; a line is 26 points with 1 between.
        private func target(_ drag: DragGesture.Value) -> Int {
            min(max(index + Int((drag.translation.height / 27).rounded()), 0), model.columns.count - 1)
        }
    }

    /// Copy and paste of whole lines, at the end of a line's menu.
    private struct CopyRowsMenu: View {
        let model: StructureModel
        let id: UUID
        let name: String
        var field: StructureField?

        var body: some View {
            if let field {
                let cell = StructureCell(row: id, field: field)
                Button("Copy Selected Cells") { copy(model.copyText(cellsFor: cell)) }
                Menu("Copy Selected Cells As") {
                    ForEach(GridCopyFormat.allCases.filter { $0 != .insert }, id: \.self) { format in
                        Button(format.rawValue) { copy(model.copyText(cellsFor: cell, as: format)) }
                    }
                }
                Button("Paste to Selected Cells") {
                    model.currentCell = cell
                    model.paste(NSPasteboard.general.string(forType: .string) ?? "", into: cell)
                }
                .disabled(!model.isEditable)
                Divider()
            }
            Button("Copy name") { copy(name) }
            Button("Copy Rows") { copy(model.copyText(rowsFor: id)) }
            Menu("Copy Rows As") {
                ForEach(GridCopyFormat.allCases.filter { $0 != .insert }, id: \.self) { format in
                    Button(format.rawValue) { copy(model.copyText(rowsFor: id, as: format)) }
                }
            }
            Button("Paste") { model.pasteRows(NSPasteboard.general.string(forType: .string) ?? "") }
                .disabled(!model.isEditable)
        }

        private func copy(_ text: String) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
    }

    private struct ColumnLine: View {
        let model: StructureModel
        @Bindable var row: StructureModel.ColumnRow
        let index: Int
        let style: AppStyle
        @FocusState private var typing: StructureField?

        var body: some View {
            let state = model.state(of: row)
            // The type of a field is what its documents hold: it is chosen only for the value of a new field.
            let fixed = model.columnsAreFields && row.original != nil
            HStack(spacing: 0) {
                RowNumber(model: model, id: row.id, index: index, style: style)
                    .uiID("structure.row.\(index)", text: state.rawValue)
                field("Name", $row.name, Width.name, "structure.name.\(index)")
                    .focused($typing, equals: .name)
                    .disabled(fixed && row.isPrimaryKey)
                    .modifier(cell(.name))
                HStack(spacing: 2) {
                    TextField("Type", text: $row.dataType)
                        .textFieldStyle(.plain)
                        .focused($typing, equals: .type)
                        .onKeyPress(keys: [.return]) { press in
                            guard press.modifiers.contains(.option) else { return .ignored }
                            model.typeList = row.id
                            return .handled
                        }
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
                    .opacity(fixed ? 0 : 1)
                    .help("Choose a data type (⌥↩)")
                    .accessibilityLabel("Data types")
                    .uiID("structure.typeMenu.\(index)")
                }
                .disabled(fixed)
                .padding(.horizontal, 8)
                .frame(width: Width.type, alignment: .leading)
                .modifier(cell(.type))
                .popover(
                    isPresented: Binding(
                        get: { model.typeList == row.id },
                        set: { shown in if !shown, model.typeList == row.id { model.typeList = nil } }
                    ),
                    arrowEdge: .bottom
                ) {
                    TypeList(types: model.dataTypes, chosen: row.dataType, state: model.typeSearch) { type in
                        if let type { row.dataType = type }
                        model.typeList = nil
                    }
                }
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
                .disabled(row.isPrimaryKey || model.columnsAreFields)
                .help(model.columnsAreFields ? "YES when some documents do not have the field, or have it as null" : "Whether the column may be empty (NULL)")
                .accessibilityLabel("Nullable")
                .uiID("structure.null.\(index)", text: row.isNullable ? "YES" : "NO")
                .padding(.horizontal, 8)
                .frame(width: Width.nullable, alignment: .leading)
                .modifier(cell(.nullable))
                if fixed {
                    Color.clear.frame(width: Width.value)
                } else {
                    defaultCell.modifier(cell(.value))
                }
                if model.columnsAreFields {
                    Text(row.original?.extra ?? "new")
                        .font(.callout)
                        .foregroundStyle(style.secondary)
                        .monospacedDigit()
                        .padding(.horizontal, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .uiID("structure.seen.\(index)", text: row.original?.extra ?? "new")
                } else if model.isNew {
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
                if !model.columnsAreFields { foreignKeyCell.modifier(cell(.reference)) }
                if model.columnsAreFields {
                    EmptyView()
                } else if model.hasColumnComments {
                    field("", $row.comment, nil, "structure.comment.\(index)")
                        .focused($typing, equals: .comment)
                        .modifier(cell(.comment))
                } else {
                    Spacer(minLength: 0)
                }
            }
            .strikethrough(row.isDeleted)
            .frame(height: 26)
            .background(StructureView.tint(state, style))
            .overlay(alignment: isBelow ? .bottom : .top) {
                // Where a dragged column lands.
                if model.dragged?.to == index, model.dragged?.row != row.id {
                    Rectangle().fill(style.accent.color).frame(height: 2)
                }
            }
            .contentShape(Rectangle())
            .contextMenu { menu(nil) }
            .onChange(of: typing) { _, field in
                if let field { model.currentCell = StructureCell(row: row.id, field: field) }
            }
        }

        private var isBelow: Bool {
            guard let from = model.dragged.flatMap({ dragged in model.columns.firstIndex { $0.id == dragged.row } }) else { return false }
            return from < index
        }

        private var isLocked: Bool { !model.isEditable || row.isDeleted }

        private func cell(_ field: StructureField) -> CellMark<AnyView> {
            CellMark(model: model, cell: StructureCell(row: row.id, field: field), style: style, isLocked: isLocked, menu: AnyView(menu(field)))
        }

        /// The menu of the line, with the commands of one cell in front when it was opened on one.
        @ViewBuilder private func menu(_ field: StructureField?) -> some View {
                Button("New \(model.columnWord.capitalized)") { model.add() }
                    .disabled(!model.canAdd)
                Button("Duplicate") { model.duplicate(rowsFor: row.id) }
                    .disabled(!model.isEditable)
                Divider()
                if row.isDeleted {
                    Button("Restore") { model.restore(row) }
                } else {
                    Button("Delete") { model.delete(rowsFor: row.id) }
                        .disabled(!model.isEditable)
                }
                Divider()
                CopyRowsMenu(model: model, id: row.id, name: row.name, field: field)
        }

        /// The default: typed, picked from the menu, or made in the window behind "Advanced...".
        private var defaultCell: some View {
            HStack(spacing: 2) {
                TextField(model.columnsAreFields ? "NULL" : "No default", text: $row.defaultText)
                    .textFieldStyle(.plain)
                    .focused($typing, equals: .value)
                    .uiID("structure.default.\(index)")
                Menu {
                    Button("No default") { row.defaultText = "" }
                    Button("Empty text") { row.defaultText = "''" }
                    ForEach(model.defaultChoices, id: \.self) { choice in
                        Button(choice) { row.defaultText = choice }
                    }
                    if !model.columnsAreFields {
                        Divider()
                        Button("Advanced...") { model.openDefault(of: row) }
                    }
                } label: {
                    Image(systemName: "chevron.up.chevron.down")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Choose a default")
                .accessibilityLabel("Defaults")
                .uiID("structure.defaultMenu.\(index)")
            }
            .padding(.horizontal, 8)
            .frame(width: Width.value, alignment: .leading)
            .popover(
                isPresented: Binding(
                    get: { model.defaultColumn == row.id },
                    set: { shown in if !shown, model.defaultColumn == row.id { model.defaultColumn = nil } }
                ),
                arrowEdge: .bottom
            ) {
                DefaultPopover(model: model, column: row)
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
            .background(StructureView.tint(state, style))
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
        @FocusState private var typing: StructureField?

        var body: some View {
            HStack(spacing: 0) {
                RowNumber(model: model, id: row.id, index: index, style: style)
                    .uiID("index.number.\(index)")
                TextField("Name", text: $row.name)
                    .textFieldStyle(.plain)
                    .focused($typing, equals: .indexName)
                    .padding(.horizontal, 8)
                    .frame(width: Width.name + 60, alignment: .leading)
                    .uiID("index.name.\(index)")
                    .modifier(cell(.indexName))
                Text((row.original?.method ?? "").uppercased())
                    .font(.callout)
                    .foregroundStyle(style.secondary)
                    .padding(.horizontal, 8)
                    .frame(width: 120, height: 26, alignment: .leading)
                    .contentShape(Rectangle())
                    .uiID("index.row.\(index)", text: row.state.rawValue)
                    .modifier(cell(.method))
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
                .modifier(cell(.unique))
                TextField(model.columnsAreFields ? "Fields, such as email, created DESC, body text" : "Columns, with commas between them", text: $row.columnsText)
                    .textFieldStyle(.plain)
                    .focused($typing, equals: .indexColumns)
                    .padding(.horizontal, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .uiID("index.columns.\(index)")
                    .modifier(cell(.indexColumns))
            }
            .strikethrough(row.isDeleted)
            .help(row.isPrimary ? "The index of the primary key is changed with the key" : "")
            .frame(height: 26)
            .background(StructureView.tint(row.state, style))
            .contentShape(Rectangle())
            .contextMenu { menu(nil) }
            .onChange(of: typing) { _, field in
                if let field { model.currentCell = StructureCell(row: row.id, field: field) }
            }
        }

        private var isLocked: Bool { !model.isEditable || row.isDeleted || row.isPrimary }

        private func cell(_ field: StructureField) -> CellMark<AnyView> {
            CellMark(model: model, cell: StructureCell(row: row.id, field: field), style: style, isLocked: isLocked, menu: AnyView(menu(field)))
        }

        @ViewBuilder private func menu(_ field: StructureField?) -> some View {
                Button("New Index") { model.add() }
                    .disabled(!model.isEditable)
                Button("Duplicate") { model.duplicate(rowsFor: row.id) }
                    .disabled(!model.isEditable || row.isPrimary)
                Divider()
                if row.isDeleted {
                    Button("Restore") { model.restore(row) }
                } else {
                    Button("Delete") { model.delete(rowsFor: row.id) }
                        .disabled(!model.isEditable || row.isPrimary)
                }
                Divider()
                CopyRowsMenu(model: model, id: row.id, name: row.name, field: field)
        }
    }

    /// The frame of the cell used last, and the menu of a cell.
    private struct CellMark<MenuContent: View>: ViewModifier {
        let model: StructureModel
        let cell: StructureCell
        let style: AppStyle
        let isLocked: Bool
        let menu: MenuContent

        func body(content: Content) -> some View {
            content
                .disabled(isLocked)
                .frame(height: 26)
                .overlay { MenuCatcher() }
                .contentShape(Rectangle())
                .overlay {
                    if model.isSelected(cell) {
                        RoundedRectangle(cornerRadius: 3).stroke(style.accent.color, lineWidth: 1.5).allowsHitTesting(false)
                    }
                }
                .simultaneousGesture(TapGesture().onEnded { model.currentCell = cell })
                .contextMenu { menu }
        }
    }
}

/// Lies over a cell and takes only the click for a menu, so that a text field under it does not open its own.
private struct MenuCatcher: NSViewRepresentable {
    final class Catcher: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let event = NSApp.currentEvent else { return nil }
            let opens = event.type == .rightMouseDown || (event.type == .leftMouseDown && event.modifierFlags.contains(.control))
            return opens ? super.hitTest(point) : nil
        }
    }

    func makeNSView(context: Context) -> Catcher { Catcher() }
    func updateNSView(_ view: Catcher, context: Context) {}
}
