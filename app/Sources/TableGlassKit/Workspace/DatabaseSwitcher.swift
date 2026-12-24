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
    /// The encodings and collations a new database can have; `nil` where the engine has none.
    func newDatabaseChoices() async throws -> NewDatabaseChoices?
    func createStatement(_ name: String, encoding: String?, collation: String?) -> String
    func createDatabase(named name: String, encoding: String?, collation: String?) async throws
    var renamesDatabases: Bool { get }
    /// What renaming sends. Throws the reason when the database cannot be renamed.
    func renameStatements(_ name: String, to new: String) async throws -> [String]
    func renameDatabase(_ name: String, to new: String) async throws
}

public struct NewDatabaseChoices: Equatable, Sendable {
    public struct Encoding: Equatable, Sendable {
        public let name: String
        public let collations: [String]

        public init(name: String, collations: [String]) {
            self.name = name
            self.collations = collations
        }
    }

    public let encodings: [Encoding]
    /// The collations offered while the encoding is left to the server.
    public let collations: [String]

    public init(encodings: [Encoding], collations: [String]) {
        self.encodings = encodings
        self.collations = collations
    }

    public func collations(for encoding: String) -> [String] {
        encodings.first { $0.name == encoding }?.collations ?? collations
    }
}

extension DatabaseSwitching {
    public func databaseStatement(creating: Bool, _ name: String) -> String { "\(creating ? "CREATE" : "DROP") DATABASE \(name)" }
    public var newDatabaseNote: String { "It is made with the server's own encoding and collation." }
    public func newDatabaseChoices() async throws -> NewDatabaseChoices? { nil }
    public func createStatement(_ name: String, encoding: String?, collation: String?) -> String { databaseStatement(creating: true, name) }
    public func createDatabase(named name: String, encoding: String?, collation: String?) async throws { try await createDatabase(named: name) }
    public var renamesDatabases: Bool { false }
    public func renameStatements(_ name: String, to new: String) async throws -> [String] { [] }
    public func renameDatabase(_ name: String, to new: String) async throws {}
}

extension WorkspaceModel {
    var switcher: DatabaseSwitching? { backend as? DatabaseSwitching }

    /// Whether this server has databases to choose from.
    public var switchesDatabases: Bool { link == .connected && switcher != nil }
    public var managesDatabases: Bool { switcher?.managesDatabases == true }
    public var renamesDatabases: Bool { managesDatabases && switcher?.renamesDatabases == true }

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
        renameTarget = nil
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

    /// "Open in new Tab": the database in a workspace of its own, beside this one.
    public func openDatabaseInNewTab(_ name: String) async {
        guard let openBeside else { return }
        showsDatabases = false
        if let reason = await openBeside(name), !reason.isEmpty {
            databaseProblem = reason
            showsDatabases = true
        }
    }

    /// Shows the form for a new database, and reads what the server offers for it.
    public func askNewDatabase() {
        databaseProblem = nil
        newDatabaseName = ""
        newDatabaseEncoding = ""
        newDatabaseCollation = ""
        guard let switcher else { return }
        Task { newDatabaseChoices = (try? await switcher.newDatabaseChoices()) ?? nil }
    }

    public func askRename(_ name: String) {
        guard renamesDatabases else { return }
        if databases.first(where: { $0.name == name })?.isCurrent == true {
            databaseProblem = "\"\(name)\" is the database this workspace is on. Open another one first, then rename it."
            return
        }
        databaseProblem = nil
        renameText = name
        renameTarget = name
    }

    public func renameDatabase() async {
        guard let switcher, let old = renameTarget, !isChangingDatabases else { return }
        let new = renameText.trimmingCharacters(in: .whitespaces)
        guard !new.isEmpty else {
            databaseProblem = "The database needs a name."
            return
        }
        guard new != old else {
            renameTarget = nil
            return
        }
        guard !databases.contains(where: { $0.name == new }) else {
            databaseProblem = "There is already a database \"\(new)\"."
            return
        }
        isChangingDatabases = true
        defer { isChangingDatabases = false }
        do {
            let statements = try await switcher.renameStatements(old, to: new)
            showsDatabases = false
            let goOn = await confirmSending(statements)
            showsDatabases = true
            guard goOn else { return }
            try await switcher.renameDatabase(old, to: new)
        } catch {
            databaseProblem = error.localizedDescription
            return
        }
        log("-- Renamed the database \(old) to \(new)")
        databaseProblem = nil
        renameTarget = nil
        await loadDatabases()
        selectedDatabase = new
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
        let encoding = newDatabaseEncoding.isEmpty ? nil : newDatabaseEncoding
        let collation = newDatabaseCollation.isEmpty ? nil : newDatabaseCollation
        let goOn = await confirmSending([switcher.createStatement(name, encoding: encoding, collation: collation)])
        showsDatabases = true
        guard goOn else { return }
        do {
            try await switcher.createDatabase(named: name, encoding: encoding, collation: collation)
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
            } else if let name = model.renameTarget {
                renameForm(name)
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
                            Button("Open in current Tab") { Task { await model.switchDatabase(to: database.name) } }
                            Button("Open in new Tab") { Task { await model.openDatabaseInNewTab(database.name) } }
                                .disabled(model.openBeside == nil)
                            Divider()
                            Button("Copy name") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(database.name, forType: .string)
                            }
                            if model.managesDatabases {
                                Divider()
                                Button("New...") { model.askNewDatabase() }
                                if model.renamesDatabases { Button("Rename...") { model.askRename(database.name) } }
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
                Button("New...") { model.askNewDatabase() }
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
        if let choices = model.newDatabaseChoices {
            Picker("Encoding", selection: Binding(get: { model.newDatabaseEncoding }, set: {
                model.newDatabaseEncoding = $0
                if !choices.collations(for: $0).contains(model.newDatabaseCollation) { model.newDatabaseCollation = "" }
            })) {
                Text("Default").tag("")
                ForEach(choices.encodings, id: \.name) { Text($0.name).tag($0.name) }
            }
            .uiID("databases.encoding")
            Picker("Collation", selection: $model.newDatabaseCollation) {
                Text("Default").tag("")
                ForEach(choices.collations(for: model.newDatabaseEncoding), id: \.self) { Text($0).tag($0) }
            }
            .uiID("databases.collation")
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

    @ViewBuilder private func renameForm(_ name: String) -> some View {
        Text("Rename the database \"\(name)\"")
            .font(.headline)
        HStack {
            Text("New name")
            TextField(name, text: $model.renameText)
                .textFieldStyle(.roundedBorder)
                .onSubmit { Task { await model.renameDatabase() } }
                .uiID("databases.renameText")
        }
        problem
        Spacer()
        HStack {
            Spacer()
            Button("Cancel") {
                model.databaseProblem = nil
                model.renameTarget = nil
            }
            .keyboardShortcut(.cancelAction)
            .uiID("databases.renameCancel")
            if model.isChangingDatabases { ProgressView().controlSize(.small) }
            Button("Rename") { Task { await model.renameDatabase() } }
                .keyboardShortcut(.defaultAction)
                .disabled(model.isChangingDatabases)
                .uiID("databases.rename")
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
