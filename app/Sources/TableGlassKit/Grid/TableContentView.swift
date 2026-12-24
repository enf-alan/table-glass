import AppKit
import SwiftUI

/// A table tab: the grid, and under it the bar with the row count and the pages.
struct TableContentView: View {
    @Bindable var model: TableGridModel
    let style: AppStyle

    var body: some View {
        if model.showsDefinition, let definition = model.viewDefinition {
            VStack(spacing: 0) {
                DefinitionView(model: definition, workspace: nil, style: style)
                Divider()
                HStack {
                    TableModePicker(grid: model)
                    Spacer()
                }
                .controlSize(.small)
                .padding(.horizontal, 10)
                .frame(height: 30)
            }
        } else if model.showsStructure, let structure = model.structure {
            StructureView(model: structure, grid: model, style: style)
        } else {
            rows
        }
    }

    private var rows: some View {
        VStack(spacing: 0) {
            if model.showsFilterBar, !model.columns.isEmpty {
                FilterBarView(model: model, style: style)
                Divider()
            }
            if model.find.isShown, model.shownRows == .data {
                GridSearchBar(model: model.find, columns: model.visibleColumns.map(\.column.name), style: style)
                Divider()
            }
            content
            Divider()
            bottomBar
        }
        .sheet(isPresented: Binding(get: { model.preview != nil }, set: { if !$0 { model.preview = nil } })) {
            previewSheet
        }
        .sheet(isPresented: Binding(get: { model.export != nil }, set: { if !$0 { model.export = nil } })) {
            if let export = model.export {
                RowExportSheet(model: export) { model.export = nil }
            }
        }
        .task(id: ObjectIdentifier(model)) {
            if model.isFirstLoad {
                await model.load()
            }
        }
    }

    @ViewBuilder private var content: some View {
        if model.isFirstLoad {
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let error = model.error, model.columns.isEmpty {
            failure(error)
        } else {
            ZStack(alignment: .top) {
                if let documents = model.documentView, documents.shown != .data {
                    DocumentsView(model: documents, style: style)
                } else {
                TableGridView(
                    model: model, style: style, revision: model.revision, editRevision: model.editRevision, columnRequestRevision: model.columnRequestRevision, sorts: model.sorts,
                    run: { action in Task { await action(model) } },
                    copy: { text in
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                    }
                )
                }
                if model.displayRowCount == 0, model.error == nil, !model.isLoading {
                    Text(model.isQueryResult ? "The query returned no rows" : model.offset > 0 ? "No rows on this page" : model.appliedFilters.isEmpty ? "This table has no rows" : "No rows match the filter")
                        .font(.callout)
                        .foregroundStyle(style.secondary)
                        .padding(.top, 70)
                        .uiID("grid.empty")
                }
                if model.showsJumpBar, model.shownRows == .data {
                    JumpBar(model: model, style: style)
                        .padding(.top, 34)
                }
                if let problem = model.editProblem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                        .padding(8)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                        .padding(.horizontal, 20)
                        .padding(.bottom, 12)
                        // At the bottom, so that it does not cover the rows being changed.
                        .frame(maxHeight: .infinity, alignment: .bottom)
                        .onTapGesture { model.editProblem = nil }
                        .help("Click to hide")
                        .uiID("grid.editProblem", text: problem)
                } else if let error = model.error {
                    // The rows on screen stay; the failed reload is reported over them.
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(.red)
                        .padding(8)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                        .padding(.top, 34)
                        .uiID("grid.error", text: error)
                }
            }
        }
    }

    private func failure(_ error: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(.red)
            Text("The rows of \(model.table) could not be read")
                .font(.headline)
            Text(error)
                .font(.callout)
                .foregroundStyle(style.secondary)
                .multilineTextAlignment(.center)
                .textSelection(.enabled)
                .uiID("grid.failure", text: error)
            Button("Try again") { Task { await model.reload() } }
                .uiID("grid.retry")
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// With both sidebars open there is no room for the words; then the buttons are icons alone.
    private var bottomBar: some View {
        ViewThatFits(in: .horizontal) {
            bar().labelStyle(.titleAndIcon)
            bar().labelStyle(.iconOnly)
            // Narrower still: the count gives way.
            bar().labelStyle(.iconOnly).environment(\.isTight, true)
            // A narrow pane: the views become a menu, and then the bar is scrolled.
            bar(spacing: 4).labelStyle(.iconOnly).environment(\.isTight, true).environment(\.isNarrow, true)
            ScrollView(.horizontal, showsIndicators: false) { bar(spacing: 4).labelStyle(.iconOnly).environment(\.isTight, true).environment(\.isNarrow, true) }
        }
        .frame(height: 30)
    }

    private func bar(spacing: CGFloat = 10) -> some View {
        HStack(spacing: spacing) {
            if !model.isQueryResult {
                TableModePicker(grid: model)
            }

            if model.isLoading, !model.isFirstLoad {
                ProgressView().controlSize(.small)
            }
            if model.isQueryResult {
                Button { model.find.isShown ? model.find.close() : model.find.open() } label: {
                    Image(systemName: "magnifyingglass")
                }
                .help("Search in the result")
                .accessibilityLabel("Search in the result")
                .uiID("grid.search")
            }
            // The order of the reference app: the views, add a row, the row count in the middle, then filters, columns and pages.
            if !model.isQueryResult || model.isEditable {
            Button { model.addRowInView() } label: {
                Label("Row", systemImage: "plus")
            }
            .disabled(!model.isEditable)
            .fixedSize()
            .help(model.readOnlyReason ?? (model.isQueryResult ? "Add a row" : "Add a row (⌘I)"))
            .uiID("grid.addRow")
            }
            if model.hasChanges {
                Text(model.changeCount == 1 ? "1 row changed · ⌘S commits" : "\(model.changeCount) rows changed · ⌘S commits")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .lineLimit(1)
                    .uiID("grid.pending", text: "\(model.changeCount)")
            }
            Spacer(minLength: 0)
            let count = model.isQueryResult ? "\(model.resultRowCount.formatted()) \(model.resultRowCount == 1 ? "row" : "rows")\(model.resultWasCut ? " · cut at the row limit" : "")" : model.countText
            Text(count)
                .font(.callout)
                .foregroundStyle(style.secondary)
                .monospacedDigit()
                .modifier(CountRoom())
                .contentShape(Rectangle())
                .onTapGesture { if !model.isQueryResult, !model.isFirstLoad { model.openCount() } }
                .help(model.isQueryResult ? count : count + ". Click to count the rows.")
                .popover(isPresented: $model.showsCount) { RowCountPopover(model: model) }
                .uiID("grid.count", text: count)
            Spacer(minLength: 0)
            if !model.hiddenColumns.isEmpty {
                Button("\(model.hiddenColumns.count) hidden") { model.showAllColumns() }
                    .controlSize(.small)
                    .help("Show all columns")
                    .uiID("grid.showAll")
            }
            if !model.isQueryResult {
            Button { model.toggleFilterBar() } label: {
                Label(
                    model.appliedFilters.isEmpty ? "Filters" : "Filters (\(model.appliedFilters.count))",
                    systemImage: model.appliedFilters.isEmpty ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill"
                )
            }
            .disabled(model.columns.isEmpty)
            .fixedSize()
            .help(model.showsFilterBar ? "Hide the filter bar (⌘F)" : "Show the filter bar (⌘F)")
            .uiID("grid.filters", text: model.appliedFilters.isEmpty ? "Filters" : "Filters (\(model.appliedFilters.count))")
            }
            Menu {
                Button("Columns to Show...") { model.showsColumnChooser = true }
                Button("Jump to Column...") { model.showsColumnJump = true }
                Button(model.isEditable ? "Search and Replace Within Table..." : "Search Within Table...") { model.find.open() }
                Divider()
                Button("Expand columns to fit the content") { model.fitColumnsToContent() }
                Button("Reset column positions") { model.resetColumnPositions() }
            } label: {
                Label("Columns", systemImage: "rectangle.split.3x1")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .disabled(model.columns.isEmpty || model.shownRows != .data)
            .help("Choose the columns to show, or jump to one")
            .uiID("grid.columns")
            .popover(isPresented: $model.showsColumnChooser, arrowEdge: .top) {
                ColumnListPopover(model: model, style: style, jumps: false)
            }
            .popover(isPresented: $model.showsColumnJump, arrowEdge: .top) {
                ColumnListPopover(model: model, style: style, jumps: true)
            }
            // A query result is one page: all its rows are here.
            if !model.isQueryResult {
            Button { Task { await model.previousPage() } } label: {
                Image(systemName: "chevron.left")
            }
            .disabled(!model.canGoBack)
            .help("Previous page")
            .accessibilityLabel("Previous page")
            .uiID("grid.previous")
            Button { model.openPageSettings() } label: {
                Image(systemName: "gearshape")
            }
            .help("Limit and offset")
            .accessibilityLabel("Page settings")
            .uiID("grid.pageSettings")
            .popover(isPresented: $model.showsPageSettings, arrowEdge: .top) {
                pageSettings
            }
            Button { Task { await model.nextPage() } } label: {
                Image(systemName: "chevron.right")
            }
            .disabled(!model.canGoForward)
            .help("Next page")
            .accessibilityLabel("Next page")
            .uiID("grid.next")
            }
        }
        .controlSize(.small)
        .padding(.horizontal, 10)
    }

    /// The statements Commit would run.
    private var previewSheet: some View {
        // One statement a line, each ending in one semicolon.
        let text = (model.preview ?? []).map { $0.hasSuffix(";") ? $0 : $0 + ";" }.joined(separator: "\n")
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
                Button("Open in Window") {
                    let file = FileManager.default.temporaryDirectory.appendingPathComponent("Preview of \(model.table.replacingOccurrences(of: "/", with: "-")).sql")
                    do {
                        try text.write(to: file, atomically: true, encoding: .utf8)
                        model.preview = nil
                        SQLViewerWindows.show(file, style: style)
                    } catch {
                        model.editProblem = "The window could not be opened: \(error.localizedDescription)"
                    }
                }
                .uiID("preview.window")
                Spacer()
                Button("Discard") {
                    model.preview = nil
                    // The same question as Edit > Discard.
                    NSApp.sendAction(#selector(AppCommands.discardChanges(_:)), to: nil, from: nil)
                }
                .uiID("preview.discard")
                Button("Close") { model.preview = nil }
                    .keyboardShortcut(.cancelAction)
                    .uiID("preview.close")
                Button("Commit") {
                    model.preview = nil
                    Task { await model.commitChanges() }
                }
                .keyboardShortcut(.defaultAction)
                .uiID("preview.commit")
            }
        }
        .padding(18)
        .frame(width: 620, height: 340)
    }

    private var pageSettings: some View {
        VStack(alignment: .leading, spacing: 10) {
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 8) {
                GridRow {
                    Text("Limit")
                    TextField("Limit", text: $model.limitText)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 110)
                        .onSubmit(go)
                        .uiID("grid.limit")
                }
                GridRow {
                    Text("Offset")
                    TextField("Offset", text: $model.offsetText)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 110)
                        .onSubmit(go)
                        .uiID("grid.offset")
                }
            }
            if let error = model.pageError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(width: 160, alignment: .leading)
                    .uiID("grid.pageError", text: error)
            }
            HStack {
                Spacer()
                Button("Go", action: go)
                    .keyboardShortcut(.defaultAction)
                    .uiID("grid.go")
            }
        }
        .padding(14)
    }

    private func go() {
        Task { await model.applyPageSettings() }
    }
}

private struct TightKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    var isTight: Bool {
        get { self[TightKey.self] }
        set { self[TightKey.self] = newValue }
    }
}

/// The row count keeps its width until nothing else can give way.
/// Under the row count: the exact number on request, with or without the filter.
struct RowCountPopover: View {
    @Bindable var model: TableGridModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(model.totalIsEstimate ? "This number is the server's estimate." : "Count the rows of \(model.table)")
                .font(.callout)
                .uiID("count.title", text: model.totalIsEstimate ? "estimate" : "exact")
            Toggle("With the current filter", isOn: $model.countsWithFilter)
                .toggleStyle(.checkbox)
                .disabled(model.appliedFilters.isEmpty)
                .uiID("count.filter", text: model.countsWithFilter ? "on" : "off")
            HStack(spacing: 10) {
                Button("Count") { Task { await model.countExactly() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.isCounting)
                    .uiID("count.go")
                if model.isCounting {
                    ProgressView().controlSize(.small)
                } else if let result = model.countResult {
                    Text(result).monospacedDigit().textSelection(.enabled)
                        .uiID("count.result", text: result)
                }
            }
        }
        .padding(14)
        .frame(width: 260, alignment: .leading)
    }
}

private struct CountRoom: ViewModifier {
    @Environment(\.isTight) private var isTight
    @Environment(\.isNarrow) private var isNarrow

    func body(content: Content) -> some View {
        if isNarrow {
            content.lineLimit(1).truncationMode(.tail).frame(idealWidth: 60)
        } else if isTight {
            content.lineLimit(1).truncationMode(.tail)
        } else {
            content.fixedSize()
        }
    }
}

/// The Columns button's two lists: tick the columns to show, or pick one to scroll to.
struct ColumnListPopover: View {
    @Bindable var model: TableGridModel
    let style: AppStyle
    let jumps: Bool
    @FocusState private var searching: Bool

    private var matches: [GridColumn] {
        let query = model.columnSearch.trimmingCharacters(in: .whitespaces).lowercased()
        return query.isEmpty ? model.columns : model.columns.filter { $0.name.lowercased().contains(query) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(jumps ? "Jump to Column" : "Columns to Show")
                .font(.headline)
            TextField("Search for column...", text: $model.columnSearch)
                .textFieldStyle(.roundedBorder)
                .focused($searching)
                .onSubmit {
                    // Return goes to the first match.
                    if jumps, let first = matches.first { model.jump(to: first.name) }
                }
                .uiID("columns.search")
            if matches.isEmpty {
                Text("No column has \"\(model.columnSearch)\" in its name.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 60)
                    .uiID("columns.none")
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(matches, id: \.name) { column in
                            if jumps {
                                Button { model.jump(to: column.name) } label: {
                                    HStack {
                                        Text(column.name)
                                        Spacer()
                                        Text(column.typeName).foregroundStyle(.secondary)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .padding(.vertical, 2)
                                .uiID("columns.jump.\(column.name)")
                            } else {
                                // The whole line is the tick box, so a click anywhere on it counts.
                                let shown = !model.hiddenColumns.contains(column.name)
                                Button { model.setColumn(column.name, visible: !shown) } label: {
                                    HStack {
                                        Image(systemName: shown ? "checkmark.square.fill" : "square")
                                            .foregroundStyle(shown ? style.accent.color : .secondary)
                                        Text(column.name)
                                        Spacer()
                                        Text(column.typeName).foregroundStyle(.secondary)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .padding(.vertical, 2)
                                // The last visible column cannot be unticked.
                                .disabled(model.visibleColumns.count == 1 && shown)
                                .accessibilityLabel(column.name)
                                .accessibilityValue(shown ? "shown" : "hidden")
                                .uiID("columns.show.\(column.name)")
                            }
                        }
                    }
                }
                .frame(maxHeight: 260)
            }
            if !jumps {
                HStack {
                    Text("\(model.visibleColumns.count) of \(model.columns.count) shown")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .uiID("columns.count", text: "\(model.visibleColumns.count) of \(model.columns.count)")
                    Spacer()
                    Button("Show All") { model.showAllColumns() }
                        .disabled(model.hiddenColumns.isEmpty)
                        .uiID("columns.all")
                    Button("Done") { model.showsColumnChooser = false }
                        .keyboardShortcut(.defaultAction)
                        .uiID("columns.done")
                }
            }
        }
        .padding(14)
        .frame(width: 300)
        .onAppear {
            model.columnSearch = ""
            searching = true
        }
    }
}

/// The bar that ⌘L opens over the grid: type a row number or part of a column's name.
private struct JumpBar: View {
    @Bindable var model: TableGridModel
    let style: AppStyle
    @FocusState private var focused: Bool

    var body: some View {
        let targets = model.jumpTargets
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: "arrow.turn.down.right")
                    .foregroundStyle(style.secondary)
                TextField("", text: $model.jumpText, prompt: Text("Row number, column name or value"))
                    .textFieldStyle(.plain)
                    .focused($focused)
                    .onSubmit { Task { await model.acceptJump() } }
                    .onExitCommand { model.closeJumpBar() }
                    .onKeyPress(.downArrow) { model.moveJumpChoice(by: 1); return .handled }
                    .onKeyPress(.upArrow) { model.moveJumpChoice(by: -1); return .handled }
                    .onKeyPress(keys: ["n", "p"]) { press in
                        guard press.modifiers == .control else { return .ignored }
                        model.moveJumpChoice(by: press.key == "n" ? 1 : -1)
                        return .handled
                    }
                    .uiID("jump.text")
                SearchOptionsMenu(search: $model.jumpSearch, modes: [.loose, .contains], id: "jump.options")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            Divider()
            if targets.isEmpty {
                Text(model.jumpSearch.problem ?? "No row, no column and no value matches")
                    .font(.callout)
                    .foregroundStyle(style.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .uiID("jump.none")
            }
            ScrollViewReader { scroller in
            ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(Array(targets.enumerated()), id: \.offset) { index, target in
                Button {
                    Task { await model.jump(to: target) }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: icon(target))
                            .frame(width: 16)
                            .foregroundStyle(style.secondary)
                        Text(target.title)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(index == model.jumpChoice ? style.accent.color.opacity(0.26) : .clear, in: RoundedRectangle(cornerRadius: 6))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .uiID("jump.target.\(index)", text: (index == model.jumpChoice ? "> " : "") + target.title)
            }
            }
            }
            .frame(height: min(CGFloat(targets.count) * 26, 312))
            .onChange(of: model.jumpChoice) { _, choice in scroller.scrollTo(choice) }
            }
            Text("Return goes there · ⌃N and ⌃P move · Esc closes")
                .font(.caption)
                .foregroundStyle(style.secondary)
                .padding(.horizontal, 10)
                .padding(.bottom, 6)
        }
        .frame(width: 360)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(.quaternary))
        .shadow(color: .black.opacity(0.25), radius: 12, y: 4)
        .onAppear { focused = true }
        .uiID("jump.bar")
    }

    private func icon(_ target: TableGridModel.JumpTarget) -> String {
        switch target {
        case .column: "tablecells"
        case .value: "text.magnifyingglass"
        default: "number"
        }
    }
}
