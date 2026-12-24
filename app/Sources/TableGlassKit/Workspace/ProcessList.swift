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
        selectedProcesses = []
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
            processes = table
            processProblem = nil
            // Sessions that ended are no longer picked.
            let alive = Set(table.rows.map { $0[table.idColumn] })
            selectedProcesses = selectedProcesses.intersection(alive)
            if let picked = processDatabase, !allProcessDatabases.contains(picked) { processDatabase = nil }
        } catch {
            processProblem = error.localizedDescription
        }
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

    /// A click picks one row; with ⌘ it adds the row to the picked ones or takes it out.
    public func pickProcess(_ id: String, adding: Bool = false) {
        if adding {
            selectedProcesses.formSymmetricDifference([id])
        } else {
            selectedProcesses = [id]
        }
    }

    public func pickDatabaseOfProcesses(_ name: String?) {
        processDatabase = name
        let shown = Set(visibleProcesses.map { processID(of: $0) })
        selectedProcesses = selectedProcesses.intersection(shown)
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
        selectedProcesses = []
        await loadProcesses()
        if !failures.isEmpty {
            processProblem = failures.count == 1 ? "Could not stop session \(failures[0])" : "Could not stop \(failures.count) sessions. \(failures.joined(separator: "; "))"
        }
    }
}

/// The sheet "Running queries".
struct ProcessListView: View {
    @Bindable var model: WorkspaceModel

    private func width(of column: String) -> CGFloat? {
        switch column.lowercased() {
        case "pid", "id": 64
        case "user": 96
        case "host", "client": 118
        case "database", "db": 104
        case "command": 76
        case "time", "seconds": 64
        case "state": 84
        default: nil
        }
    }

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
                Button("Dismiss") { model.showsProcesses = false }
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
            model.pickDatabaseOfProcesses(name)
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

    private var grid: some View {
        let columns = model.processes?.columns ?? []
        return VStack(spacing: 0) {
            HStack(spacing: 0) {
                ForEach(Array(columns.enumerated()), id: \.offset) { _, column in
                    cell(column, width(of: column))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(height: 24)
            .background(Color.primary.opacity(0.05))
            Divider()
            ScrollView {
                LazyVStack(spacing: 0) {
                    // Each session keeps its line while the list changes around it.
                    ForEach(model.visibleProcesses, id: \.self) { row in
                        line(row, columns: columns)
                        Divider().opacity(0.5)
                    }
                }
            }
            .overlay {
                if model.visibleProcesses.isEmpty, !model.isLoadingProcesses, model.processProblem == nil {
                    let text = model.processDatabase == nil ? "No other session is connected" : "No session uses this database now"
                    Text(text)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .uiID("processes.empty", text: text)
                }
            }
        }
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .uiID("processes.ids", text: model.visibleProcesses.map { model.processID(of: $0) }.joined(separator: ", "))
    }

    private func line(_ row: [String], columns: [String]) -> some View {
        let id = model.processID(of: row)
        let picked = model.selectedProcesses.contains(id)
        let last = row.last ?? ""
        return HStack(spacing: 0) {
            ForEach(Array(row.enumerated()), id: \.offset) { position, value in
                cell(value, position < columns.count ? width(of: columns[position]) : nil)
                    .font(.system(.callout, design: position == row.count - 1 ? .monospaced : .default))
            }
        }
        .frame(height: 26)
        .background(picked ? Color.accentColor.opacity(0.25) : .clear)
        .contentShape(Rectangle())
        .onTapGesture { model.pickProcess(id, adding: NSEvent.modifierFlags.contains(.command)) }
        .help(last)
        .uiID("processes.row.\(id)", text: "\(picked ? "picked" : "open") \(row.joined(separator: " | "))")
        .contextMenu {
            Button("Copy Query") { copy(last) }
            Button("Copy Row") { copy(row.joined(separator: "\t")) }
            Divider()
            Button("Kill") {
                model.pickProcess(id)
                Task { await model.killSelectedProcesses() }
            }
        }
    }

    private func cell(_ text: String, _ width: CGFloat?) -> some View {
        Text(text.replacingOccurrences(of: "\n", with: " "))
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(.horizontal, 8)
            .frame(width: width, alignment: .leading)
            .frame(maxWidth: width == nil ? .infinity : nil, alignment: .leading)
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
