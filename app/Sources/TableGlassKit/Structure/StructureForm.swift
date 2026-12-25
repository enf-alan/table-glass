import SwiftUI

/// The right sidebar over the structure of a table: the picked column or index as a form.
/// A change waits for Commit, like one made in the list; with several rows picked it goes to all of them.
struct StructureForm: View {
    @Bindable var model: StructureModel
    let style: AppStyle

    var body: some View {
        let columns = model.formColumns
        let indexes = model.formIndexes
        if columns.isEmpty, indexes.isEmpty {
            Placeholder(
                symbol: "sidebar.right", title: model.section == .columns ? "No \(model.columnWord) selected" : "No index selected",
                text: "Click the number of a row to see it here as a form.", style: style
            )
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    let count = max(columns.count, indexes.count)
                    let title = count > 1 ? "\(count) rows: a change goes to all of them" : columns.isEmpty ? "Index" : model.columnWord.capitalized
                    Text(title)
                        .font(count > 1 ? .caption : .headline)
                        .foregroundStyle(count > 1 ? style.secondary : style.foreground.color)
                        .uiID("form.title", text: title)
                    if !columns.isEmpty { columnFields(columns) } else { indexFields(indexes) }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    /// One value for all rows: empty while they differ.
    private func shared<Row: AnyObject, Value: Equatable>(_ rows: [Row], _ path: ReferenceWritableKeyPath<Row, Value>, mixed: Value) -> Binding<Value> {
        Binding(
            get: { rows.dropFirst().allSatisfy { $0[keyPath: path] == rows[0][keyPath: path] } ? rows[0][keyPath: path] : mixed },
            set: { new in
                // A field that only shows itself again changes nothing.
                guard rows.contains(where: { $0[keyPath: path] != new }) else { return }
                let differ = !rows.dropFirst().allSatisfy { $0[keyPath: path] == rows[0][keyPath: path] }
                if differ, new == mixed { return }
                for row in rows { row[keyPath: path] = new }
            }
        )
    }

    private func isMixed<Row: AnyObject, Value: Equatable>(_ rows: [Row], _ path: KeyPath<Row, Value>) -> Bool {
        !rows.dropFirst().allSatisfy { $0[keyPath: path] == rows[0][keyPath: path] }
    }

    @ViewBuilder private func columnFields(_ all: [StructureModel.ColumnRow]) -> some View {
        let rows = all.filter { !$0.isDeleted }
        if rows.isEmpty {
            Text("Marked to be deleted.").foregroundStyle(style.secondary)
        } else {
            let row = rows[0]
            // What the documents of a collection hold is not changed here, only the name.
            let fixed = model.columnsAreFields && rows.contains { $0.original != nil }
            line("Name") {
                TextField("", text: shared(rows, \.name, mixed: ""), prompt: Text("Name"))
                    .disabled(rows.count > 1 || model.columnsAreFields && row.isPrimaryKey)
                    .uiID("form.name", text: rows.count > 1 ? "" : row.name)
            }
            line("Data type") {
                HStack(spacing: 4) {
                    TextField("", text: shared(rows, \.dataType, mixed: ""), prompt: Text(isMixed(rows, \.dataType) ? "Multiple values" : "Type"))
                        .uiID("form.type", text: isMixed(rows, \.dataType) ? "" : row.dataType)
                    Menu {
                        ForEach(model.dataTypes, id: \.self) { type in Button(type) { for row in rows { row.dataType = type } } }
                    } label: { Image(systemName: "chevron.up.chevron.down") }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .help("Choose a data type")
                        .accessibilityLabel("Data types")
                        .uiID("form.typeMenu")
                }
            }
            .disabled(fixed)
            Toggle("Nullable", isOn: shared(rows, \.isNullable, mixed: false))
                .disabled(model.columnsAreFields || rows.contains(where: \.isPrimaryKey))
                .help("Whether the column may be empty (NULL)")
                .uiID("form.nullable", text: row.isNullable ? "YES" : "NO")
            if model.isNew, !model.columnsAreFields {
                Toggle("Primary key", isOn: shared(rows, \.isPrimaryKey, mixed: false)).uiID("form.primary")
                if model.hasAutoIncrement {
                    Toggle("Auto increment", isOn: shared(rows, \.isAutoIncrement, mixed: false)).uiID("form.auto")
                }
            }
            if !fixed {
                line(model.columnsAreFields ? "Value to set" : "Default") {
                    HStack(spacing: 4) {
                        TextField("", text: shared(rows, \.defaultText, mixed: ""), prompt: Text(isMixed(rows, \.defaultText) ? "Multiple values" : model.columnsAreFields ? "NULL" : "No default"))
                            .uiID("form.default", text: isMixed(rows, \.defaultText) ? "" : row.defaultText)
                        Menu {
                            Button("No default") { for row in rows { row.defaultText = "" } }
                            Button("Empty text") { for row in rows { row.defaultText = "''" } }
                            ForEach(model.defaultChoices, id: \.self) { choice in Button(choice) { for row in rows { row.defaultText = choice } } }
                        } label: { Image(systemName: "chevron.up.chevron.down") }
                            .menuStyle(.borderlessButton)
                            .menuIndicator(.hidden)
                            .fixedSize()
                            .help("Choose a default")
                            .accessibilityLabel("Defaults")
                    }
                }
            }
            if !model.columnsAreFields, rows.count == 1 {
                let key = model.referenceText(of: row)
                line("Foreign key") {
                    Button(key.isEmpty ? "Add..." : key) { model.openForeignKey(for: row) }
                        .help(key.isEmpty ? "Add a foreign key from this column" : "Change the foreign key")
                        .uiID("form.reference", text: key)
                }
            }
            if model.hasColumnComments {
                line("Comment") {
                    TextField("", text: shared(rows, \.comment, mixed: ""), prompt: Text(isMixed(rows, \.comment) ? "Multiple values" : "No comment"), axis: .vertical)
                        .lineLimit(1...6)
                        .uiID("form.comment", text: isMixed(rows, \.comment) ? "" : row.comment)
                }
            }
            if rows.count == 1, let extra = row.original?.extra, !extra.isEmpty {
                line(model.columnsAreFields ? "Found in" : "Extra") {
                    Text(extra).textSelection(.enabled).foregroundStyle(style.secondary)
                }
            }
        }
    }

    @ViewBuilder private func indexFields(_ all: [StructureModel.IndexRow]) -> some View {
        let rows = all.filter { !$0.isDeleted }
        if rows.isEmpty {
            Text("Marked to be deleted.").foregroundStyle(style.secondary)
        } else {
            let row = rows[0]
            let locked = rows.contains(where: \.isPrimary)
            Group {
                line("Name") {
                    TextField("", text: shared(rows, \.name, mixed: ""), prompt: Text("Name"))
                        .disabled(rows.count > 1)
                        .uiID("form.name", text: rows.count > 1 ? "" : row.name)
                }
                if let method = row.original?.method, rows.count == 1 {
                    line("Algorithm") { Text(method.uppercased()).foregroundStyle(style.secondary) }
                }
                Toggle("Unique", isOn: shared(rows, \.isUnique, mixed: false)).uiID("form.unique", text: row.isUnique ? "YES" : "NO")
                line(model.columnsAreFields ? "Fields" : "Columns") {
                    TextField("", text: shared(rows, \.columnsText, mixed: ""), prompt: Text(isMixed(rows, \.columnsText) ? "Multiple values" : "Names, with commas between them"), axis: .vertical)
                        .lineLimit(1...4)
                        .uiID("form.columns", text: isMixed(rows, \.columnsText) ? "" : row.columnsText)
                }
            }
            .disabled(locked)
            if locked {
                Text("The index of the primary key is changed with the key.")
                    .font(.callout)
                    .foregroundStyle(style.secondary)
            }
        }
    }

    private func line<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.caption.weight(.semibold))
                .foregroundStyle(style.secondary)
            content()
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel(label)
        }
        .disabled(!model.isEditable)
    }
}

/// The types of the database, behind ⌥↩ in a type cell: type to narrow it, ↑ ↓ and Return to choose.
struct TypeList: View {
    let types: [String]
    let chosen: String
    @Bindable var state: TypeListState
    /// `nil` closes the list without a choice.
    let choose: (String?) -> Void
    @FocusState private var searching: Bool

    var body: some View {
        let shown = state.shown(of: types)
        let current = min(state.current ?? shown.firstIndex(of: chosen) ?? 0, max(shown.count - 1, 0))
        VStack(spacing: 0) {
            TextField("Search for type...", text: $state.search)
                .textFieldStyle(.roundedBorder)
                .focused($searching)
                .onKeyPress(.downArrow) { state.current = min(current + 1, shown.count - 1); return .handled }
                .onKeyPress(.upArrow) { state.current = max(current - 1, 0); return .handled }
                .onKeyPress(.return) { choose(shown.isEmpty ? nil : shown[current]); return .handled }
                .onExitCommand { choose(nil) }
                .onChange(of: state.search) { state.current = 0 }
                .uiID("types.search")
                .padding(8)
            Divider()
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(shown.enumerated()), id: \.element) { index, type in
                            Button { choose(type) } label: {
                                Text(type)
                                    .foregroundStyle(index == current ? Color.white : .primary)
                                    .padding(.horizontal, 10)
                                    .frame(maxWidth: .infinity, minHeight: 22, alignment: .leading)
                                    .background(index == current ? Color.accentColor : .clear)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .uiID("types.\(type)", text: index == current ? "current" : "")
                        }
                    }
                }
                .onChange(of: current, initial: true) { _, index in
                    if shown.indices.contains(index) { scroll.scrollTo(shown[index]) }
                }
            }
            .frame(height: 220)
            .overlay { if shown.isEmpty { Text("No type fits").foregroundStyle(.secondary) } }
        }
        .frame(width: 220)
        .onAppear { searching = true }
    }
}

@MainActor
@Observable
final class TypeListState {
    var search = ""
    var current: Int?

    func shown(of types: [String]) -> [String] {
        let query = search.trimmingCharacters(in: .whitespaces)
        return query.isEmpty ? types : types.filter { $0.localizedCaseInsensitiveContains(query) }
    }
}
