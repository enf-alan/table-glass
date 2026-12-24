import SwiftUI

public struct SchemaEntry: Equatable, Sendable {
    public let name: String
    /// The schema the connection starts in.
    public let isDefault: Bool

    public init(name: String, isDefault: Bool) {
        self.name = name
        self.isDefault = isDefault
    }
}

/// A database that keeps its items in schemas (PostgreSQL).
public protocol SchemaListing: Sendable {
    var hasSchemas: Bool { get }
    func listSchemas(includingSystem: Bool) async throws -> [SchemaEntry]
    /// Makes this the schema that names without one mean; `nil` goes back to the connection's own.
    func useSchema(_ name: String?) async throws
    func createSchemaStatement(_ name: String) -> String
    func createSchema(named name: String) async throws
    /// The items of one schema, whichever is in use.
    func loadItems(inSchema name: String) async throws -> [SidebarSection]
}

extension WorkspaceModel {
    var schemaLister: SchemaListing? { (backend as? SchemaListing).flatMap { $0.hasSchemas ? $0 : nil } }
    public var hasSchemas: Bool { link == .connected && schemaLister != nil }

    /// The schema the list shows, and that names without a schema mean.
    public var currentSchema: String? { shownSchema ?? schemas.first(where: \.isDefault)?.name ?? sections.flatMap(\.items).first?.schema }

    /// Reads the names of the schemas; the popup under the list offers them.
    func loadSchemas() async {
        guard let lister = schemaLister else {
            schemas = []
            return
        }
        let system = SidebarSettings.shared.loadsSystemSchemas || connection.options.contains(SavedConnection.Option.loadSystemSchemas)
        guard let read = try? await lister.listSchemas(includingSystem: system) else { return }
        // The start schema is the one that was in use before another was chosen.
        let start = schemas.first(where: \.isDefault)?.name ?? read.first(where: \.isDefault)?.name
        schemas = read.map { SchemaEntry(name: $0.name, isDefault: $0.name == start) }
    }

    /// The popup under the item list: shows that schema.
    public func showSchema(_ name: String) async {
        guard let lister = schemaLister, name != currentSchema else { return }
        do {
            try await lister.useSchema(schemas.first { $0.name == name }?.isDefault == true ? nil : name)
        } catch {
            itemProblem = error.localizedDescription
            return
        }
        // What was marked in the other schema is not carried along unseen.
        discardItemOperations()
        shownSchema = schemas.first { $0.name == name }?.isDefault == true ? nil : name
        selectedItemIDs = []
        if let known = otherSchemas[name] { showItems(known) }
        await reloadItems()
    }

    /// Unless they are loaded when opened, the items of the other schemas are read too: the editor
    /// then suggests them behind "schema.", and changing the schema shows them at once.
    func loadOtherSchemas() {
        schemaLoad?.cancel()
        guard let lister = schemaLister, !SidebarSettings.shared.lazyLoadsSchemas, !loadsLazily else {
            otherSchemas = [:]
            return
        }
        let names = schemas.map(\.name).filter { $0 != currentSchema }
        schemaLoad = Task { [weak self] in
            for name in names {
                guard !Task.isCancelled, let read = try? await lister.loadItems(inSchema: name), !Task.isCancelled else { continue }
                self?.otherSchemas[name] = read
            }
        }
    }

    /// "New Schema...": OK in its window.
    public func createSchema() async {
        guard let lister = schemaLister else { return }
        let name = newSchemaName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else {
            newSchemaProblem = "The schema needs a name."
            return
        }
        showsNewSchema = false
        guard await confirmSending([lister.createSchemaStatement(name)]) else { return }
        do {
            try await lister.createSchema(named: name)
        } catch {
            newSchemaProblem = error.localizedDescription
            showsNewSchema = true
            return
        }
        log("-- Created the schema \(name)")
        await loadSchemas()
        await showSchema(name)
    }

    public func askNewSchema() {
        newSchemaName = ""
        newSchemaProblem = nil
        showsNewSchema = true
    }

    // MARK: Columns under a table

    public func toggleColumns(of item: SidebarItem) {
        if expandedItems.remove(item.id) == nil {
            expandedItems.insert(item.id)
            guard tableColumns[item.id] == nil, let browser = backend?.browser else { return }
            Task {
                do {
                    tableColumns[item.id] = try await browser.columnInfo(table: item.name, schema: item.schema)
                } catch {
                    expandedItems.remove(item.id)
                    itemProblem = error.localizedDescription
                }
            }
        }
    }

    /// The columns shown under the item, in the chosen order.
    public func columns(under item: SidebarItem) -> [GridColumnInfo] {
        let columns = tableColumns[item.id] ?? []
        return SidebarSettings.shared.sortsColumnsByName
            ? columns.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending } : columns
    }

    // MARK: Recently opened items

    private static let recentKey = "sidebar.recentItems"
    static let recentLimit = 5

    /// The items opened last, newest first; those that are gone are left out.
    public var recentItems: [SidebarItem] {
        guard SidebarSettings.shared.showsRecent, sidebarSearch.isEmpty else { return [] }
        let items = Dictionary(sections.flatMap(\.items).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return Array(recentIDs.compactMap { items[$0] }.prefix(Self.recentLimit))
    }

    /// The list changes a moment later, so that its rows do not move between the two clicks of a double-click.
    func noteOpened(_ item: SidebarItem) {
        // One timer for all that wait, so they are added in the order they were opened.
        waitingRecent.append((localListsPlace, item))
        recentTask?.cancel()
        recentTask = Task {
            try? await Task.sleep(for: .seconds(recentDelay))
            guard !Task.isCancelled else { return }
            let opened = waitingRecent
            waitingRecent = []
            for (place, item) in opened where place == localListsPlace { addRecent(item) }
        }
    }

    private func addRecent(_ item: SidebarItem) {
        recentIDs.removeAll { $0 == item.id }
        recentIDs.insert(item.id, at: 0)
        // A few more than are shown, as some may be deleted.
        if recentIDs.count > 20 { recentIDs.removeLast(recentIDs.count - 20) }
        var all = pinDefaults.dictionary(forKey: Self.recentKey) as? [String: [String]] ?? [:]
        all[localListsPlace] = recentIDs
        pinDefaults.set(all, forKey: Self.recentKey)
    }

    func loadRecent() {
        recentIDs = (pinDefaults.dictionary(forKey: Self.recentKey) as? [String: [String]])?[localListsPlace] ?? []
    }

    // MARK: The search field

    /// What the sidebar's search field looks for, with the options of its menu.
    public var sidebarFilter: TextSearch {
        var search = sidebarOptions
        search.text = sidebarSearch.trimmingCharacters(in: .whitespaces)
        // A long text has the letters of nearly anything in it, so the history is not searched loosely.
        if sidebarMode == .history { search.mode = .contains }
        return search
    }
}

/// The window behind "New Schema...".
struct NewSchemaSheet: View {
    @Bindable var model: WorkspaceModel
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("New Schema").font(.headline)
            TextField("Schema name", text: $model.newSchemaName)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onSubmit { Task { await model.createSchema() } }
                .uiID("schema.name")
            if let problem = model.newSchemaProblem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .uiID("schema.problem", text: problem)
            }
            HStack {
                Spacer()
                Button("Cancel") { model.showsNewSchema = false }
                    .keyboardShortcut(.cancelAction)
                    .uiID("schema.cancel")
                Button("Create") { Task { await model.createSchema() } }
                    .keyboardShortcut(.defaultAction)
                    .uiID("schema.create")
            }
        }
        .padding(18)
        .frame(width: 340)
        .onAppear { focused = true }
    }
}
