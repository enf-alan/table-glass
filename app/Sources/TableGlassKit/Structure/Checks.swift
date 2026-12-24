import SwiftUI

extension StructureModel {
    /// A check line. `original` is the check as it is in the database; `nil` for a new one.
    @MainActor
    @Observable
    public final class CheckRow: Identifiable {
        public let id = UUID()
        public let original: StructureCheck?
        public var name: String { didSet { owner?.rowChanged() } }
        public var expression: String { didSet { owner?.rowChanged() } }
        public var isDeleted = false { didSet { owner?.rowChanged() } }
        @ObservationIgnored weak var owner: StructureModel?

        init(original: StructureCheck?, draft: StructureCheck) {
            self.original = original
            name = draft.name
            expression = draft.expression
        }

        public var current: StructureCheck {
            StructureCheck(
                name: name.trimmingCharacters(in: .whitespaces), expression: expression.trimmingCharacters(in: .whitespacesAndNewlines),
                options: original?.options ?? ""
            )
        }

        public var state: RowState {
            guard let original else { return .new }
            if isDeleted { return .deleted }
            return current == original ? .same : .changed
        }
    }

    func checkRow(_ check: StructureCheck, original: StructureCheck?) -> CheckRow {
        let row = CheckRow(original: original, draft: check)
        row.owner = self
        return row
    }

    public var visibleChecks: [CheckRow] {
        let query = checkSearch.trimmingCharacters(in: .whitespaces)
        return query.isEmpty ? checks : checks.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }

    /// "+ Check": a line with a free name; its condition is still to be written.
    public func addCheck() {
        guard isEditable else { return }
        problem = nil
        checkSearch = ""
        let owner = tableName.trimmingCharacters(in: .whitespaces)
        let name = freeName("\(owner.isEmpty ? "table" : owner)_check", among: checks.map(\.name))
        checks.append(checkRow(StructureCheck(name: name, expression: ""), original: nil))
        rowChanged()
    }

    public func duplicate(_ row: CheckRow) {
        guard isEditable else { return }
        var copy = row.current
        copy.name = freeName(copy.name + "_copy", among: checks.map(\.name))
        let made = checkRow(copy, original: nil)
        checks.insert(made, at: (checks.firstIndex { $0.id == row.id } ?? checks.count - 1) + 1)
        rowChanged()
    }

    /// A new line goes away at once; a check of the database is marked and dropped by Commit.
    public func delete(_ row: CheckRow) {
        guard isEditable else { return }
        if row.original == nil {
            checks.removeAll { $0.id == row.id }
            rowChanged()
        } else {
            row.isDeleted = true
        }
    }

    public func restore(_ row: CheckRow) { row.isDeleted = false }
}

/// The popover behind "Checks": the check constraints of the table, to read, add, change and delete.
struct ChecksPopover: View {
    @Bindable var model: StructureModel
    let style: AppStyle
    @FocusState private var searching: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Checks")
                    .font(.headline)
                Spacer()
                TextField("Search for check...", text: $model.checkSearch)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 180)
                    .focused($searching)
                    // ⌘F, while this list is open.
                    .onChange(of: model.searchRequest) { searching = true }
                    .uiID("checks.search")
            }
            .padding(12)
            Divider()
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(model.visibleChecks.enumerated()), id: \.element.id) { index, row in
                        CheckLine(model: model, style: style, row: row, index: index)
                        Divider().opacity(0.5)
                    }
                }
                if model.visibleChecks.isEmpty {
                    Text(emptyText)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(24)
                        .uiID("checks.empty", text: emptyText)
                }
            }
            .frame(height: 210)
            Divider()
            HStack {
                Button { model.addCheck() } label: { Label("Check", systemImage: "plus") }
                    .disabled(!model.isEditable)
                    .help("Add a check")
                    .uiID("checks.add")
                Spacer()
                Text(model.hasChanges ? "⌘S commits the changes" : "\(model.checks.count) \(model.checks.count == 1 ? "check" : "checks")")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .uiID("checks.count", text: "\(model.checks.count)")
                Button("Done") { model.showsChecks = false }
                    .keyboardShortcut(.cancelAction)
                    .uiID("checks.done")
            }
            .controlSize(.small)
            .padding(10)
        }
        .frame(width: 560)
    }

    private var emptyText: String {
        if !model.checkSearch.isEmpty { return "No check has \"\(model.checkSearch)\" in its name" }
        return model.canChangeChecks ? "This table has no checks" : "SQLite does not list the checks of a table. They are in its CREATE statement, under Structure > DDL."
    }

    private struct CheckLine: View {
        let model: StructureModel
        let style: AppStyle
        @Bindable var row: StructureModel.CheckRow
        let index: Int

        var body: some View {
            HStack(spacing: 8) {
                TextField("Name", text: $row.name)
                    .textFieldStyle(.plain)
                    .frame(width: 190)
                    .uiID("checks.name.\(index)")
                TextField("Condition, as in price > 0", text: $row.expression)
                    .textFieldStyle(.plain)
                    .font(.system(.callout, design: .monospaced))
                    .help(row.expression)
                    .uiID("checks.expression.\(index)")
                if let options = row.original?.options, !options.isEmpty {
                    Text(options)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Button { row.isDeleted ? model.restore(row) : model.delete(row) } label: {
                    Image(systemName: row.isDeleted ? "arrow.uturn.backward" : "trash")
                }
                .buttonStyle(.borderless)
                .help(row.isDeleted ? "Restore" : "Delete")
                .accessibilityLabel(row.isDeleted ? "Restore" : "Delete")
                .uiID("checks.delete.\(index)", text: row.state.rawValue)
            }
            .strikethrough(row.isDeleted)
            .disabled(!model.isEditable)
            .padding(.horizontal, 12)
            .frame(height: 28)
            .background(StructureView.tint(row.state, style))
            .contentShape(Rectangle())
            .contextMenu {
                Button("New Check") { model.addCheck() }
                Button("Duplicate") { model.duplicate(row) }
                Divider()
                if row.isDeleted {
                    Button("Restore") { model.restore(row) }
                } else {
                    Button("Delete") { model.delete(row) }
                }
            }
        }
    }
}
