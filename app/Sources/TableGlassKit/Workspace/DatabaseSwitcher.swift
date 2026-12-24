import AppKit
import SwiftUI

public struct DatabaseEntry: Equatable, Sendable, Identifiable {
    public let name: String
    /// The database this workspace is on.
    public let isCurrent: Bool
    /// A word about it, such as "12 keys".
    public let detail: String?
    public var id: String { name }

    public init(name: String, isCurrent: Bool = false, detail: String? = nil) {
        self.name = name
        self.isCurrent = isCurrent
        self.detail = detail
    }
}

/// What the database switcher needs from a server.
public protocol DatabaseSwitching: Sendable {
    func listDatabases() async throws -> [DatabaseEntry]
    /// Whether databases can be made and dropped from here.
    var managesDatabases: Bool { get }
    func createDatabase(named name: String) async throws
    func dropDatabase(named name: String) async throws
    /// How making and dropping read, for the question before it.
    func databaseStatement(creating: Bool, _ name: String) -> String
    /// What to know about a new database.
    var newDatabaseNote: String { get }
}

extension DatabaseSwitching {
    public func databaseStatement(creating: Bool, _ name: String) -> String { "\(creating ? "CREATE" : "DROP") DATABASE \(name)" }
    public var newDatabaseNote: String { "It is made with the server's own encoding and collation." }
}

extension WorkspaceModel {
    var switcher: DatabaseSwitching? { backend as? DatabaseSwitching }

    /// Whether this server has databases to choose from.
    public var switchesDatabases: Bool { link == .connected && switcher != nil }
    public var managesDatabases: Bool { switcher?.managesDatabases == true }

    public var visibleDatabases: [DatabaseEntry] {
        let query = databaseSearch.trimmingCharacters(in: .whitespaces)
        return query.isEmpty ? databases : databases.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }

    /// ⌘K: shows the databases of the server.
    public func openDatabasePicker() {
        guard switchesDatabases else { return }
        databaseSearch = ""
        databaseProblem = nil
        newDatabaseName = nil
        dropTarget = nil
        showsDatabases = true
        Task { await loadDatabases() }
    }

    public func loadDatabases() async {
        guard let switcher else { return }
        isLoadingDatabases = true
        defer { isLoadingDatabases = false }
        do {
            databases = try await switcher.listDatabases()
            if selectedDatabase == nil || !databases.contains(where: { $0.name == selectedDatabase }) {
                selectedDatabase = databases.first { $0.isCurrent }?.name ?? databases.first?.name
            }
        } catch {
            databaseProblem = error.localizedDescription
        }
    }

    /// Moves the picked line up or down among the lines on screen.
    public func moveDatabaseSelection(by step: Int) {
        let shown = visibleDatabases
        guard !shown.isEmpty else { return }
        let index = shown.firstIndex { $0.name == selectedDatabase } ?? (step > 0 ? -1 : shown.count)
        selectedDatabase = shown[min(max(index + step, 0), shown.count - 1)].name
    }

    /// Open: the workspace goes on with the chosen database.
    public func openSelectedDatabase() async {
        // With a search typed, Return opens the first match.
        let shown = visibleDatabases
        guard let name = shown.first(where: { $0.name == selectedDatabase })?.name ?? shown.first?.name else { return }
        await switchDatabase(to: name)
    }

    public func switchDatabase(to name: String) async {
        if databases.first(where: { $0.name == name })?.isCurrent == true {
            showsDatabases = false
            return
        }
        if tabs.contains(where: \.hasPendingChanges) || hasPendingItemOperations {
            databaseProblem = "Commit or discard the changes that wait in this workspace first."
            return
        }
        showsDatabases = false
        // The tables of the old database are not in the new one; editors stay.
        for tab in tabs where tab.kind != .query && tab.kind != .empty {
            closeTab(tab.id, discardingChanges: true)
        }
        openedDatabase = name
        shownSchema = nil
        await connect()
    }

    public func createDatabase() async {
        guard let switcher, let typed = newDatabaseName else { return }
        let name = typed.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else {
            databaseProblem = "The database needs a name."
            return
        }
        guard !isChangingDatabases else { return }
        isChangingDatabases = true
        defer { isChangingDatabases = false }
        showsDatabases = false
        let goOn = await confirmSending([switcher.databaseStatement(creating: true, name)])
        showsDatabases = true
        guard goOn else { return }
        do {
            try await switcher.createDatabase(named: name)
        } catch {
            databaseProblem = error.localizedDescription
            return
        }
        log("-- Created the database \(name)")
        databaseProblem = nil
        newDatabaseName = nil
        await loadDatabases()
        selectedDatabase = name
    }

    /// Drop asks for the name to be typed, then drops.
    public func askDrop(_ name: String) {
        guard managesDatabases else { return }
        if databases.first(where: { $0.name == name })?.isCurrent == true {
            databaseProblem = "\"\(name)\" is the database this workspace is on. Open another one first, then drop it."
            return
        }
        databaseProblem = nil
        dropConfirmText = ""
        dropTarget = name
    }

    public func dropDatabase() async {
        guard let switcher, let name = dropTarget, dropConfirmText == name, !isChangingDatabases else { return }
        isChangingDatabases = true
        defer { isChangingDatabases = false }
        showsDatabases = false
        let goOn = await confirmSending([switcher.databaseStatement(creating: false, name)])
        showsDatabases = true
        guard goOn else { return }
        do {
            try await switcher.dropDatabase(named: name)
        } catch {
            databaseProblem = error.localizedDescription
            dropTarget = nil
            return
        }
        log("-- Dropped the database \(name)")
        dropTarget = nil
        databaseProblem = nil
        await loadDatabases()
    }
}

/// The sheet of ⌘K: the databases of the server, with a search field.
struct DatabaseSwitcherView: View {
    @Bindable var model: WorkspaceModel
    @FocusState private var searchFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let name = model.dropTarget {
                dropForm(name)
            } else if model.newDatabaseName != nil {
                newForm
            } else {
                list
            }
        }
        .padding(16)
        .frame(width: 440, height: 420)
    }

    @ViewBuilder private var problem: some View {
        if let text = model.databaseProblem {
            Label(text, systemImage: "exclamationmark.triangle.fill")
                .font(.callout)
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .uiID("databases.problem", text: text)
        }
    }

    @ViewBuilder private var list: some View {
        Text("Open a database")
            .font(.headline)
        TextField("Search for database...", text: $model.databaseSearch)
            .textFieldStyle(.roundedBorder)
            .focused($searchFocused)
            .onSubmit { Task { await model.openSelectedDatabase() } }
            .onKeyPress(.downArrow) { model.moveDatabaseSelection(by: 1); return .handled }
            .onKeyPress(.upArrow) { model.moveDatabaseSelection(by: -1); return .handled }
            .onAppear { searchFocused = true }
            .uiID("databases.search")
        let shown = model.visibleDatabases
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 1) {
                    ForEach(shown) { database in
                        let picked = database.name == model.selectedDatabase
                        HStack(spacing: 8) {
                            Image(systemName: "cylinder")
                                .foregroundStyle(picked ? Color.white : Color.secondary)
                            Text(database.name)
                                .lineLimit(1)
                            if let detail = database.detail {
                                Text(detail)
                                    .font(.caption)
                                    .foregroundStyle(picked ? .white.opacity(0.85) : .secondary)
                            }
                            Spacer()
                            if database.isCurrent {
                                Text("open now")
                                    .font(.caption)
                                    .foregroundStyle(picked ? .white.opacity(0.85) : .secondary)
                            }
                        }
                        .foregroundStyle(picked ? .white : .primary)
                        .padding(.horizontal, 8)
                        .frame(height: 26)
                        .background(picked ? Color.accentColor : .clear, in: RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                        .onTapGesture(count: 2) { Task { await model.switchDatabase(to: database.name) } }
                        .simultaneousGesture(TapGesture().onEnded { model.selectedDatabase = database.name })
                        .contextMenu {
                            Button("Open") { Task { await model.switchDatabase(to: database.name) } }
                            Button("Copy name") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(database.name, forType: .string)
                            }
                            if model.managesDatabases {
                                Divider()
                                Button("New...") { model.newDatabaseName = "" }
                                Button("Drop...") { model.askDrop(database.name) }
                            }
                        }
                        .id(database.name)
                        .uiID("database.\(database.name)", text: [picked ? "picked" : database.isCurrent ? "current" : "", database.detail ?? ""].filter { !$0.isEmpty }.joined(separator: " "))
                    }
                }
                .padding(4)
            }
            .onChange(of: model.selectedDatabase) { _, name in
                if let name { proxy.scrollTo(name) }
            }
        }
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
        .overlay {
            if model.isLoadingDatabases, model.databases.isEmpty {
                ProgressView().controlSize(.small)
            } else if shown.isEmpty {
                let text = model.databases.isEmpty ? "No databases" : "No database has \"\(model.databaseSearch)\" in its name"
                Text(text)
                    .foregroundStyle(.secondary)
                    .uiID("databases.empty", text: text)
            }
        }
        problem
        HStack {
            if model.managesDatabases {
                Button("New...") {
                    model.databaseProblem = nil
                    model.newDatabaseName = ""
                }
                .uiID("databases.new")
            }
            Spacer()
            Button("Cancel") { model.showsDatabases = false }
                .keyboardShortcut(.cancelAction)
                .uiID("databases.cancel")
            Button("Open") { Task { await model.openSelectedDatabase() } }
                .keyboardShortcut(.defaultAction)
                .disabled(shown.isEmpty)
                .uiID("databases.open")
        }
    }

    @ViewBuilder private var newForm: some View {
        Text("New Database")
            .font(.headline)
        HStack {
            Text("Name")
            TextField("Name", text: Binding(get: { model.newDatabaseName ?? "" }, set: { model.newDatabaseName = $0 }))
                .textFieldStyle(.roundedBorder)
                .onSubmit { Task { await model.createDatabase() } }
                .uiID("databases.newName")
        }
        Text(model.switcher?.newDatabaseNote ?? "")
            .font(.callout)
            .foregroundStyle(.secondary)
        problem
        Spacer()
        HStack {
            Spacer()
            Button("Cancel") {
                model.databaseProblem = nil
                model.newDatabaseName = nil
            }
            .keyboardShortcut(.cancelAction)
            .uiID("databases.newCancel")
            if model.isChangingDatabases { ProgressView().controlSize(.small) }
            Button("Create") { Task { await model.createDatabase() } }
                .keyboardShortcut(.defaultAction)
                .disabled(model.isChangingDatabases)
                .uiID("databases.create")
        }
    }

    @ViewBuilder private func dropForm(_ name: String) -> some View {
        Text("Drop the database \"\(name)\"?")
            .font(.headline)
        Text("Everything in it is deleted for good. This cannot be undone. Type the name of the database to confirm.")
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        TextField(name, text: $model.dropConfirmText)
            .textFieldStyle(.roundedBorder)
            .uiID("databases.dropName")
        problem
        Spacer()
        HStack {
            Spacer()
            Button("Cancel") { model.dropTarget = nil }
                .keyboardShortcut(.cancelAction)
                .uiID("databases.dropCancel")
            if model.isChangingDatabases { ProgressView().controlSize(.small) }
            Button("Drop", role: .destructive) { Task { await model.dropDatabase() } }
                .disabled(model.dropConfirmText != name || model.isChangingDatabases)
                .uiID("databases.drop")
        }
    }
}
