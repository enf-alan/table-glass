import Foundation
import Observation

/// One tab of a workspace window.
public struct WorkspaceTab: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// A new tab with nothing opened in it yet.
        case empty
        /// A SQL editor.
        case query
        /// A table, view or other item of the database.
        case item(name: String)
    }

    public let id: UUID
    public var kind: Kind
    /// The name the user gave the tab with "Rename Tab"; `nil` shows the standard title.
    public var customName: String?
    /// True while the tab holds changes that are not committed yet.
    public var hasPendingChanges = false

    public init(id: UUID = UUID(), kind: Kind, customName: String? = nil) {
        self.id = id
        self.kind = kind
        self.customName = customName
    }

    public var title: String {
        if let customName, !customName.isEmpty { return customName }
        switch kind {
        case .empty: return "New Tab"
        case .query: return "SQL Query"
        case .item(let name): return name
        }
    }
}

/// One line of the console log.
public struct ConsoleEntry: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let time: Date
    public let text: String

    public init(id: UUID = UUID(), time: Date = Date(), text: String) {
        self.id = id
        self.time = time
        self.text = text
    }
}

/// Which list the left sidebar shows.
public enum SidebarMode: String, CaseIterable, Sendable {
    case items
    case queries
    case history

    public var label: String {
        switch self {
        case .items: "Items"
        case .queries: "Queries"
        case .history: "History"
        }
    }
}

/// The state of the link to the server.
public enum WorkspaceLink: Equatable, Sendable {
    case notConnected
    case connecting
    case connected
    case failed(String)
}

/// One entry of the item list: a table, view, function, key or database.
public struct SidebarItem: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case table, view, function, key, database
    }

    public let name: String
    public let kind: Kind
    /// The title of the section the item is listed under.
    public let group: String
    /// The schema the item is in, where the engine has schemas.
    public let schema: String?

    public var id: String { group + "/" + name }

    public init(name: String, kind: Kind, group: String, schema: String? = nil) {
        self.name = name
        self.kind = kind
        self.group = group
        self.schema = schema
    }

    /// Whether the item has rows to show in the data grid.
    public var hasRows: Bool { kind == .table || kind == .view }
}

public struct SidebarSection: Identifiable, Equatable, Sendable {
    public let title: String
    public var items: [SidebarItem]

    public var id: String { title }

    public init(title: String, items: [SidebarItem]) {
        self.title = title
        self.items = items
    }
}

/// An open connection, whatever its engine.
public protocol WorkspaceBackend: Sendable {
    /// A line such as "PostgreSQL 18.1".
    func serverVersion() async throws -> String
    /// The item list, in sections ("Tables", "Views", ...).
    func loadItems() async throws -> [SidebarSection]
    func disconnect() async
    /// Reads table rows; `nil` for engines whose screens are not tables of rows.
    var browser: TableBrowsing? { get }
    /// Runs SQL from the editor; `nil` for engines that have no SQL.
    var runner: QueryRunning? { get }
}

extension WorkspaceBackend {
    public var browser: TableBrowsing? { nil }
    public var runner: QueryRunning? { nil }
}

/// Opens connections for workspace windows.
public protocol WorkspaceConnector: Sendable {
    func open(_ connection: SavedConnection) async throws -> WorkspaceBackend
}

/// The state of one workspace window: its connection, tabs and panels.
@MainActor
@Observable
public final class WorkspaceModel {
    public private(set) var connection: SavedConnection
    public var link: WorkspaceLink = .notConnected

    public private(set) var tabs: [WorkspaceTab] = [] {
        didSet {
            if tabs.map(\.id) != oldValue.map(\.id) { pruneGrids() }
            syncQueries()
        }
    }
    public private(set) var selectedTabID: UUID?

    /// The tab under the pointer, which shows its close button.
    public var hoveredTabID: UUID?

    public var showsSidebar = true
    public var showsConsole = false
    public var showsDetail = false
    public var sidebarMode: SidebarMode = .items
    public var sidebarSearch = ""
    /// Counts up each time the sidebar's search field should take the keyboard.
    public private(set) var sidebarSearchFocus = 0

    public private(set) var console: [ConsoleEntry] = []

    /// The tab being renamed and the text typed so far; `nil` when no rename is open.
    public var renaming: (id: UUID, text: String)?

    /// The item list of the open connection.
    public private(set) var sections: [SidebarSection] = []
    /// What the server said it is, such as "PostgreSQL 18.1"; empty while not connected.
    public private(set) var serverVersion = ""
    /// The item selected in the item list.
    public var selectedItemID: String?
    /// True while the item list is being read.
    public private(set) var isLoadingItems = false

    /// The data grid of each tab that shows a table or view.
    public private(set) var grids: [UUID: TableGridModel] = [:]
    /// The item each item tab shows, to open its grid again after a reconnect.
    @ObservationIgnored private var tabItems: [UUID: SidebarItem] = [:]

    /// The grid of the tab in front, if that tab shows rows.
    public var currentGrid: TableGridModel? {
        selectedTabID.flatMap { grids[$0] }
    }

    private func attachGrid(to tab: UUID, _ item: SidebarItem) {
        tabItems[tab] = item
        if item.hasRows, let browser = backend?.browser {
            let grid = TableGridModel(
                table: item.name, schema: item.schema, browser: browser,
                readOnlyReason: item.kind == .view ? "The rows of a view cannot be changed here. Change them in the tables the view reads from." : nil
            )
            grid.onPendingChanged = { [weak self] pending in
                guard let self, let index = self.tabs.firstIndex(where: { $0.id == tab }) else { return }
                self.tabs[index].hasPendingChanges = pending
            }
            grid.onFollow = { [weak self] reference, value in
                self?.openReference(reference, value: value, from: item)
            }
            grids[tab] = grid
        } else {
            grids[tab] = nil
        }
    }

    // MARK: SQL editor tabs

    /// The editors of the query tabs, kept while their tabs are open (also across a reconnect, so the text stays).
    public private(set) var queries: [UUID: QueryTabModel] = [:]

    /// Whether this kind of database takes SQL.
    public var runsSQL: Bool { backend?.runner != nil }

    /// One editor for every query tab; the editors of closed tabs are let go.
    private func syncQueries() {
        let wanted = Set(tabs.filter { $0.kind == .query }.map(\.id))
        guard wanted != Set(queries.keys) else { return }
        queries = queries.filter { wanted.contains($0.key) }
        for tab in wanted where queries[tab] == nil {
            let made = QueryTabModel(runner: backend?.runner)
            made.onStatement = { [weak self] sql, outcome in
                self?.log("\(sql.replacingOccurrences(of: "\n", with: " ").prefix(400)) -- \(outcome)")
            }
            queries[tab] = made
        }
    }

    public var currentQuery: QueryTabModel? {
        selectedTabID.flatMap { queries[$0] }
    }

    /// Why a foreign key could not be followed; shown as an alert.
    public var followProblem: String?

    /// Opens the table a foreign key points at, in a new tab, filtered to the referenced row.
    public func openReference(_ reference: GridReference, value: GridValue, from source: SidebarItem) {
        let candidates = sections.flatMap(\.items).filter { $0.hasRows && $0.name == reference.table }
        // Same schema as the key says; without one, the schema of the table the key is in.
        guard let target = candidates.first(where: { $0.schema == (reference.schema ?? source.schema) }) ?? candidates.first else {
            followProblem = "The table \"\(reference.table)\" is not in the list of this database."
            return
        }
        newTab(.item(name: target.name))
        guard let tab = selectedTabID else { return }
        attachGrid(to: tab, target)
        grids[tab]?.presetFilter(column: reference.column, value: value)
    }

    /// Forgets the grids of tabs that are gone or no longer show an item.
    private func pruneGrids() {
        let itemTabs = Set(tabs.filter { if case .item = $0.kind { true } else { false } }.map(\.id))
        grids = grids.filter { itemTabs.contains($0.key) }

        tabItems = tabItems.filter { itemTabs.contains($0.key) }
    }

    @ObservationIgnored private let connector: WorkspaceConnector?
    @ObservationIgnored private var backend: WorkspaceBackend? {
        // The editors run on the connection of the moment.
        didSet { for query in queries.values { query.runner = backend?.runner } }
    }
    /// Counts connection attempts, so that a slow old one cannot overwrite a newer one.
    @ObservationIgnored private var attempt = 0

    /// Saves a changed connection (its safe mode, its look) to the connection list.
    @ObservationIgnored public var persist: @MainActor (SavedConnection) -> Void = { _ in }

    public init(connection: SavedConnection, connector: WorkspaceConnector? = nil) {
        self.connection = connection
        self.connector = connector
    }

    // MARK: The link to the server

    public var canConnect: Bool { connector != nil }

    /// Opens the connection and reads the item list.
    public func connect() async {
        guard let connector else {
            link = .failed("This build cannot open connections.")
            return
        }
        attempt += 1
        let mine = attempt
        await backend?.disconnect()
        backend = nil
        link = .connecting
        do {
            let opened = try await connector.open(connection)
            guard mine == attempt else {
                await opened.disconnect()
                return
            }
            backend = opened
            serverVersion = (try? await opened.serverVersion()) ?? ""
            link = .connected
            // Tabs that were open before a reconnect read their rows over the new connection.
            for (tab, item) in tabItems { attachGrid(to: tab, item) }
            log("-- Connected to \(connection.title)\(serverVersion.isEmpty ? "" : " (\(serverVersion))")")
            await reloadItems()
        } catch {
            guard mine == attempt else { return }
            sections = []
            serverVersion = ""
            link = .failed(error.localizedDescription)
            log("-- Could not connect to \(connection.title): \(error.localizedDescription)")
        }
    }

    /// Reads the item list again.
    public func reloadItems() async {
        guard let backend, link == .connected else { return }
        let mine = attempt
        isLoadingItems = true
        defer { isLoadingItems = false }
        do {
            let loaded = try await backend.loadItems()
            guard mine == attempt else { return }
            sections = loaded
            if let selected = selectedItemID, !loaded.contains(where: { $0.items.contains { $0.id == selected } }) {
                selectedItemID = nil
            }
        } catch {
            guard mine == attempt else { return }
            log("-- Could not read the item list: \(error.localizedDescription)")
            lastProblem = "Could not read the item list: \(error.localizedDescription)"
        }
    }

    public func disconnect() async {
        attempt += 1
        let old = backend
        backend = nil
        grids = [:]
        sections = []
        serverVersion = ""
        selectedItemID = nil
        if link != .notConnected {
            link = .notConnected
            log("-- Disconnected from \(connection.title)")
        }
        await old?.disconnect()
    }

    /// A problem to show the user; `nil` once it has been shown and closed.
    public var lastProblem: String?

    /// The sections with only the items whose name contains the search text.
    public var visibleSections: [SidebarSection] {
        let query = sidebarSearch.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return sections }
        return sections.compactMap { section in
            let items = section.items.filter { $0.name.localizedCaseInsensitiveContains(query) }
            return items.isEmpty ? nil : SidebarSection(title: section.title, items: items)
        }
    }

    /// Shows an item. A plain click reuses the current tab when that is an empty
    /// tab or an item tab without pending changes; `inNewTab` always opens one.
    public func openItem(_ item: SidebarItem, inNewTab: Bool = false) {
        selectedItemID = item.id
        if let existing = tabs.first(where: { $0.kind == .item(name: item.name) }), !inNewTab {
            selectedTabID = existing.id
            return
        }
        if !inNewTab, let index = selectedIndex, !tabs[index].hasPendingChanges {
            switch tabs[index].kind {
            case .empty, .item:
                tabs[index].kind = .item(name: item.name)
                tabs[index].customName = nil
                attachGrid(to: tabs[index].id, item)
                return
            case .query:
                break
            }
        }
        if !inNewTab, let reusable = tabs.first(where: { $0.kind == .empty }) {
            if let index = tabs.firstIndex(where: { $0.id == reusable.id }) {
                tabs[index].kind = .item(name: item.name)
                selectedTabID = reusable.id
                attachGrid(to: reusable.id, item)
                return
            }
        }
        newTab(.item(name: item.name))
        if let id = selectedTabID {
            attachGrid(to: id, item)
        }
    }

    public var selectedTab: WorkspaceTab? {
        tabs.first { $0.id == selectedTabID }
    }

    public var selectedIndex: Int? {
        tabs.firstIndex { $0.id == selectedTabID }
    }

    // MARK: Tabs

    /// Opens a new tab after the current one and shows it.
    @discardableResult
    public func newTab(_ kind: WorkspaceTab.Kind = .query) -> UUID {
        let tab = WorkspaceTab(kind: kind)
        if let index = selectedIndex {
            tabs.insert(tab, at: index + 1)
        } else {
            tabs.append(tab)
        }
        selectedTabID = tab.id
        return tab.id
    }

    public func select(_ id: UUID) {
        if tabs.contains(where: { $0.id == id }) {
            selectedTabID = id
        }
    }

    /// Shows tab number `number`, counted from 1. Does nothing when there is no such tab.
    public func selectTab(number: Int) {
        guard tabs.indices.contains(number - 1) else { return }
        selectedTabID = tabs[number - 1].id
    }

    /// Shows the next tab; after the last one comes the first.
    public func selectNextTab() {
        step(by: 1)
    }

    public func selectPreviousTab() {
        step(by: -1)
    }

    private func step(by offset: Int) {
        guard let index = selectedIndex, tabs.count > 1 else { return }
        selectedTabID = tabs[(index + offset + tabs.count) % tabs.count].id
    }

    /// Closes a tab. The tab to its right is shown next, or the one to its left when it was the last.
    /// The tab whose close waits for the user's word, because it has changes that are not committed.
    public var closeToConfirm: UUID?

    /// Closes a tab; one with changes that are not committed asks first (`closeToConfirm`).
    public func closeTab(_ id: UUID, discardingChanges: Bool = false) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        if tabs[index].hasPendingChanges, !discardingChanges {
            selectedTabID = id
            closeToConfirm = id
            return
        }
        closeToConfirm = nil
        let wasSelected = selectedTabID == id
        tabs.remove(at: index)
        if wasSelected {
            selectedTabID = tabs.indices.contains(index) ? tabs[index].id : tabs.last?.id
        }
    }

    public func closeCurrentTab() {
        if let id = selectedTabID {
            closeTab(id)
        }
    }

    public func closeOtherTabs(than id: UUID) {
        guard tabs.contains(where: { $0.id == id }) else { return }
        tabs.removeAll { $0.id != id }
        selectedTabID = id
    }

    public func closeTabs(rightOf id: UUID) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        tabs.removeSubrange((index + 1)...)
        if selectedIndex == nil {
            selectedTabID = id
        }
    }

    public func closeAllTabs() {
        tabs.removeAll()
        selectedTabID = nil
    }

    /// Moves a tab so that it sits where `target` is now.
    public func moveTab(_ id: UUID, to target: UUID) {
        guard id != target,
              let from = tabs.firstIndex(where: { $0.id == id }),
              let to = tabs.firstIndex(where: { $0.id == target }) else { return }
        let tab = tabs.remove(at: from)
        tabs.insert(tab, at: to)
    }

    public func beginRename(_ id: UUID) {
        guard let tab = tabs.first(where: { $0.id == id }) else { return }
        renaming = (id, tab.title)
    }

    /// Gives the tab the typed name. An empty name brings the standard title back.
    public func finishRename() {
        guard let (id, text) = renaming, let index = tabs.firstIndex(where: { $0.id == id }) else {
            renaming = nil
            return
        }
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        tabs[index].customName = name.isEmpty ? nil : name
        renaming = nil
    }

    // MARK: Panels

    public func focusSidebarSearch() {
        showsSidebar = true
        sidebarSearchFocus += 1
    }

    // MARK: Connection settings kept with the connection

    public func setSafeMode(_ mode: SafeMode) {
        guard connection.safeMode != mode else { return }
        connection.safeMode = mode
        persist(connection)
    }

    public func setStatusColor(_ hex: String) {
        guard connection.statusColor != hex else { return }
        connection.statusColor = hex
        persist(connection)
    }

    /// Remembers a style for this connection's windows.
    public func setStyle(_ style: AppStyle) {
        if style.isDark {
            connection.look.darkStyle = style.id
        } else {
            connection.look.lightStyle = style.id
        }
        persist(connection)
    }

    /// Takes over a connection that was edited elsewhere (the connection form).
    public func update(_ connection: SavedConnection) {
        guard connection.id == self.connection.id else { return }
        self.connection = connection
    }

    // MARK: Console

    public func log(_ text: String, at time: Date = Date()) {
        console.append(ConsoleEntry(time: time, text: text))
        // The log is for looking back a while, not for ever.
        if console.count > 5000 {
            console.removeFirst(console.count - 5000)
        }
    }

    public func clearConsole() {
        console.removeAll()
    }
}
