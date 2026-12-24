import SwiftUI

/// The filter bar above the grid: one line per condition.
struct FilterBarView: View {
    @Bindable var model: TableGridModel
    let style: AppStyle
    @FocusState private var focused: UUID?

    /// The tag of "Raw SQL" in the column popup; no column can have this name.
    private static let rawSQL = "\u{0}raw"

    /// The gear: the five settings, each a submenu with its choices; the one in use is ticked.
    private var settingsMenu: some View {
        let settings = model.filterSettings
        _ = model.filterSettingsRevision
        return Menu {
            choices("Default Filter Column Sort", FilterSettings.ColumnSort.allCases, settings.columnSort) { $0.columnSort = $1 }
            choices("Default Filter Column", FilterSettings.DefaultColumn.allCases, settings.defaultColumn) { $0.defaultColumn = $1 }
            choices("Default Filter Operator", FilterSettings.DefaultOperator.allCases, settings.defaultOperator) { $0.defaultOperator = $1 }
            choices("Default Filter State", FilterSettings.BarState.allCases, settings.barState) { $0.barState = $1 }
            choices("Default Table Sort", FilterSettings.TableSort.allCases, settings.tableSort) { $0.tableSort = $1 }
        } label: {
            Image(systemName: "gearshape")
        }
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Advanced Filter settings")
        .accessibilityLabel("Advanced Filter settings")
        .uiID("filter.settings", text: "\(settings.columnSort.rawValue) | \(settings.defaultColumn.rawValue) | \(settings.defaultOperator.rawValue) | \(settings.barState.rawValue) | \(settings.tableSort.rawValue)")
    }

    private func choices<T: RawRepresentable & Equatable>(
        _ title: String, _ all: [T], _ current: T, _ set: @escaping (FilterSettings, T) -> Void
    ) -> some View where T.RawValue == String {
        Menu(title) {
            ForEach(all, id: \.rawValue) { choice in
                Button {
                    Task { await model.setFilterSetting { set($0, choice) } }
                } label: {
                    if choice == current {
                        Label(choice.rawValue, systemImage: "checkmark")
                    } else {
                        Text(choice.rawValue)
                    }
                }
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach($model.filterLines) { $line in
                lineView($line)
            }
            HStack(spacing: 8) {
                settingsMenu
                Button("Export") { model.startExport(.filter) }
                    .disabled(model.appliedFilters.isEmpty)
                    .help(model.appliedFilters.isEmpty ? "Export the filter result. Apply a filter first." : "Export the filter result")
                    .uiID("filter.export")
                Button("SQL") { model.showFilterQueries() }
                    .disabled(!model.showsFilterSQL)
                    .help("Show the filter queries")
                    .uiID("filter.sql")
                    .popover(isPresented: $model.showsFilterQueries, arrowEdge: .bottom) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("The queries the checked filter lines run: the page, then the count.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            ScrollView {
                                Text(model.filterQueries)
                                    .font(.system(.callout, design: .monospaced))
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .uiID("filter.sql.text", text: model.filterQueries)
                            }
                            .frame(maxHeight: 220)
                            HStack {
                                Spacer()
                                Button {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(model.filterQueries, forType: .string)
                                } label: {
                                    Image(systemName: "doc.on.doc")
                                }
                                .help("Copy")
                                .accessibilityLabel("Copy")
                                .uiID("filter.sql.copy")
                            }
                        }
                        .padding(12)
                        .frame(width: 520)
                    }
                if let problem = model.filterProblem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(style[.failure])
                        .lineLimit(2)
                        .textSelection(.enabled)
                        .uiID("filter.problem", text: problem)
                } else {
                    // Without room for it the hint is left out.
                    ViewThatFits(in: .horizontal) {
                        Text("Return applies a line · ⌘Return applies all checked lines, with ⇧ joined by OR · Esc closes the bar")
                            .font(.caption)
                            .foregroundStyle(style.secondary)
                            .lineLimit(1)
                        Color.clear.frame(width: 0, height: 1)
                    }
                }
                Spacer()
                Button("Clear") { Task { await model.clearFilters() } }
                    .disabled(model.appliedFilters.isEmpty)
                    .help("Reload the table content without the filters")
                    .uiID("filter.clear")
                Button("Apply All") { Task { await model.applyAllFilters() } }
                    .keyboardShortcut(.return, modifiers: .command)
                    .help("Apply all checked filters (⌘↵)")
                    .uiID("filter.applyAll")
                Menu {
                    Button("Apply All Checked Filters with AND - Default") { Task { await model.applyAllFilters() } }
                    Button("Apply All Checked Filters with OR") { Task { await model.applyAllFilters(matchingAny: true) } }
                } label: {
                    Image(systemName: "chevron.down")
                }
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Apply all checked filters with AND, or with OR (⇧⌘↵)")
                .accessibilityLabel("Apply all with AND or OR")
                .uiID("filter.applyMenu")
            }
        }
        .controlSize(.small)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .onExitCommand { model.toggleFilterBar() }
        .onChange(of: model.focusedLineID, initial: true) { _, id in
            if let id {
                focused = id
                model.focusedLineID = nil
            }
        }
        .onChange(of: focused) { _, id in model.keyboardLineID = id }
        .uiID("filter.bar")
    }

    private func lineView(_ line: Binding<TableGridModel.FilterLine>) -> some View {
        let value = line.wrappedValue
        let number = (model.filterLines.firstIndex { $0.id == value.id } ?? 0) + 1
        return HStack(spacing: 6) {
            Toggle("Use this line", isOn: line.isOn)
                .toggleStyle(.checkbox)
                .labelsHidden()
                .fixedSize()
                .help("Include/exclude this filter when Apply All")
                .uiID("filter.on.\(number)")
            Picker("Column", selection: Binding(
                get: { value.column ?? Self.rawSQL },
                set: { line.wrappedValue.column = $0 == Self.rawSQL ? nil : $0 }
            )) {
                ForEach(model.filterColumnNames, id: \.self) { name in
                    Text(name).tag(name)
                }
                Divider()
                if model.offersAnyColumn {
                    Text("Any column").tag(TableGridModel.FilterLine.anyColumn)
                }
                Text("Raw SQL").tag(Self.rawSQL)
            }
            .labelsHidden()
            .frame(minWidth: 70, idealWidth: 150, maxWidth: 150)
            .uiID("filter.column.\(number)")
            if value.column != nil {
                Picker("Operator", selection: line.op) {
                    ForEach(GridFilterOperator.allCases.filter { model.offersAnyCase || !GridFilterOperator.anyCase.contains($0) || $0 == value.op }, id: \.self) { op in
                        Text(op.rawValue).tag(op)
                    }
                }
                .labelsHidden()
                .frame(minWidth: 60, idealWidth: 130, maxWidth: 130)
                .uiID("filter.operator.\(number)")
            }
            fields(line, number: number)
            Button(model.isApplied(value) ? "Applied" : "Apply") { Task { await model.applyFilter(value.id) } }
                .help("Apply the filter (↵)")
                .uiID("filter.apply.\(number)", text: model.isApplied(value) ? "Applied" : "Apply")
            Button { Task { await model.removeFilterLine(value.id) } } label: {
                Image(systemName: "minus")
            }
            .help("Remove this filter")
            .accessibilityLabel("Remove filter line")
            .uiID("filter.remove.\(number)")
            Button { model.addFilterLine(after: value.id) } label: {
                Image(systemName: "plus")
            }
            .help("Clone this filter")
            .accessibilityLabel("Add filter line")
            .uiID("filter.add.\(number)")
        }
    }

    @ViewBuilder
    private func fields(_ line: Binding<TableGridModel.FilterLine>, number: Int) -> some View {
        let value = line.wrappedValue
        let count = value.column == nil ? 1 : value.op.fieldCount
        if count == 0 {
            Spacer()
        } else {
            TextField(prompt(value), text: line.value)
                .textFieldStyle(.roundedBorder)
                .focused($focused, equals: value.id)
                .onSubmit { Task { await model.applyFilter(value.id) } }
                .uiID("filter.value.\(number)")
            if count == 2 {
                Text("and").foregroundStyle(style.secondary)
                TextField("To", text: line.secondValue)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { Task { await model.applyFilter(value.id) } }
                    .uiID("filter.second.\(number)")
            }
        }
    }

    private func prompt(_ line: TableGridModel.FilterLine) -> String {
        if line.column == nil { return "A condition, such as amount > 10 AND country = 'DE'" }
        switch line.op {
        case .inList, .notInList: return "Values, separated by commas"
        case .between, .notBetween: return "From"
        case .like, .notLike: return "Pattern: % is any text, _ is one character"
        default: return "Value (leave empty for empty text)"
        }
    }
}
