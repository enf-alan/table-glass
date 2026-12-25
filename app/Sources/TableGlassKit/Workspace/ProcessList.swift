import SwiftUI

/// What the server is doing, as a table: one row for each session.
public struct ProcessTable: Equatable, Sendable {
    public var columns: [String]
    /// The cells as text; an empty text for NULL.
    public var rows: [[String]]
    /// The column that names the session, for Kill.
    public var idColumn: Int
    /// The column that names the database a session uses.
    public var databaseColumn: Int?

    public init(columns: [String], rows: [[String]], idColumn: Int = 0, databaseColumn: Int? = nil) {
        self.columns = columns
        self.rows = rows
        self.idColumn = idColumn
        self.databaseColumn = databaseColumn
    }
}

/// What the process list needs from a database.
public protocol ProcessListing: Sendable {
    /// Whether the server has sessions to list (not a SQLite file).
    var hasProcessList: Bool { get }
    func listProcesses() async throws -> ProcessTable
    /// The statement that stops a session, as text.
    func killStatement(for id: String) -> String
    func killProcess(id: String) async throws
}

extension WorkspaceModel {
    private var processLister: ProcessListing? {
        guard let lister = backend as? ProcessListing, lister.hasProcessList else { return nil }
        return lister
    }

    /// Whether this connection has a process list.
    public var listsProcesses: Bool { processLister != nil }

    /// "Tools > Process List" (⌘.).
    public func openProcessList() {
        guard listsProcesses else { return }
        processDatabase = nil
        processDatabaseSearch = ""
        processGrid?.selectedRows = []
        processProblem = nil
        showsProcesses = true
        Task { await loadProcesses() }
    }

    /// "Refresh".
    public func loadProcesses() async {
        guard let lister = processLister, !isLoadingProcesses else { return }
        isLoadingProcesses = true
        defer { isLoadingProcesses = false }
        do {
            let table = try await lister.listProcesses()
            let picked = selectedProcesses
            processes = table
            processProblem = nil
            // Sessions that ended are no longer picked.
            let alive = Set(table.rows.map { $0[table.idColumn] })
            if let database = processDatabase, !allProcessDatabases.contains(database) { processDatabase = nil }
            await showProcesses(picking: picked.intersection(alive))
        } catch {
            processProblem = error.localizedDescription
        }
    }

    /// The sessions picked in the list: the rows selected in its grid.
    public var selectedProcesses: Set<String> {
        guard let grid = processGrid, let column = processes?.idColumn else { return [] }
        return Set(grid.selectedRows.compactMap { $0 < grid.displayRowCount ? grid.displayValue(row: $0, column: column)?.copyText : nil })
    }

    /// Puts the visible sessions in the grid. The grid stays the same one, so a refresh keeps its columns and its place.
    func showProcesses(picking ids: Set<String>) async {
        guard let table = processes else { return }
        let rows = ResultRows(
            columns: table.columns.map { GridColumn(name: $0, typeName: "text") },
            rows: visibleProcesses.map { row in row.map { $0.isEmpty ? .null : .text($0) } }
        )
        let grid: TableGridModel
        if let open = processGrid, open.columns.map(\.name) == table.columns {
            grid = open
            grid.use(rows)
        } else {
            grid = TableGridModel(table: "processes", schema: nil, browser: rows, readOnlyReason: "This is a list of what the server is doing. Nothing in it can be changed.", isQueryResult: true, limit: 5000)
            grid.exportPlace = { [weak self] in self?.exportPlace(nil) ?? .init() }
            grid.rowActions = [("Kill", { [weak self] in Task { await self?.killSelectedProcesses() } })]
            processGrid = grid
        }
        grid.resultRowCount = rows.rows.count
        await grid.reload()
        pick(ids)
    }

    private func pick(_ ids: Set<String>) {
        guard let grid = processGrid, let column = processes?.idColumn else { return }
        grid.selectedRows = IndexSet((0..<grid.displayRowCount).filter { ids.contains(grid.displayValue(row: $0, column: column)?.copyText ?? "") })
    }

    private var allProcessDatabases: [String] {
        guard let table = processes, let column = table.databaseColumn else { return [] }
        return Array(Set(table.rows.map { $0[column] }.filter { !$0.isEmpty })).sorted()
    }

    /// The databases that have sessions, narrowed by the search field.
    public var processDatabases: [String] {
        let query = processDatabaseSearch.trimmingCharacters(in: .whitespaces)
        return query.isEmpty ? allProcessDatabases : allProcessDatabases.filter { $0.localizedCaseInsensitiveContains(query) }
    }

    /// The rows on screen: all of them, or those of the database picked on the left.
    public var visibleProcesses: [[String]] {
        guard let table = processes else { return [] }
        guard let picked = processDatabase, let column = table.databaseColumn else { return table.rows }
        return table.rows.filter { $0[column] == picked }
    }

    public func processID(of row: [String]) -> String {
        guard let table = processes, table.idColumn < row.count else { return "" }
        return row[table.idColumn]
    }

    /// Picks one session; `adding` adds it to the picked ones or takes it out.
    public func pickProcess(_ id: String, adding: Bool = false) {
        pick(adding ? selectedProcesses.symmetricDifference([id]) : [id])
    }

    public func pickDatabaseOfProcesses(_ name: String?) async {
        let picked = selectedProcesses
        processDatabase = name
        await showProcesses(picking: picked)
    }

    /// "Kill": stops the picked sessions, then reads the list again.
    public func killSelectedProcesses() async {
        guard let lister = processLister, !isKillingProcesses else { return }
        let ids = visibleProcesses.map { processID(of: $0) }.filter { selectedProcesses.contains($0) }
        guard !ids.isEmpty else {
            processProblem = "Pick the sessions to stop first."
            return
        }
        isKillingProcesses = true
        defer { isKillingProcesses = false }
        let statements = ids.map { lister.killStatement(for: $0) }
        if SafeGate.asks(connection.safeMode, for: statements) {
            // One sheet at a time: the list steps aside for the question.
            showsProcesses = false
            let goOn = await confirmSending(statements)
            showsProcesses = true
            guard goOn else { return }
        }
        var failures: [String] = []
        for id in ids {
            do {
                try await lister.killProcess(id: id)
                log("\(lister.killStatement(for: id)) -- stopped")
            } catch {
                failures.append("\(id): \(error.localizedDescription)")
            }
        }
        processGrid?.selectedRows = []
        await loadProcesses()
        if !failures.isEmpty {
            processProblem = failures.count == 1 ? "Could not stop session \(failures[0])" : "Could not stop \(failures.count) sessions. \(failures.joined(separator: "; "))"
        }
    }
}

/// The sheet "Running queries".
struct ProcessListView: View {
    @Bindable var model: WorkspaceModel
    let style: AppStyle

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Running queries")
                    .font(.headline)
                    .uiID("processes.title", text: "Running queries")
                if model.isLoadingProcesses || model.isKillingProcesses {
                    ProgressView().controlSize(.small)
                }
                Spacer()
                Text(countText)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .uiID("processes.count", text: countText)
            }
            HStack(alignment: .top, spacing: 12) {
                if model.processes?.databaseColumn != nil {
                    databases
                        .frame(width: 150)
                }
                grid
            }
            if let problem = model.processProblem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .uiID("processes.problem", text: problem)
            }
            HStack {
                Button("Refresh") { Task { await model.loadProcesses() } }
                    .keyboardShortcut("r", modifiers: .command)
                    .disabled(model.isLoadingProcesses)
                    .help("Read the list again (⌘R)")
                    .uiID("processes.refresh")
                Spacer()
                Button("Kill", role: .destructive) { Task { await model.killSelectedProcesses() } }
                    .disabled(model.selectedProcesses.isEmpty || model.isKillingProcesses)
                    .help(model.selectedProcesses.isEmpty ? "Pick a session first" : "Stop the picked sessions")
                    .uiID("processes.kill")
                Button("Dismiss") {
                    // Esc closes Quick Look first, and the list when pressed again.
                    if model.processGrid?.closePopover() == true { return }
                    model.showsProcesses = false
                }
                    .keyboardShortcut(.cancelAction)
                    .uiID("processes.dismiss")
            }
        }
        .padding(18)
        .frame(width: 980, height: 500)
    }

    private var countText: String {
        let count = model.visibleProcesses.count
        return count == 1 ? "1 session" : "\(count) sessions"
    }

    private var databases: some View {
        VStack(spacing: 6) {
            TextField("Search for database...", text: $model.processDatabaseSearch)
                .textFieldStyle(.roundedBorder)
                .uiID("processes.search")
            ScrollView {
                LazyVStack(spacing: 1) {
                    databaseRow(nil)
                    ForEach(model.processDatabases, id: \.self) { databaseRow($0) }
                }
            }
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
            .uiID("processes.databases", text: model.processDatabases.joined(separator: ", "))
        }
    }

    private func databaseRow(_ name: String?) -> some View {
        let picked = model.processDatabase == name
        return Button {
            Task { await model.pickDatabaseOfProcesses(name) }
        } label: {
            Label(name ?? "All databases", systemImage: name == nil ? "square.stack.3d.up" : "cylinder")
                .font(.callout)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(picked ? Color.accentColor.opacity(0.25) : .clear, in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .uiID("processes.database.\(name ?? "*")", text: picked ? "picked" : "")
    }

    @ViewBuilder private var grid: some View {
        Group {
            if let grid = model.processGrid {
                TableContentView(model: grid, style: style)
                    .id(ObjectIdentifier(grid))
            } else {
                Color.clear
            }
        }
        .overlay {
            if model.visibleProcesses.isEmpty, model.processes != nil, !model.isLoadingProcesses, model.processProblem == nil {
                let text = model.processDatabase == nil ? "No other session is connected" : "No session uses this database now"
                Text(text)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .uiID("processes.empty", text: text)
            }
        }
        .background(style.background.color)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .uiID("processes.ids", text: model.visibleProcesses.map { model.processID(of: $0) }.joined(separator: ", "))
    }
}
