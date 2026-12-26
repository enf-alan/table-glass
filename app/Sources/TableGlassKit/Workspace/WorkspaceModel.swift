import AppKit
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
        /// A table that is being made: its structure, empty at first.
        case newTable
        /// The definition of a view, or of a view or routine that is being made.
        case definition(title: String)
        /// "Item overview": the list of all items with their details.
        case overview
        /// "Show Diagram": the tables and their foreign keys, drawn.
        case diagram
    }

    public let id: UUID
    public var kind: Kind
    /// The name the user gave the tab with "Rename Tab"; `nil` shows the standard title.
    public var customName: String?
    /// True while the tab holds changes that are not committed yet.
    public var hasPendingChanges = false
    /// Opened with a double-click: later clicks on other items leave it alone.
    public var isKept = false
    /// The pane it is in: 0, or 1 for the right one of a split window (see Panes.swift).
    public var pane = 0
    /// For a SQL editor that shows a file: the file's name.
    public var fileName: String?

    public init(id: UUID = UUID(), kind: Kind, customName: String? = nil) {
        self.id = id
        self.kind = kind
        self.customName = customName
    }

    public var title: String {
        if let customName, !customName.isEmpty { return customName }
        switch kind {
        case .empty: return "New Tab"
        case .query: return fileName ?? "SQL Query"
        case .item(let name): return name
        case .newTable: return "New Table"
        case .definition(let title): return title
        case .overview: return "Item overview"
        case .diagram: return "Diagram"
        }
    }
}

/// One line of the console log.
public struct ConsoleEntry: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let time: Date
    public let text: String
    public let kind: Kind
    /// Until the answer was there; `nil` where that was not measured.
    public let elapsedMs: Double?
    public let failed: Bool

    public enum Kind: Sendable {
        /// Sent by the user: from an editor, or with Commit.
        case query
        /// Sent by the app itself: the rows of a table, a count.
        case background
        /// What happened: connected, saved, a problem.
        case note
    }

    public init(id: UUID = UUID(), time: Date = Date(), text: String, kind: Kind = .note, elapsedMs: Double? = nil, failed: Bool = false) {
        self.elapsedMs = elapsedMs
        self.failed = failed
        self.id = id
        self.time = time
        self.text = text
        self.kind = kind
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
        case table, view, function, key, database, sequence, type
    }

    public let name: String
    public let kind: Kind
    /// The title of the section the item is listed under.
    public let group: String
    /// The schema the item is in, where the engine has schemas.
    public let schema: String?
    /// For functions and procedures of PostgreSQL, where several can share one name: what they take.
    public let arguments: String?
    /// Another item of the same kind has this name too, so the arguments tell them apart.
    public var isOverloaded = false

    public var id: String { group + "/" + name + (isOverloaded ? "(\(arguments ?? ""))" : "") }

    public init(name: String, kind: Kind, group: String, schema: String? = nil, arguments: String? = nil) {
        self.arguments = arguments
        self.name = name
        self.kind = kind
        self.group = group
        self.schema = schema
    }

    /// Whether the item has rows to show in the data grid.
    public var hasRows: Bool { kind == .table || kind == .view || kind == .key }
}

/// How the items of a SQL database are laid out in the list, as in the reference app: "Functions"
/// (functions and procedures) above "Tables" (tables, views and materialized views), each by name without regard to case.
/// An item keeps its own group ("Views", "Procedures", ...), which says what it is.
public enum SidebarLayout {
    static let sequences = "Sequences"
    static let types = "User Defined Types"

    public static func sorted(_ items: [SidebarItem]) -> [SidebarItem] {
        items.sorted { ($0.name.lowercased(), $0.name) < ($1.name.lowercased(), $1.name) }
    }

    public static func sections(_ items: [SidebarItem]) -> [SidebarSection] {
        let names = Dictionary(items.filter { $0.kind == .function }.map { ($0.group + "/" + $0.name, 1) }, uniquingKeysWith: +)
        let functions = sorted(items.filter { $0.kind == .function }).map { item in
            var item = item
            item.isOverloaded = names[item.group + "/" + item.name, default: 0] > 1
            return item
        }
        let special: [SidebarItem.Kind] = [.function, .sequence, .type]
        let tables = sorted(items.filter { !special.contains($0.kind) })
        return [
            ("Functions", functions), (sequences, sorted(items.filter { $0.kind == .sequence })),
            (types, sorted(items.filter { $0.kind == .type })), ("Tables", tables),
        ].compactMap { title, list in
            list.isEmpty ? nil : SidebarSection(title: title, items: list)
        }
    }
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
    /// Throws when the server is gone. It does not wait for a statement that is running.
    func ping() async throws
    /// The cipher of the TLS connection; empty without one.
    func cipher() async -> String
    /// Reads table rows; `nil` for engines whose screens are not tables of rows.
    var browser: TableBrowsing? { get }
    /// Runs SQL from the editor; `nil` for engines that have no SQL.
    var runner: QueryRunning? { get }
    /// Tells of every statement; `nil` where nothing is told.
    var statementLog: StatementLog? { get }
}

extension WorkspaceBackend {
    public func ping() async throws {}
    public func cipher() async -> String { "" }
    public var browser: TableBrowsing? { nil }
    public var runner: QueryRunning? { nil }
    public var statementLog: StatementLog? { nil }
}

/// Opens connections for workspace windows.
public protocol WorkspaceConnector: Sendable {
    func open(_ connection: SavedConnection) async throws -> WorkspaceBackend
    /// The workspace is closed or disconnected: a password that was asked for is not kept any longer.
    func forgetAsked(_ connection: UUID)
}

extension WorkspaceConnector {
    public func forgetAsked(_ connection: UUID) {}
}

/// The state of one workspace window: its connection, tabs and panels.
@MainActor
@Observable
public final class WorkspaceModel {
    public private(set) var connection: SavedConnection
    public var link: WorkspaceLink = .notConnected

    public internal(set) var tabs: [WorkspaceTab] = [] {
        didSet {
            if tabs.map(\.id) != oldValue.map(\.id) { pruneGrids() }
            syncQueries()
            settlePanes()
        }
    }
    public internal(set) var selectedTabID: UUID? {
        didSet {
            followSelection(from: oldValue)
            followActiveTable()
        }
    }
    /// The pane whose tab is `selectedTabID`, and the tab the other pane shows (see Panes.swift).
    public internal(set) var activePane = 0
    var restingTabID: UUID?

    /// The tab under the pointer, which shows its close button.
    public var hoveredTabID: UUID?
    /// The tab whose close button the pointer is on.
    public var hoveredCloseID: UUID?

    // Each is kept when it changes, so that the next window starts as this one was left (see `PaneLayout`).
    public var showsSidebar = true { didSet { panes?.setOpen(.sidebar, showsSidebar) } }
    public var showsConsole = false { didSet { panes?.setOpen(.console, showsConsole) } }
    public var showsDetail = false { didSet { panes?.setOpen(.detail, showsDetail) } }
    /// The right sidebar shows the Assistant instead of the row.
    public var showsAssistant = false { didSet { panes?.setOpen(.assistant, showsAssistant) } }
    var panes: PaneLayout? { settings?.panes }
    /// Opens and closes the panes as they were left.
    private func takeLayout() {
        guard let panes else { return }
        showsSidebar = panes.isOpen(.sidebar)
        showsConsole = panes.isOpen(.console)
        showsDetail = panes.isOpen(.detail)
        showsAssistant = panes.isOpen(.assistant)
    }
    @ObservationIgnored private var chat: ChatModel?
    var assistant: ChatModel {
        if let chat { return chat }
        let made = ChatModel(.workspace(self))
        chat = made
        return made
    }
    func showAssistant() {
        showsAssistant = true
        showsDetail = true
    }
    public var sidebarMode: SidebarMode = .items
    public var sidebarSearch = ""
    /// How the search field matches: loosely, or as its menu says.
    public var sidebarOptions = TextSearch(mode: .loose)

    // MARK: Schemas, columns and recent items (see SchemaList.swift)

    public internal(set) var schemas: [SchemaEntry] = []
    /// The schema that was chosen; `nil` is the one the connection starts in.
    var shownSchema: String?
    var otherSchemas: [String: [SidebarSection]] = [:]
    /// Opened by a link with `lazyload`: the other schemas are read only when they are opened.
    @ObservationIgnored public var loadsLazily = false
    @ObservationIgnored var schemaLoad: Task<Void, Never>?
    public var showsNewSchema = false
    public var newSchemaName = ""
    public var newSchemaProblem: String?
    /// The tables whose columns are shown under them.
    public internal(set) var expandedItems: Set<String> = []
    var tableColumns: [String: [GridColumnInfo]] = [:]
    var recentIDs: [String] = []
    @ObservationIgnored var recentDelay = NSEvent.doubleClickInterval
    @ObservationIgnored var waitingRecent: [(place: String, item: SidebarItem)] = []
    @ObservationIgnored var recentTask: Task<Void, Never>?

    /// Counts up each time the sidebar's search field should take the keyboard.
    public private(set) var sidebarSearchFocus = 0

    public private(set) var console: [ConsoleEntry] = []
    public private(set) var networkStats = NetworkStats()
    public var showsNetworkStats = false

    /// The tab being renamed and the text typed so far; `nil` when no rename is open.
    public var renaming: (id: UUID, text: String)?

    /// The item list of the open connection.
    public private(set) var sections: [SidebarSection] = []
    /// The names of the tables in the item list, for lists that offer a table.
    var tableNames: [String] { sections.flatMap(\.items).filter { $0.kind == .table }.map(\.name) }
    /// What the server said it is, such as "PostgreSQL 18.1"; empty while not connected.
    public private(set) var serverVersion = ""
    /// The item selected in the item list.
    public var selectedItemID: String? {
        get { selectedItemIDs.count == 1 ? selectedItemIDs.first : nil }
        set { selectedItemIDs = newValue.map { [$0] } ?? [] }
    }
    /// The items selected in the item list, with ⌘ or ⇧ more than one.
    public var selectedItemIDs: Set<String> = []
    /// The sequences and types shown by tabs (see ServerObjects.swift).
    public internal(set) var objects: [UUID: ServerObjectModel] = [:]
    /// True while the item list is being read.
    public private(set) var isLoadingItems = false

    /// The data grid of each tab that shows a table or view.
    public private(set) var grids: [UUID: TableGridModel] = [:]
    /// The item each item tab shows, to open its grid again after a reconnect.
    @ObservationIgnored private(set) var tabItems: [UUID: SidebarItem] = [:]
    /// For each tab, the items it showed before the present one and those gone back from.
    @ObservationIgnored private var tabHistory: [UUID: (back: [SidebarItem], forward: [SidebarItem])] = [:]

    /// The grid of the tab in front, if that tab shows rows.
    /// The rows the row detail sidebar shows: the table's, or the result under the editor.
    public var detailGrid: TableGridModel? { currentGrid ?? currentQuery?.shownGrid ?? currentQuery?.changedResults.first }
    /// What is typed in the sidebar's search field; it stays from tab to tab.
    public let detailSearch = DetailSearch()
    /// What the row detail sidebar shows while no row is selected.
    let tableDetails = TableDetailsModel()

    public var currentGrid: TableGridModel? {
        selectedTabID.flatMap { grids[$0] }
    }

    private func attachGrid(to tab: UUID, _ item: SidebarItem) {
        tabItems[tab] = item
        followActiveTable()
        if item.hasRows, let browser = backend?.browser {
            let grid = TableGridModel(
                table: item.name, schema: item.schema, browser: browser,
                readOnlyReason: item.kind == .view ? "The rows of a view cannot be changed here. Change them in the tables the view reads from." : nil
            )
            grid.filterPlace = localListsPlace + "/" + item.id
            grid.item = item
            grid.exportPlace = { [weak self] in self?.exportPlace(item) ?? .init() }
            // The tab has changes while its rows or its structure have some.
            let pendingChanged: (Bool) -> Void = { [weak self, weak grid] _ in
                guard let self, let grid, let index = self.tabs.firstIndex(where: { $0.id == tab }) else { return }
                self.tabs[index].hasPendingChanges = grid.hasChanges || grid.structure?.hasChanges == true
            }
            grid.onPendingChanged = pendingChanged
            grid.onCommitted = { [weak self] statements, originals in self?.recordCommit(statements, originals: originals) }
            grid.estimatesOver = { [weak self] in
                guard let limit = self?.settings?.estimatesRowsOver, limit > 0 else { return nil }
                return limit
            }
            grid.onFailure = { [weak self] in Task { await self?.checkLink() } }
            grid.timeLimit = { [weak self] in self?.settings?.queryTimeout ?? 0 }
            grid.stop = { [weak self] in await self?.backend?.runner?.cancelQuery() }
            grid.onRead = { [weak self, weak grid] page in
                // The connection tells of it itself, where it can.
                guard let self, self.backend?.statementLog == nil, let grid, let sent = grid.readStatements else { return }
                self.logStatement(page ? sent.page : sent.count, kind: .background)
            }
            grid.documentView?.showSidebar = { [weak self] in
                self?.showsAssistant = false
                self?.showsDetail = true
            }
            grid.confirm = { [weak self] statements in await self?.confirmSending(statements) ?? true }
            if let editor = backend as? StructureEditing {
                let structure = StructureModel(
                    table: item.name, schema: item.schema, backend: editor,
                    readOnlyReason: item.kind == .view ? "The structure of a view cannot be changed here." : nil
                )
                structure.onPendingChanged = pendingChanged
                structure.tableNames = { [weak self] in self?.tableNames ?? [] }
                structure.confirm = { [weak self] statements in await self?.confirmSending(statements) ?? true }
                structure.onCommitted = { [weak self, weak grid] newName in
                    self?.structureCommitted(tab: tab, item: item, newName: newName, grid: grid)
                }
                grid.structure = structure
            }
            if item.kind == .view, let reader = backend as? DefinitionReading, reader.hasDefinition(item) {
                let definition = DefinitionModel(item: item, reader: reader)
                wire(definition, tab: tab, onReplaced: { [weak self] made in
                    // The view has another name now: its tab follows it.
                    guard let self, let index = self.tabs.firstIndex(where: { $0.id == tab }) else { return }
                    self.tabs[index].kind = .item(name: made.name)
                    self.tabs[index].hasPendingChanges = false
                    self.attachGrid(to: tab, made)
                    self.grids[tab]?.showsDefinition = true
                    if self.selectedItemID == item.id { self.selectedItemID = made.id }
                }, onSame: { [weak grid] in
                    guard let grid else { return }
                    // The columns may be others now.
                    Task {
                        await grid.reloadAfterStructureChange()
                        await grid.structure?.load()
                    }
                })
                grid.viewDefinition = definition
            }
            if item.kind == .table, importsIntoTables {
                grid.onImport = { [weak self] kind in self?.startImport(kind, into: item) }
            }
            grid.onFollow = { [weak self] reference, value in
                self?.openReference(reference, value: value, from: item)
            }
            grids[tab] = grid
            definitions[tab] = nil
            objects[tab] = nil
        } else {
            grids[tab] = nil
            objects[tab] = nil
            if item.kind == .sequence || item.kind == .type, let editor = objectEditor {
                let object = ServerObjectModel(item: item, backend: editor, reader: definitionReader)
                objects[tab] = object
                wire(object, tab: tab)
            }
            // A function or procedure shows how it is defined.
            if item.kind == .function, let reader = backend as? DefinitionReading, reader.hasDefinition(item) {
                let definition = DefinitionModel(item: item, reader: reader)
                definitions[tab] = definition
                wire(definition, tab: tab)
            } else {
                definitions[tab] = nil
            }
        }
    }

    /// The definitions shown by the tabs of functions and procedures (see DefinitionView.swift).
    public internal(set) var definitions: [UUID: DefinitionModel] = [:]
    /// The app's settings; without them (tests) nothing extra is asked.
    @ObservationIgnored public var settings: AppSettings? { didSet { takeLayout() } }

    // MARK: User management (see Users/UsersView.swift)

    public var showsUsers = false

    /// The export window for several tables, while it is open.
    public var tablesExport: TablesExportModel?

    /// The tables and views an export can take.
    public var exportableItems: [SidebarItem] {
        sections.flatMap(\.items).filter { $0.kind == .table || $0.kind == .view }
    }

    /// "Export Tables...": the window, with that item ticked, or else the one in the front tab.
    public func exportTables(ticking item: SidebarItem? = nil) {
        guard let browser = backend?.browser, !exportableItems.isEmpty else { return }
        var ticked: Set<String> = []
        if let item, item.hasRows {
            ticked = [item.name]
        } else if case .item(let name)? = selectedTab?.kind {
            ticked = [name]
        }
        tablesExport = TablesExportModel(items: exportableItems, ticked: ticked, browser: browser, database: statusDatabase, place: exportPlace(nil))
    }

    /// What the parts of an export's file name stand for here.
    func exportPlace(_ item: SidebarItem?) -> FileNamePattern.Place {
        FileNamePattern.Place(
            connection: connection.title, database: statusDatabase, schema: item?.schema ?? "", table: item?.name ?? "", tag: connection.tag
        )
    }

    /// The CSV import wizard, while it is open.
    public var fileImport: FileImportModel?

    /// Rows can be imported into the tables of a SQL database.
    public var canImportRows: Bool { link == .connected && importsIntoTables && !tableNames.isEmpty }

    /// The SQL dump import window, while it is open.
    public var dumpImport: SQLDumpImportModel?

    /// A SQL file can be run on a database that speaks SQL.
    public var canImportSQL: Bool { link == .connected && importsIntoTables && backend?.runner != nil }

    /// "Import > From ...": asks for the file, then opens the wizard for it.
    public func startImport(_ kind: ImportKind, into item: SidebarItem? = nil) {
        guard kind == .sqlDump ? canImportSQL : canImportRows else { return }
        Task {
            guard let file = await ImportPanel.choose(types: kind.fileTypes, message: kind.panelMessage) else { return }
            if kind == .sqlDump {
                importDump(file: file)
            } else {
                importRows(kind, file: file, into: item)
            }
        }
    }

    /// The wizard for a CSV or JSON file, with that table chosen, or else the one in the front tab.
    public func importRows(_ kind: ImportKind, file: URL, into item: SidebarItem? = nil) {
        guard canImportRows, let browser = backend?.browser else { return }
        var table = item?.kind == .table ? item?.name : nil
        if table == nil, case .item(let name)? = selectedTab?.kind { table = name }
        let tables = sections.flatMap(\.items).filter { $0.kind == .table }
        let wizard = FileImportModel(kind: kind, file: file, tables: tables, table: table, browser: browser, runner: backend?.runner, driver: connection.driver)
        wizard.onTableCreated = { [weak self] in await self?.reloadItems() }
        wizard.onImported = { [weak self] name in
            // The open tabs of that table show the new rows.
            for grid in (self?.grids.values).map(Array.init) ?? [] where grid.table == name && !grid.hasChanges {
                await grid.reload()
            }
        }
        wizard.confirm = { [weak self, weak wizard] statements in
            guard let self else { return false }
            return await self.confirmSending(statements, hide: { self.fileImport = nil }, show: { self.fileImport = wizard })
        }
        fileImport = wizard
    }

    /// The window that runs a SQL file.
    public func importDump(file: URL) {
        guard canImportSQL, let runner = backend?.runner else { return }
        let window = SQLDumpImportModel(file: file, runner: runner)
        window.confirm = { [weak self, weak window] statements in
            guard let self else { return false }
            return await self.confirmSending(statements, hide: { self.dumpImport = nil }, show: { self.dumpImport = window })
        }
        if connection.driver == .postgres {
            window.kept = (
                read: "SELECT current_setting('search_path')",
                restore: { "SELECT set_config('search_path', '\($0.replacingOccurrences(of: "'", with: "''"))', false)" }
            )
        }
        window.onImported = { [weak self] in
            // The file may have made, changed or dropped anything: the list and the open tables are read again.
            await self?.reloadItems()
            for grid in (self?.grids.values).map(Array.init) ?? [] where !grid.hasChanges {
                await grid.reload()
            }
        }
        dumpImport = window
    }

    /// "Export this Table with Column Selection..." on an item of the list: its tab, then its export window.
    public func exportTable(_ item: SidebarItem) {
        openItem(item)
        Task {
            // The window lists the table's fields, which are known once its first rows are here.
            for _ in 0..<50 {
                if let grid = currentGrid, grid.table == item.name, !grid.columns.isEmpty {
                    grid.startExport(.table)
                    return
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }
    public internal(set) var users: UsersModel?

    // MARK: Search in Database (see DatabaseSearch.swift)

    public internal(set) var rowSearch: DatabaseSearchModel?

    // MARK: Diagram (see Diagram.swift)

    public internal(set) var diagrams: [UUID: DiagramModel] = [:]

    // MARK: Item overview (see ItemOverview.swift)

    public internal(set) var overviewGrid: TableGridModel?
    public internal(set) var overviewProblem: String?
    public internal(set) var isLoadingOverview = false

    // MARK: Process list (see ProcessList.swift)

    public var showsProcesses = false
    public internal(set) var processes: ProcessTable?
    /// The database the list is narrowed to; `nil` for all.
    public internal(set) var processDatabase: String?
    public var processDatabaseSearch = ""
    public internal(set) var processGrid: TableGridModel?
    public internal(set) var processProblem: String?
    public internal(set) var isLoadingProcesses = false
    public internal(set) var isKillingProcesses = false

    // MARK: Safe mode (see SafeMode.swift)

    /// The question on screen before statements are sent.
    public var safePrompt: SafePrompt?
    public var safePassword = ""
    @ObservationIgnored var finger: FingerprintReader = TouchID.shared
    public var safeProblem: String?
    /// Reads the stored password of the connection, for Safe Mode 1 and 2.
    @ObservationIgnored public var passwordReader: (() -> String?)?
    @ObservationIgnored var safeContinuation: CheckedContinuation<Bool, Never>?

    // MARK: Open Anything (see OpenAnything.swift)

    public var showsAnything = false
    public var anythingQuery = ""
    /// The line picked with the arrows; `nil` is the first line.
    public var anythingSelection: String?
    public var anythingCommands: [AnythingCommand] = []
    /// Runs an app command picked in Open Anything.
    @ObservationIgnored public var onCommand: ((Selector) -> Void)?

    // MARK: The database switcher (see DatabaseSwitcher.swift)

    /// The database this workspace moved to with the switcher; `nil` is the connection's own.
    /// It is not saved: the connection in the list keeps its database.
    public var openedDatabase: String?
    /// "View Using Encoding"; `nil` is the normal way.
    public internal(set) var viewEncoding: String?
    public var showsDatabases = false
    public var databases: [DatabaseEntry] = []
    public var databaseSearch = ""
    public var selectedDatabase: String?
    public var databaseProblem: String?
    public var isLoadingDatabases = false
    /// True while a database is being made or dropped.
    public var isChangingDatabases = false
    /// The name typed in "New Database", while that form is shown.
    public var newDatabaseName: String?
    public var newDatabaseChoices: NewDatabaseChoices?
    /// Empty for the server's own.
    public var newDatabaseEncoding = ""
    public var newDatabaseCollation = ""
    /// The database "Rename..." asks about, while that form is shown.
    public var renameTarget: String?
    public var renameText = ""
    /// Opens a database of this connection in a workspace of its own; returns why it could not.
    @ObservationIgnored public var openBeside: (@MainActor (String) async -> String?)?
    /// ⇧⌘K: the sheet with the saved connections, while it is open.
    public var connectionPicker: ConnectionPickerModel?

    /// The database "Drop..." asks about, while that form is shown.
    public var dropTarget: String?
    public var dropConfirmText = ""

    /// The connection as this workspace uses it now.
    public var activeConnection: SavedConnection {
        var active = connection
        if let openedDatabase {
            active.database = openedDatabase
            // A MongoDB connection is its address, which names a database too.
            if active.driver == .mongodb, !active.url.isEmpty { active.url = ConnectionURL.openingDatabase(openedDatabase, in: active.url) }
        }
        return active
    }

    // MARK: Deleting, emptying and copying tables (see ItemOperations.swift)

    var itemManager: ItemManaging? { backend as? ItemManaging }

    /// Deletions and truncations that wait for Commit.
    public var pendingItemOperations: [ItemOperationRequest] = []
    /// The Delete, Truncate or Clone window, while it is open.
    public var itemDialog: ItemDialog?
    public var dialogCascade = false
    public var dialogRestartIdentity = false
    public var dialogIgnoreForeignKeys = false
    public var cloneName = ""
    public var cloneWithRows = true
    /// What is typed in the window "Reset auto increment".
    public var nextCounter = "1"
    /// Why the copy could not be made, shown in the Clone window.
    public var itemDialogProblem: String?
    /// The statements Commit would run for the items, while their preview is shown.
    public var itemPreview: [String]?
    /// Why the items could not be deleted or emptied.
    public var itemProblem: String?
    public var isCommittingItems = false
    /// The script last put on the clipboard with "Copy Script As".
    public var copiedScript = ""

    /// Whether this kind of database has table structures to show.
    public var backendEditsStructure: Bool { backend is StructureEditing }
    /// The import windows write SQL.
    var importsIntoTables: Bool { backendEditsStructure && queryLanguage == .sql }

    /// What this connection's query tabs are written in.
    public var queryLanguage: QueryLanguage { backend?.runner?.language ?? .sql }

    /// The structure of the tab in front, while that tab shows it.
    public var currentStructure: StructureModel? {
        if let id = selectedTabID, let new = newTables[id] { return new }
        guard let grid = currentGrid, grid.showsStructure else { return nil }
        return grid.structure
    }

    /// The tables that are being made, by tab.
    public private(set) var newTables: [UUID: StructureModel] = [:]

    /// Whether a table can be made here: a SQL database that is connected.
    public var canCreateTable: Bool { link == .connected && (backend as? StructureEditing)?.canCreateTables == true }
    /// "Table", or "Collection" on MongoDB.
    public var tableWord: String { queryLanguage == .mongo ? "Collection" : "Table" }

    /// Opens a tab with an empty structure; Commit there creates the table.
    public func newTable() {
        guard canCreateTable, let editor = backend as? StructureEditing else { return }
        // In the schema the list shows.
        let schema = currentSchema
        let structure = StructureModel(newTableIn: schema, backend: editor)
        let tab = newTab(.newTable)
        if tableWord != "Table", let index = tabs.firstIndex(where: { $0.id == tab }) { tabs[index].customName = "New \(tableWord)" }
        newTables[tab] = structure
        structure.tableNames = { [weak self] in self?.tableNames ?? [] }
        structure.confirm = { [weak self] statements in await self?.confirmSending(statements) ?? true }
        structure.onPendingChanged = { [weak self] pending in
            guard let self, let index = self.tabs.firstIndex(where: { $0.id == tab }) else { return }
            self.tabs[index].hasPendingChanges = pending
        }
        structure.onCommitted = { [weak self] name in
            guard let self, let name, let index = self.tabs.firstIndex(where: { $0.id == tab }) else { return }
            // The tab becomes the tab of the table that now exists, with its structure in front.
            self.log("-- Created the table \(name)")
            self.newTables[tab] = nil
            let item = SidebarItem(name: name, kind: .table, group: self.tableWord + "s", schema: schema)
            self.tabs[index].kind = .item(name: name)
            if self.tabs[index].customName == "New \(self.tableWord)" { self.tabs[index].customName = nil }
            self.tabs[index].hasPendingChanges = false
            self.attachGrid(to: tab, item)
            self.grids[tab]?.showsStructure = true
            Task {
                await self.reloadItems()
                if self.selectedTabID == tab {
                    self.selectedItemID = self.sections.flatMap(\.items).first { $0.name == name && $0.kind == .table }?.id ?? self.selectedItemID
                }
            }
        }
    }

    /// Shows the rows or the structure of the table in the tab in front.
    public func showStructure(_ shows: Bool) {
        guard let grid = currentGrid else { return }
        if !shows { grid.documentView?.show(.data) }
        guard grid.structure != nil else { return }
        grid.documentView?.show(.data)
        grid.showsDefinition = false
        grid.showsStructure = shows
    }

    /// Opens an item with its structure in front.
    public func openStructure(of item: SidebarItem) {
        openItem(item)
        showStructure(true)
    }

    /// After a commit of structure changes: the rows are read with the new columns, and a renamed table keeps its tab.
    private func structureCommitted(tab: UUID, item: SidebarItem, newName: String?, grid: TableGridModel?) {
        log("-- Changed the structure of \(item.name)")
        if let newName, let index = tabs.firstIndex(where: { $0.id == tab }) {
            let renamed = SidebarItem(name: newName, kind: item.kind, group: item.group, schema: item.schema)
            tabs[index].kind = .item(name: newName)
            tabs[index].hasPendingChanges = false
            attachGrid(to: tab, renamed)
            grids[tab]?.showsStructure = true
            if selectedItemID == item.id { selectedItemID = renamed.id }
        } else if let grid {
            Task { await grid.reloadAfterStructureChange() }
        }
        Task { await reloadItems() }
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
        for (tab, closed) in queries where !wanted.contains(tab) {
            closed.variables?.cancel()
            keepText(of: closed)
        }
        queries = queries.filter { wanted.contains($0.key) }
        for tab in wanted where queries[tab] == nil {
            let made = QueryTabModel(runner: backend?.runner)
            made.exportPlace = { [weak self] in self?.exportPlace(nil) ?? .init() }
            made.confirm = { [weak self] statements in await self?.confirmSending(statements) ?? true }
            made.writer = { [weak self] in self?.backend?.browser }
            made.onCommitted = { [weak self] statements, originals in self?.recordCommit(statements, originals: originals) }
            made.onStatement = { [weak self, weak made] sql, outcome in
                self?.logStatement(sql, outcome: outcome, kind: .query, elapsedMs: made?.statementMs, failed: made?.statementFailed ?? false)
                self?.library?.record(sql)
            }
            if let kept = keptRowLimit { made.rowLimit = kept > 0 ? kept : nil }
            made.onRowLimit = { [weak self] in self?.keptRowLimit = $0 ?? 0 }
            let syntaxKey = "query.mongoCommands.\(connection.id.uuidString)"
            made.usesCommands = pinDefaults.bool(forKey: syntaxKey)
            made.onSyntax = { [weak self] in self?.pinDefaults.set($0, forKey: syntaxKey) }
            made.onUseDatabase = { [weak self] name in
                guard let self else { return }
                await self.loadDatabases()
                await self.switchDatabase(to: name)
                // What stands in the way is said where the databases are.
                if self.databaseProblem != nil { self.showsDatabases = true }
            }
            made.timeLimit = { [weak self] in self?.settings?.queryTimeout ?? 0 }
            made.onFailure = { [weak self] in Task { await self?.checkLink() } }
            made.onAutoSave = { [weak self, weak made] in
                if let made { self?.autoSave(made) }
            }
            made.catalog = { [weak self, weak made] in
                guard let self else { return CompletionCatalog() }
                if let made { self.readColumns(namedIn: made.text, at: made.selection.location) }
                return self.completionCatalog
            }
            made.onAddToBoard = { [weak self] spec, sql, board in
                guard let self else { return }
                MetricsWindowController.show(from: self)?.add(chart: spec, query: sql, to: board)
            }
            made.onFileStateChanged = { [weak self, weak made] in
                guard let self, let made, let index = self.tabs.firstIndex(where: { $0.id == tab }) else { return }
                self.tabs[index].fileName = made.fileURL?.lastPathComponent
                self.tabs[index].hasPendingChanges = made.hasUnsavedChanges || !made.changedResults.isEmpty
            }
            showKeptText(in: made)
            made.onTextChanged = { [weak self, weak made] in
                // Not at every key: a moment after the last one.
                self?.textKeeping[tab]?.cancel()
                self?.textKeeping[tab] = Task {
                    try? await Task.sleep(for: .milliseconds(600))
                    guard !Task.isCancelled, let made else { return }
                    self?.keepText(of: made)
                }
            }
            queries[tab] = made
        }
    }

    /// The row limit last chosen on this connection; 0 is no limit.
    private var keptRowLimit: Int? {
        get { pinDefaults.object(forKey: "query.rowLimit.\(connection.id.uuidString)") as? Int }
        set { pinDefaults.set(newValue, forKey: "query.rowLimit.\(connection.id.uuidString)") }
    }

    @ObservationIgnored private var textKeeping: [UUID: Task<Void, Never>] = [:]

    /// A new editor tab shows the text the tab at its place had the last time, when the setting says so.
    private func showKeptText(in query: QueryTabModel) {
        guard let library, query.settings.keptTabs != .none else { return }
        let taken = Set(queries.values.compactMap(\.keptPosition))
        let position = (0...).first { !taken.contains($0) }!
        guard position == 0 || query.settings.keptTabs == .all else { return }
        query.keptPosition = position
        query.text = library.keptText(ofTab: position)
        query.selection = NSRange(location: (query.text as NSString).length, length: 0)
    }

    /// The text of a file is in its file.
    private func keepText(of query: QueryTabModel) {
        guard let position = query.keptPosition, query.fileURL == nil, query.settings.keptTabs != .none else { return }
        library?.keep(query.text, ofTab: position)
    }

    /// Before the window closes: what was typed in the last moment is kept too.
    public func keepAllTexts() {
        for query in queries.values {
            keepText(of: query)
            autoSave(query)
        }
    }

    public var currentQuery: QueryTabModel? {
        selectedTabID.flatMap { queries[$0] }
    }

    // MARK: Names for the editor's suggestions

    /// The columns of the tables and views, by table name in small letters; read after the item list.
    public private(set) var columnNames: [String: [String]] = [:]
    @ObservationIgnored private var columnLoad: Task<Void, Never>?
    /// More tables than this and their columns are not read ahead: the list would take too long.
    public static let columnReadAheadLimit = 300

    public var completionCatalog: CompletionCatalog {
        let items = sections.flatMap(\.items)
        var catalog = CompletionCatalog(
            tables: items.filter { $0.kind == .table || $0.kind == .view }.map(\.name),
            functions: items.filter { $0.kind == .function }.map(\.name),
            // Behind the name of another schema its tables are suggested.
            columns: columnNames.merging(otherSchemas.map { ($0.key.lowercased(), $0.value.flatMap(\.items).filter(\.hasRows).map(\.name)) }, uniquingKeysWith: { mine, _ in mine })
        )
        catalog.active = activeColumns
        catalog.schemas = otherSchemas.keys.sorted()
        catalog.databases = databases.map(\.name)
        catalog.isMongo = backend?.runner?.language == .mongo
        catalog.prefix = EditorSettings.shared.prefixesSchemas && hasSchemas ? currentSchema : nil
        catalog.snippets = library?.snippets ?? []
        return catalog
    }

    /// Reads the column names of every table, one after the other, without holding anything up.
    private func loadColumnNames() {
        columnLoad?.cancel()
        columnNames = [:]
        askedColumns = []
        activeColumns = []
        followActiveTable()
        guard let browser = backend?.browser else { return }
        let tables = sections.flatMap(\.items).filter { $0.kind == .table || $0.kind == .view }.prefix(Self.columnReadAheadLimit)
        columnLoad = Task { [weak self] in
            for table in tables {
                guard !Task.isCancelled, let self else { return }
                if self.columnNames[table.name.lowercased()] != nil { continue }
                if let columns = try? await browser.columnInfo(table: table.name, schema: table.schema) {
                    guard !Task.isCancelled else { return }
                    self.columnNames[table.name.lowercased()] = columns.map(\.name)
                }
            }
        }
    }

    /// The table or view that was in front last, also while an editor is in front now, and its columns.
    @ObservationIgnored private var activeTable: SidebarItem?
    @ObservationIgnored private var activeColumns: [String] = []
    @ObservationIgnored private var activeLoad: Task<Void, Never>?
    /// The tables whose columns were asked for because a statement names them, in small letters.
    @ObservationIgnored private var askedColumns: Set<String> = []
    @ObservationIgnored private var askedLoad: Task<Void, Never>?

    private func followActiveTable() {
        let front = selectedTabID.flatMap { tabItems[$0] }.flatMap { $0.kind == .table || $0.kind == .view ? $0 : nil }
        // After a reload of the list with an editor in front, the table from before is read again.
        guard let item = front ?? activeTable, item != activeTable || activeColumns.isEmpty else { return }
        activeTable = item
        activeColumns = []
        activeLoad?.cancel()
        guard let browser = backend?.browser else { return }
        activeLoad = Task { [weak self] in
            guard let columns = try? await browser.columnInfo(table: item.name, schema: item.schema), !Task.isCancelled else { return }
            self?.activeColumns = columns.map(\.name)
        }
    }

    /// Reads the columns of the tables a statement names, when they were not read ahead.
    private func readColumns(namedIn text: String, at caret: Int) {
        guard let browser = backend?.browser, backend?.runner?.language != .mongo else { return }
        let missing = SQLCompleter.tablesNamed(in: text, at: caret).filter { columnNames[$0] == nil && !askedColumns.contains($0) }
        guard !missing.isEmpty else { return }
        let tables = sections.flatMap(\.items).filter { ($0.kind == .table || $0.kind == .view) && missing.contains($0.name.lowercased()) }
        guard !tables.isEmpty else { return }
        askedColumns.formUnion(tables.map { $0.name.lowercased() })
        let earlier = askedLoad
        askedLoad = Task { [weak self] in
            await earlier?.value
            for table in tables {
                guard let columns = try? await browser.columnInfo(table: table.name, schema: table.schema) else { continue }
                // Not when the list was read again meanwhile: it may be of another database.
                guard let self, self.askedColumns.contains(table.name.lowercased()) else { return }
                self.columnNames[table.name.lowercased()] = columns.map(\.name)
            }
        }
    }

    /// For tests: waits until the column names are read.
    public func waitForColumnNames() async {
        await columnLoad?.value
        await activeLoad?.value
        await askedLoad?.value
    }

    // MARK: History, saved queries and files

    /// The history of this connection and the saved queries; `nil` keeps nothing.
    public var library: QueryLibrary?
    /// Something about a file or a saved query that went wrong; shown as an alert.
    public var libraryProblem: String?
    /// The row picked in the Queries or History list.
    public var selectedLibraryRow: String?

    /// A question for a name, for a new or renamed saved query.
    public struct NamePrompt: Equatable {
        public enum Purpose: Equatable {
            case newQuery
            case addCurrent
            case addText(String)
            case rename(SavedQuery)
            case newQueryIn(QueryFolder)
            /// In that folder; `nil` is the top of the list.
            case newFolder(QueryFolder?)
            case renameFolder(QueryFolder)
        }

        public var purpose: Purpose

        public var title: String {
            switch purpose {
            case .newQuery, .newQueryIn: "New Query"
            case .newFolder: "New Folder"
            case .renameFolder: "Rename Folder"
            case .addCurrent, .addText: "Add to Queries"
            case .rename: "Rename Query"
            }
        }
    }

    public var namePrompt: NamePrompt?
    /// The name typed into the question. Kept apart from `namePrompt`: the dialog's field shows a stored text
    /// from the start, but not one read through an optional.
    public var namePromptText = ""
    /// The saved query whose delete waits for the user's word.
    public var deleteToConfirm: SavedQuery?
    public var clearHistoryToConfirm = false

    // MARK: Folders, files and the age of the history (see QueryCommands.swift)

    public var queryEditor: QueryEditorModel?
    public var openQueryFolders: Set<String> = []
    public var folderToDelete: QueryFolder?
    public var keepToConfirm: HistoryPrune?
    public var asksLargeHistory = false
    public var fileQuestion: FileQuestion?
    public var showsAutoSaveNotice = false
    /// The File menu's list of recent files.
    @ObservationIgnored public var onFileOpened: ((URL) -> Void)?

    /// A new editor tab with this text.
    @discardableResult
    public func openQuery(text: String) -> QueryTabModel? {
        let tab = newTab(.query)
        guard let query = queries[tab] else { return nil }
        // This text was asked for; it does not take the place of the kept one.
        query.keptPosition = nil
        query.text = text
        query.selection = NSRange(location: (text as NSString).length, length: 0)
        return query
    }

    /// Shows a `.sql` file in an editor tab; the tab that already shows it when there is one.
    public func openFile(_ url: URL) {
        if let open = queries.first(where: { $0.value.fileURL?.standardizedFileURL == url.standardizedFileURL }) {
            select(open.key)
            return
        }
        do {
            let text = try QueryLibrary.text(of: url)
            // An untouched empty editor is reused, as a new document replaces an empty one.
            let query: QueryTabModel?
            if let current = currentQuery, current.text.isEmpty, current.fileURL == nil {
                query = current
            } else {
                query = queries[newTab(.query)]
            }
            query?.attach(url, text: text)
            onFileOpened?(url)
        } catch {
            libraryProblem = error.localizedDescription
        }
    }

    /// Puts text into the editor that is shown, at the caret; a new editor when none is shown.
    public func insertIntoEditor(_ text: String) {
        if let current = currentQuery {
            // On a line of its own, so it does not run into the statement before it.
            let before = (current.text as NSString).substring(to: min(current.selection.location, (current.text as NSString).length))
            current.insert(before.isEmpty || before.hasSuffix("\n") ? text : "\n" + text)
        } else {
            openQuery(text: text)
        }
    }

    /// Runs text in a new editor tab.
    public func runInNewTab(_ text: String) {
        guard let query = openQuery(text: text) else { return }
        Task { await query.run(.all) }
    }

    public func open(_ query: SavedQuery) { openFile(query.url) }

    public func text(of query: SavedQuery) -> String? {
        do {
            return try QueryLibrary.text(of: query.url)
        } catch {
            libraryProblem = error.localizedDescription
            return nil
        }
    }

    /// Saves the editor's text: to its file, or `false` when it has none yet (the caller then asks where).
    public func saveCurrentQuery() -> Bool {
        guard let query = currentQuery, query.fileURL != nil else { return false }
        // Changed by another program: that is asked about, not written over.
        checkFile()
        guard fileQuestion == nil else { return true }
        save(query, to: nil)
        return true
    }

    public func save(_ query: QueryTabModel, to url: URL?) {
        do {
            try query.save(to: url)
            if let url { onFileOpened?(url) }
            library?.reloadSaved()
        } catch {
            libraryProblem = error.localizedDescription
        }
    }

    public func askName(_ purpose: NamePrompt.Purpose) {
        namePromptText = switch purpose {
        case .rename(let query): query.name
        case .renameFolder(let folder): folder.name
        default: ""
        }
        namePrompt = NamePrompt(purpose: purpose)
    }

    /// Does what the name was asked for. A name that cannot be used keeps the question open.
    public func finishNamePrompt() {
        guard let prompt = namePrompt, let library else { return }
        do {
            switch prompt.purpose {
            case .newQuery:
                let made = try library.save(name: namePromptText, text: "")
                namePrompt = nil
                open(made)
            case .newQueryIn(let folder):
                let made = try library.save(name: namePromptText, text: "", in: folder.url)
                namePrompt = nil
                openQueryFolders.insert(folder.id)
                open(made)
            case .newFolder(let parent):
                try library.makeFolder(named: namePromptText, in: parent?.url)
                namePrompt = nil
                if let parent { openQueryFolders.insert(parent.id) }
            case .renameFolder(let folder):
                try rename(folder, to: namePromptText)
                namePrompt = nil
            case .addCurrent:
                guard let query = currentQuery else { break }
                let made = try library.save(name: namePromptText, text: query.text)
                namePrompt = nil
                // The editor now shows the saved query: ⌘S writes to it.
                if query.fileURL == nil { query.attach(made.url, text: query.text) }
            case .addText(let text):
                try library.save(name: namePromptText, text: text)
                namePrompt = nil
            case .rename(let old):
                let made = try library.rename(old, to: namePromptText)
                namePrompt = nil
                if let open = queries.values.first(where: { $0.fileURL?.standardizedFileURL == old.url.standardizedFileURL }) {
                    open.fileMoved(to: made.url)
                }
            }
            sidebarMode = .queries
        } catch {
            namePrompt = nil
            libraryProblem = error.localizedDescription
        }
    }

    public func delete(_ query: SavedQuery) {
        deleteToConfirm = nil
        do {
            try library?.delete(query)
        } catch {
            libraryProblem = error.localizedDescription
        }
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

    /// Opens an item in a new tab with its rows narrowed by a condition (a hit of "Search in Database").
    public func openItemFiltered(_ item: SidebarItem, condition: String) {
        guard item.hasRows else { return }
        selectedItemID = item.id
        newTab(.item(name: item.name))
        guard let tab = selectedTabID else { return }
        attachGrid(to: tab, item)
        grids[tab]?.presetRawFilter(condition)
    }

    /// Forgets the grids of tabs that are gone or no longer show an item.
    private func pruneGrids() {
        let itemTabs = Set(tabs.filter { if case .item = $0.kind { true } else { false } }.map(\.id))
        grids = grids.filter { itemTabs.contains($0.key) }

        tabItems = tabItems.filter { itemTabs.contains($0.key) }
        tabHistory = tabHistory.filter { itemTabs.contains($0.key) }
        let drawing = Set(tabs.filter { $0.kind == .diagram }.map(\.id))
        diagrams = diagrams.filter { drawing.contains($0.key) }
        let defining = Set(tabs.filter { if case .definition = $0.kind { true } else { false } }.map(\.id))
        definitions = definitions.filter { itemTabs.contains($0.key) || defining.contains($0.key) }
        objects = objects.filter { itemTabs.contains($0.key) || defining.contains($0.key) }
        let making = Set(tabs.filter { $0.kind == .newTable }.map(\.id))
        newTables = newTables.filter { making.contains($0.key) }
    }

    @ObservationIgnored private let connector: WorkspaceConnector?
    @ObservationIgnored var backend: WorkspaceBackend? {
        // The editors run on the connection of the moment.
        didSet {
            for query in queries.values { query.runner = backend?.runner }
            // Tables that are being made keep what was typed and go on with the new connection.
            if let editor = backend as? StructureEditing {
                for table in newTables.values { table.use(editor) }
            }
        }
    }
    /// Counts connection attempts, so that a slow old one cannot overwrite a newer one.
    @ObservationIgnored private(set) var attempt = 0

    /// Saves a changed connection (its safe mode, its look) to the connection list.
    @ObservationIgnored public var persist: @MainActor (SavedConnection) -> Void = { _ in }

    public init(connection: SavedConnection, connector: WorkspaceConnector? = nil) {
        self.connection = connection
        self.connector = connector
    }

    // MARK: The link to the server

    public var canConnect: Bool { connector != nil }
    /// The last connect ended because the user pressed Cancel at one of its questions.
    public private(set) var connectWasCancelled = false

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
            let opened = try await connector.open(activeConnection)
            // The schema that was chosen stays chosen over a reconnect.
            if let shownSchema, let lister = opened as? SchemaListing {
                do { try await lister.useSchema(shownSchema) } catch { self.shownSchema = nil }
            }
            guard mine == attempt else {
                await opened.disconnect()
                return
            }
            await restoreEncoding(on: opened)
            backend = opened
            networkStats = NetworkStats()
            listen(to: opened)
            serverVersion = (try? await opened.serverVersion()) ?? ""
            link = .connected
            // Tabs that were open before a reconnect read their rows over the new connection.
            for (tab, item) in tabItems {
                // Changes that wait are not lost over it: such a tab goes on where it was.
                if tabs.first(where: { $0.id == tab })?.hasPendingChanges == true { carryOver(tab) } else { attachGrid(to: tab, item) }
            }
            for tab in Set(definitions.keys).union(objects.keys) where tabItems[tab] == nil { carryOver(tab) }
            asksToReconnect = false
            cipher = await opened.cipher()
            keepLinkAlive()
            log("-- Connected to \(connection.title)\(serverVersion.isEmpty ? "" : " (\(serverVersion))")")
            await reloadItems()
        } catch {
            guard mine == attempt else { return }
            sections = []
            serverVersion = ""
            connectWasCancelled = (error as? ConnectionFailure)?.isCancelled == true
            link = .failed(error.localizedDescription)
            log("-- Could not connect to \(connection.title): \(error.localizedDescription)")
        }
    }

    /// Reads the item list again.
    /// Gives what is in a tab the new connection, and leaves the rest as it is.
    private func carryOver(_ tab: UUID) {
        guard let backend else { return }
        if let grid = grids[tab] {
            if let browser = backend.browser { grid.use(browser) }
            if let editor = backend as? StructureEditing { grid.structure?.use(editor) }
            if let reader = definitionReader { grid.viewDefinition?.use(reader) }
        }
        if let reader = definitionReader { definitions[tab]?.use(reader) }
        if let editor = objectEditor { objects[tab]?.use(editor, definitionReader) }
    }

    public func reloadItems() async {
        guard let backend, link == .connected else { return }
        let mine = attempt
        isLoadingItems = true
        defer { isLoadingItems = false }
        do {
            let loaded = try await backend.loadItems()
            guard mine == attempt else { return }
            showItems(loaded)
            await loadSchemas()
            guard mine == attempt else { return }
            loadOtherSchemas()
            selectedItemIDs.formIntersection(loaded.flatMap { $0.items.map(\.id) })
        } catch {
            guard mine == attempt else { return }
            log("-- Could not read the item list: \(error.localizedDescription)")
            // A connection that is gone has its own question.
            await checkLink()
            guard mine == attempt, link == .connected else { return }
            lastProblem = "Could not read the item list: \(error.localizedDescription)"
        }
    }

    /// Puts these items in the list, with what is kept about them on this Mac.
    func showItems(_ loaded: [SidebarSection]) {
        sections = loaded
        tableColumns = [:]
        expandedItems = []
        loadPins()
        loadGroups()
        loadRecent()
        loadColumnNames()
    }

    public func disconnect() async {
        attempt += 1
        chat?.stop()
        MetricsWindowController.workspaceClosed(self)
        AgentDesk.shared?.workspaceClosed(self)
        schemaLoad?.cancel()
        schemas = []
        otherSchemas = [:]
        shownSchema = nil
        // Another workspace of the same connection still uses the password that was asked for.
        if !otherWorkspaces().contains(where: { $0 !== self && $0.connection.id == connection.id }) { connector?.forgetAsked(connection.id) }
        let old = backend
        backend = nil
        pendingItemOperations = []
        grids = [:]
        definitions = [:]
        objects = [:]
        sections = []
        serverVersion = ""
        cipher = ""
        keepAlive?.cancel()
        asksToReconnect = false
        for index in tabs.indices where tabs[index].kind != .query && tabs[index].kind != .newTable { tabs[index].hasPendingChanges = false }
        selectedItemID = nil
        if link != .notConnected {
            link = .notConnected
            log("-- Disconnected from \(connection.title)")
        }
        await old?.disconnect()
    }

    /// A problem to show the user; `nil` once it has been shown and closed.
    public var lastProblem: String?

    /// The sections as the list shows them: pinned items first in their section, and with a search text
    /// only the items whose name contains it.
    public var visibleSections: [SidebarSection] {
        let query = sidebarFilter.text
        let matcher = sidebarFilter.matcher()
        let pins = pinnedItemIDs
        return sections.filter { SidebarSettings.shared.shows($0.title) }.compactMap { section in
            var items = query.isEmpty ? section.items : section.items.filter { matcher?.matches($0.name) ?? false }
            if sidebarOptions.mode == .loose, !query.isEmpty {
                // Names with the text as it was typed come before those that only have its letters.
                items = items.filter { $0.name.localizedCaseInsensitiveContains(query) } + items.filter { !$0.name.localizedCaseInsensitiveContains(query) }
            }
            if !pins.isEmpty {
                items = items.filter { pins.contains($0.id) } + items.filter { !pins.contains($0.id) }
            }
            return items.isEmpty && !query.isEmpty ? nil : SidebarSection(title: section.title, items: items)
        }
    }

    // MARK: Pinned items

    /// Where the pins are kept: on this Mac, per connection and database. Nothing of it goes to the server.
    @ObservationIgnored public var pinDefaults: UserDefaults = .standard

    /// The ids of the items pinned to the top of the list, for the database that is open.
    public private(set) var pinnedItemIDs: Set<String> = []

    private static let pinsKey = "sidebar.pinnedItems"
    private var pinsPlace: String { localListsPlace }
    /// The key of the open connection and database, for what is kept about its item list on this Mac.
    var localListsPlace: String { connection.id.uuidString + "/" + activeConnection.database + (shownSchema.map { "/" + $0 } ?? "") }

    // MARK: Item groups (see ItemGroups.swift)

    public internal(set) var itemGroups: [ItemGroup] = []
    public internal(set) var foldedGroups: Set<UUID> = []
    public var groupEditor: ItemGroupEditor?

    public func isPinned(_ item: SidebarItem) -> Bool { pinnedItemIDs.contains(item.id) }

    /// "Pin to top" and "Unpin from top" of an item's menu.
    public func togglePin(_ item: SidebarItem) {
        if pinnedItemIDs.contains(item.id) {
            pinnedItemIDs.remove(item.id)
        } else {
            pinnedItemIDs.insert(item.id)
        }
        var all = pinDefaults.dictionary(forKey: Self.pinsKey) as? [String: [String]] ?? [:]
        all[pinsPlace] = pinnedItemIDs.isEmpty ? nil : pinnedItemIDs.sorted()
        pinDefaults.set(all, forKey: Self.pinsKey)
    }

    /// Reads the pins of the open database. A pin whose item is gone is kept: the item may come back.
    private func loadPins() {
        let all = pinDefaults.dictionary(forKey: Self.pinsKey) as? [String: [String]] ?? [:]
        pinnedItemIDs = Set(all[pinsPlace] ?? [])
    }

    private func show(_ item: SidebarItem, inTabAt index: Int) {
        newTables[tabs[index].id] = nil
        tabs[index].kind = .item(name: item.name)
        tabs[index].customName = nil
        attachGrid(to: tabs[index].id, item)
    }

    /// The front tab, when it shows an item and has nothing waiting for Commit.
    private var steppableTab: Int? {
        guard let index = selectedIndex, !tabs[index].hasPendingChanges, case .item = tabs[index].kind else { return nil }
        return index
    }

    /// "Navigate > Go Back" has an item to go to.
    public var canGoBackInTab: Bool { steppableTab.map { !(tabHistory[tabs[$0].id]?.back.isEmpty ?? true) } ?? false }
    public var canGoForwardInTab: Bool { steppableTab.map { !(tabHistory[tabs[$0].id]?.forward.isEmpty ?? true) } ?? false }

    /// "Navigate > Go Back" (⌃⌘←): the item this tab showed before.
    public func goBackInTab() {
        step(back: true)
    }

    /// "Navigate > Go Forward" (⌃⌘→).
    public func goForwardInTab() {
        step(back: false)
    }

    private func step(back: Bool) {
        guard let index = steppableTab else { return }
        let id = tabs[index].id
        guard var history = tabHistory[id], let shown = tabItems[id] else { return }
        // An item that was deleted since is passed over.
        var target: SidebarItem?
        while target == nil, let next = back ? history.back.popLast() : history.forward.popLast() {
            if sections.contains(where: { $0.items.contains(next) }) { target = next }
        }
        guard let target else {
            tabHistory[id] = history
            return
        }
        if back { history.forward.append(shown) } else { history.back.append(shown) }
        tabHistory[id] = history
        selectedItemID = target.id
        show(target, inTabAt: index)
    }

    /// A double-click on an item: its tab stays when other items are clicked.
    public func keepItemOpen(_ item: SidebarItem) {
        openItem(item)
        if let index = selectedIndex { tabs[index].isKept = true }
    }

    /// Space in the item list: opens what is selected, each in a tab that stays.
    func openSelectedItems() -> Bool {
        let items = sections.flatMap(\.items).filter { selectedItemIDs.contains($0.id) }
        guard !items.isEmpty else { return false }
        items.forEach(keepItemOpen)
        return true
    }

    /// Whether that tab shows this item: a sequence and a table can have the same name.
    func shows(_ tab: WorkspaceTab, _ item: SidebarItem) -> Bool {
        tab.kind == .item(name: item.name) && tabItems[tab.id].map { $0.id == item.id && $0.schema == item.schema } ?? true
    }

    /// A sequence or type was made or changed: its tab is now the tab of that item.
    func objectSaved(_ item: SidebarItem, inTab tab: UUID) {
        guard let index = tabs.firstIndex(where: { $0.id == tab }) else { return }
        tabItems[tab] = item
        tabs[index].kind = .item(name: item.name)
        tabs[index].hasPendingChanges = false
        if selectedTabID == tab { selectedItemID = item.id }
    }

    /// Shows an item. A plain click reuses the current tab when that is an empty
    /// tab or an item tab without pending changes; `inNewTab` always opens one.
    public func openItem(_ item: SidebarItem, inNewTab: Bool = false) {
        selectedItemID = item.id
        noteOpened(item)
        // With two panes the item opens in the active one, also when the other shows it: that is how two tables are compared.
        if let existing = activeTabs.first(where: { shows($0, item) }), !inNewTab {
            selectedTabID = existing.id
            return
        }
        if !inNewTab, let index = selectedIndex, !tabs[index].hasPendingChanges, !tabs[index].isKept {
            switch tabs[index].kind {
            case .empty, .item, .newTable:
                // The item this tab showed can be gone back to.
                if case .item = tabs[index].kind, let shown = tabItems[tabs[index].id], shown.id != item.id {
                    tabHistory[tabs[index].id, default: ([], [])].back.append(shown)
                    tabHistory[tabs[index].id]?.forward = []
                }
                show(item, inTabAt: index)
                return
            case .query, .definition, .overview, .diagram:
                break
            }
        }
        if !inNewTab, let reusable = activeTabs.first(where: { $0.kind == .empty }) {
            if let index = tabs.firstIndex(where: { $0.id == reusable.id }) {
                tabs[index].kind = .item(name: item.name)
                selectedTabID = reusable.id
                attachGrid(to: reusable.id, item)
                return
            }
        }
        // An editor or a tab with changes is in front: a table tab that nothing waits in takes the item.
        if !inNewTab, let free = activeTabs.last(where: { tab in
            guard case .item = tab.kind else { return false }
            return !tab.hasPendingChanges && !tab.isKept
        }), let index = tabs.firstIndex(where: { $0.id == free.id }) {
            if let shown = tabItems[free.id] {
                tabHistory[free.id, default: ([], [])].back.append(shown)
                tabHistory[free.id]?.forward = []
            }
            selectedTabID = free.id
            show(item, inTabAt: index)
            return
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
        var tab = WorkspaceTab(kind: kind)
        tab.pane = activePane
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
        let shown = activeTabs
        guard shown.indices.contains(number - 1) else { return }
        selectedTabID = shown[number - 1].id
    }

    /// Shows the next tab; after the last one comes the first.
    public func selectNextTab() {
        step(by: 1)
    }

    public func selectPreviousTab() {
        step(by: -1)
    }

    private func step(by offset: Int) {
        let shown = activeTabs
        guard let index = shown.firstIndex(where: { $0.id == selectedTabID }), shown.count > 1 else { return }
        selectedTabID = shown[(index + offset + shown.count) % shown.count].id
    }

    /// Closes a tab. The tab to its right is shown next, or the one to its left when it was the last.
    /// The tab whose close waits for the user's word, because it has changes that are not committed.
    public var closeToConfirm: UUID?

    /// Closes a tab; one with changes that are not committed asks first (`closeToConfirm`).
    public func closeTab(_ id: UUID, discardingChanges: Bool = false) {
        if !discardingChanges, let query = queries[id] { autoSave(query) }
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        if tabs[index].hasPendingChanges, !discardingChanges {
            selectedTabID = id
            closeToConfirm = id
            return
        }
        closeToConfirm = nil
        // The last tab of a pane takes the pane with it, and the other pane's tab is in front.
        let next = neighbour(of: id) ?? shownTab(in: 1 - tabs[index].pane)?.id
        let wasSelected = selectedTabID == id
        tabs.remove(at: index)
        if wasSelected { selectedTabID = next }
    }

    public func closeCurrentTab() {
        if let id = selectedTabID {
            closeTab(id)
        }
    }

    public func closeOtherTabs(than id: UUID) {
        guard tabs.contains(where: { $0.id == id }) else { return }
        closeTabs(tabs.filter { $0.id != id && $0.pane == pane(of: id) }, keeping: id)
    }

    public func closeTabs(rightOf id: UUID) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        closeTabs(tabs[(index + 1)...].filter { $0.pane == tabs[index].pane }, keeping: id)
    }

    private func pane(of id: UUID) -> Int? { tabs.first { $0.id == id }?.pane }

    public func closeAllTabs() {
        closeTabs(tabs, keeping: nil)
    }

    // MARK: Care for changes and for the link (see WorkspaceCare.swift)

    /// The question before a step that loses changes.
    public var losing: LosingStep?
    /// The question whether to connect again after the connection was lost.
    public var asksToReconnect = false
    @ObservationIgnored var isCheckingLink = false
    @ObservationIgnored var keepAlive: Task<Void, Never>?
    @ObservationIgnored var keepAliveInterval = Duration.seconds(30)
    /// The workspaces of the app's other windows.
    @ObservationIgnored var otherWorkspaces: () -> [WorkspaceModel] = { [] }
    /// The cipher of the encrypted connection; empty without one.
    public private(set) var cipher = ""

    /// Moves a tab so that it sits where `target` is now.
    public func moveTab(_ id: UUID, to target: UUID) {
        guard id != target,
              let from = tabs.firstIndex(where: { $0.id == id }),
              let to = tabs.firstIndex(where: { $0.id == target }) else { return }
        if tabs[from].pane != tabs[to].pane { return move(id, toPane: tabs[to].pane, before: target) }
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

    /// `nil` follows the app; "light" or "dark" is only for this connection.
    public func setAppearance(_ mode: String?) {
        guard mode != connection.look.mode else { return }
        connection.look.mode = mode
        persist(connection)
    }

    /// Takes over a connection that was edited elsewhere (the connection form).
    public func update(_ connection: SavedConnection) {
        guard connection.id == self.connection.id else { return }
        self.connection = connection
    }

    // MARK: Console

    public func log(_ text: String, at time: Date = Date(), kind: ConsoleEntry.Kind = .note, elapsedMs: Double? = nil, failed: Bool = false) {
        console.append(ConsoleEntry(time: time, text: text, kind: kind, elapsedMs: elapsedMs, failed: failed))
        if let elapsedMs { networkStats.add(elapsedMs, failed: failed) }
        // The log is for looking back a while, not for ever.
        if console.count > Self.consoleLimit {
            console.removeFirst(console.count - Self.consoleLimit)
        }
    }

    static let consoleLimit = 1000
    static let longStatement = 2000

    /// A statement that was sent; of a very long one only the beginning, with a note.
    func logStatement(_ sql: String, outcome: String? = nil, kind: ConsoleEntry.Kind, at time: Date = Date(), elapsedMs: Double? = nil, failed: Bool = false) {
        let line = SQLScanner.oneLine(sql)
        let shown = line.count > Self.longStatement
            ? "\(line.prefix(Self.longStatement))… -- the first \(Self.longStatement.formatted()) of \(line.count.formatted()) characters" : line
        log(shown + (outcome.map { " -- \($0)" } ?? ""), at: time, kind: kind, elapsedMs: elapsedMs, failed: failed)
    }

    /// Lists what the connection tells of.
    func listen(to backend: WorkspaceBackend) {
        backend.statementLog?.onSent { [weak self] line in
            // In the order they were sent.
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.logStatement(line.text, kind: .background, at: line.time, elapsedMs: line.elapsedMs, failed: line.failed)
                }
            }
        }
    }

    /// Asks the server for a sign of life and notes how long that took.
    public func measureRoundTrip() async {
        guard let backend, link == .connected else { return }
        let began = Date()
        guard (try? await backend.ping()) != nil else { return }
        networkStats.roundTripMs = Date().timeIntervalSince(began) * 1000
    }

    /// The lines the log's switch lets through.
    public var shownConsole: [ConsoleEntry] {
        switch consoleFilter {
        case .all: console
        case .queries: console.filter { $0.kind == .query }
        case .background: console.filter { $0.kind == .background }
        }
    }

    public enum ConsoleFilter: String, CaseIterable, Sendable {
        case all = "All"
        case queries = "Queries"
        case background = "Background"
    }

    public var consoleFilter = ConsoleFilter.all

    public func clearConsole() {
        console.removeAll()
    }
}
