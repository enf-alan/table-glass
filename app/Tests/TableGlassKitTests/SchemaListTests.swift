import Foundation
import Testing
@testable import TableGlassKit

private final class SchemaBackend: WorkspaceBackend, SchemaListing, TableBrowsing, @unchecked Sendable {
    var schemas = ["public": ["orders", "customers"], "sales": ["orders", "notes"]]
    var used: String?
    var columnReads = 0

    func serverVersion() async throws -> String { "Fake 1.0" }
    func disconnect() async {}
    var browser: TableBrowsing? { self }

    private func items(_ schema: String) -> [SidebarSection] {
        SidebarLayout.sections((schemas[schema] ?? []).map { SidebarItem(name: $0, kind: .table, group: "Tables", schema: schema) })
    }
    func loadItems() async throws -> [SidebarSection] { items(used ?? "public") }

    var hasSchemas: Bool { true }
    func listSchemas(includingSystem: Bool) async throws -> [SchemaEntry] {
        (schemas.keys.sorted() + (includingSystem ? ["pg_catalog"] : [])).map { SchemaEntry(name: $0, isDefault: $0 == used ?? "public") }
    }
    func useSchema(_ name: String?) async throws { used = name }
    func createSchemaStatement(_ name: String) -> String { "CREATE SCHEMA \(name);" }
    func createSchema(named name: String) async throws {
        if schemas[name] != nil { throw ConnectionFailure("schema \"\(name)\" already exists") }
        schemas[name] = []
    }
    func loadItems(inSchema name: String) async throws -> [SidebarSection] { items(name) }

    func columnInfo(table: String, schema: String?) async throws -> [GridColumnInfo] {
        columnReads += 1
        return [GridColumnInfo(name: "id", isPrimaryKey: true, isNullable: false), GridColumnInfo(name: "city", isPrimaryKey: false, isNullable: true)]
    }
    func previewEdits(table: String, schema: String?, edits: GridEditSet) throws -> [String] { [] }
    func applyEdits(table: String, schema: String?, edits: GridEditSet) async throws {}
    func fetchPage(table: String, schema: String?, filters: [GridFilter], sorts: [GridSort], limit: Int, offset: Int) async throws -> GridPage { GridPage(columns: [], rows: []) }
    func countRows(table: String, schema: String?, filters: [GridFilter]) async throws -> Int { 0 }
}

private struct SchemaConnector: WorkspaceConnector {
    let backend: SchemaBackend
    func open(_ connection: SavedConnection) async throws -> WorkspaceBackend { backend }
}

@MainActor
@Suite("Schemas, recent items and the search of the item list", .serialized)
struct SchemaListTests {
    private func connected() async -> (WorkspaceModel, SchemaBackend) {
        let backend = SchemaBackend()
        let model = WorkspaceModel(connection: SavedConnection(driver: .postgres), connector: SchemaConnector(backend: backend))
        model.pinDefaults = UserDefaults(suiteName: testSuite("tg-schema-\(UUID())"))!
        await model.connect()
        return (model, backend)
    }

    private func names(_ model: WorkspaceModel) -> [String] { model.visibleSections.flatMap(\.items).map(\.name) }

    @Test("Another schema shows its items; a table of the same name gets a tab of its own; the start schema is kept apart")
    func switching() async {
        let (model, backend) = await connected()
        #expect(model.currentSchema == "public" && model.schemas.map(\.name) == ["public", "sales"])
        model.openItem(model.sections[0].items.first { $0.name == "orders" }!)
        model.togglePin(model.sections[0].items[0])
        await model.showSchema("sales")
        #expect(backend.used == "sales" && names(model) == ["notes", "orders"])
        #expect(model.pinnedItemIDs.isEmpty)
        #expect(model.schemas.first(where: \.isDefault)?.name == "public")
        model.openItem(model.sections[0].items.first { $0.name == "orders" }!, inNewTab: true)
        #expect(model.tabs.count == 2)
        model.openItem(model.sections[0].items.first { $0.name == "orders" }!)
        #expect(model.tabs.count == 2 && model.selectedIndex == 1)
        await model.showSchema("public")
        #expect(backend.used == nil && model.pinnedItemIDs.count == 1)
    }

    @Test("A new schema is made and shown; an empty or taken name is refused")
    func making() async {
        let (model, _) = await connected()
        model.askNewSchema()
        await model.createSchema()
        #expect(model.newSchemaProblem != nil && model.showsNewSchema)
        model.newSchemaName = "sales"
        await model.createSchema()
        #expect(model.newSchemaProblem?.contains("already exists") == true && model.showsNewSchema)
        model.newSchemaName = " stock "
        await model.createSchema()
        #expect(!model.showsNewSchema && model.currentSchema == "stock" && model.sections.isEmpty)
    }

    @Test("The editor suggests the tables of another schema behind its name")
    func suggestions() async {
        let (model, _) = await connected()
        await model.schemaLoad?.value
        #expect(model.completionCatalog.columns["sales"] == ["notes", "orders"])
        #expect(model.completionCatalog.schemas == ["sales"])
    }

    @Test("The editor knows the columns of the table opened last, also after a reload, and of tables past the read-ahead limit")
    func activeTableColumns() async throws {
        let (model, backend) = await connected()
        // "zz_last" is behind the limit in the list.
        backend.schemas["public"] = (0..<WorkspaceModel.columnReadAheadLimit).map { "t\(1000 + $0)" } + ["zz_last"]
        await model.reloadItems()
        await model.waitForColumnNames()
        #expect(model.completionCatalog.active.isEmpty && model.completionCatalog.columns["zz_last"] == nil)
        let last = try #require(model.sections.flatMap(\.items).first { $0.name == "zz_last" })
        model.openItem(last)
        model.newTab(.query)
        await model.waitForColumnNames()
        #expect(model.completionCatalog.active == ["id", "city"])
        let query = try #require(model.currentQuery)
        query.text = "select ci"
        query.selection = NSRange(location: 9, length: 0)
        #expect(SQLCompleter.suggestions(text: query.text, caret: 9, catalog: query.catalog())?.items.first == "city")
        await model.reloadItems()
        await model.waitForColumnNames()
        #expect(model.completionCatalog.active == ["id", "city"])
        // Named in the statement: read when it is asked for, once.
        query.text = "select ci from zz_last"
        let reads = backend.columnReads
        _ = query.catalog()
        _ = query.catalog()
        await model.waitForColumnNames()
        #expect(backend.columnReads == reads + 1 && query.catalog().columns["zz_last"] == ["id", "city"])
    }

    @Test("The search is loose at first, with the closest names in front; its options narrow it")
    func searching() async {
        let (model, backend) = await connected()
        backend.schemas["public"] = ["border_info", "orders", "other_readers", "Orders2", "notes"]
        await model.reloadItems()
        model.sidebarSearch = "ord"
        #expect(names(model) == ["border_info", "orders", "Orders2", "other_readers"])
        model.sidebarSearch = "ordrs"
        #expect(names(model) == ["orders", "Orders2", "other_readers"])
        model.sidebarOptions.mode = .contains
        #expect(names(model).isEmpty)
        model.sidebarSearch = "Orders"
        model.sidebarOptions.matchesCase = true
        #expect(names(model) == ["Orders2"])
        model.sidebarOptions.isRegex = true
        model.sidebarSearch = "^o.*s$"
        #expect(names(model) == ["orders", "other_readers"])
        model.sidebarSearch = "("
        #expect(model.sidebarFilter.problem != nil && names(model).isEmpty)
    }

    @Test("A double-clicked item keeps its tab; the recent items come newest first and are remembered")
    func keeping() async {
        let (model, backend) = await connected()
        model.recentDelay = 0
        let items = model.sections[0].items
        model.openItem(items[0])
        model.openItem(items[1])
        #expect(model.tabs.count == 1)
        model.keepItemOpen(items[1])
        model.openItem(items[0])
        #expect(model.tabs.count == 2)
        #expect(model.recentItems.isEmpty)
        SidebarSettings.shared.showsRecent = true
        defer { SidebarSettings.shared.showsRecent = false }
        for _ in 0..<400 where model.recentItems.first?.name != items[0].name || model.recentItems.count < 2 { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(model.recentItems.map(\.name) == [items[0].name, items[1].name])
        let again = WorkspaceModel(connection: model.connection, connector: SchemaConnector(backend: backend))
        again.pinDefaults = model.pinDefaults
        await again.connect()
        #expect(again.recentItems.map(\.name) == [items[0].name, items[1].name])
    }

    @Test("Columns are read when a table is opened up, in the order that was chosen")
    func columns() async throws {
        let (model, _) = await connected()
        let item = model.sections[0].items[0]
        model.toggleColumns(of: item)
        for _ in 0..<400 where model.columns(under: item).isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        #expect(model.columns(under: item).map(\.name) == ["id", "city"])
        SidebarSettings.shared.sortsColumnsByName = true
        defer { SidebarSettings.shared.sortsColumnsByName = false }
        #expect(model.columns(under: item).map(\.name) == ["city", "id"])
        model.toggleColumns(of: item)
        #expect(model.expandedItems.isEmpty)
    }
}

@MainActor
@Suite("Links from other apps")
struct ConnectionLinkTests {
    @Test("A link says where to go: schema, table, filter, window; the password stays out of the connection")
    func reading() throws {
        let link = try ConnectionLink("postgres://ada:p%40ss@db.example.test:5433/shop?windowMode=tabbed&lazyload=true&schema=sales&table=orders&column=status&operation=not%20equal&name=Shop".replacingOccurrences(of: "not%20equal", with: "!="))
        #expect(link.password == "p@ss" && link.connection.user == "ada" && link.connection.name == "Shop" && link.connection.database == "shop")
        #expect(link.opensInFrontWindow && link.landing.loadsLazily)
        #expect(link.landing.schema == "sales" && link.landing.item == "orders" && link.landing.filter == .compare(column: "status", .notEqual, value: ""))
        let plain = try ConnectionLink("postgres://ada@db.example.test:5433/shop")
        #expect(!plain.opensInFrontWindow && plain.landing == .init() && plain.password == nil)
        #expect(plain.connection.id == link.connection.id, "the same place keeps its history")
        #expect(try ConnectionLink("postgres://ada@db.example.test:5433/other").connection.id != plain.connection.id)
        #expect(try ConnectionLink("mysql://a@h/d?view=v&condition=id%20%3E%205&column=x").landing.filter == .raw("id > 5"))
        #expect(throws: ConnectionLink.UnknownOperation.self) { try ConnectionLink("mysql://a@h/d?table=t&column=c&operator=drop") }
        #expect(throws: ConnectionURL.ParseError.self) { try ConnectionLink("https://example.test") }
        let mongo = try ConnectionLink("mongodb://ada:secret@h.test:27017/shop?authSource=admin&item=customers")
        #expect(mongo.password == "secret" && mongo.connection.url == "mongodb://ada@h.test:27017/shop?authSource=admin" && mongo.landing.item == "customers")
    }

    @Test("A link opens its table with the filter; what is not there is said")
    func landing() async throws {
        let backend = SchemaBackend()
        let model = WorkspaceModel(connection: SavedConnection(driver: .postgres), connector: SchemaConnector(backend: backend))
        model.pinDefaults = UserDefaults(suiteName: testSuite("tg-link-\(UUID())"))!
        model.loadsLazily = true
        await model.connect()
        #expect(model.otherSchemas.isEmpty)
        model.newTab(.empty)
        await model.land(on: try ConnectionLink("postgres://h/d?schema=sales&table=NOTES&column=id&operation=between&value=3,%209").landing)
        #expect(model.currentSchema == "sales" && model.tabs.count == 1 && model.selectedTab?.kind == .item(name: "notes"))
        #expect(model.currentGrid?.appliedFilters == [GridFilter(.compare(column: "id", .between, values: ["3", "9"]))])
        await model.land(on: try ConnectionLink("postgres://h/d?table=orders&raw=id%3E5").landing)
        #expect(model.tabs.count == 2 && model.currentGrid?.appliedFilters == [GridFilter(.rawSQL("id>5"))])
        await model.land(on: try ConnectionLink("postgres://h/d?table=nothing").landing)
        #expect(model.lastProblem?.contains("nothing") == true && model.tabs.count == 2)
        await model.land(on: try ConnectionLink("postgres://h/d?schema=gone&table=orders").landing)
        #expect(model.lastProblem?.contains("gone") == true)
    }

    @Test("A SQLite file is told by its first bytes or its name; an SSH server as database host is noticed")
    func files() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, text, isFile) in [("a.bin", "SQLite format 3\0rest", true), ("b.db", "", true), ("c.json", "{}", false)] {
            let file = folder.appendingPathComponent(name)
            try Data(text.utf8).write(to: file)
            #expect(ConnectionLink.isSQLiteFile(file) == isFile, "\(name)")
        }
        #expect(ConnectionLink(file: folder.appendingPathComponent("b.db")).connection.title == "b.db")

        var c = SavedConnection(driver: .postgres)
        c.ssh.host = "Box.example.test"; c.host = "box.example.test"
        #expect(!c.namesSSHServerAsHost)
        c.ssh.isEnabled = true
        #expect(c.namesSSHServerAsHost)
        c.host = "127.0.0.1"
        #expect(!c.namesSSHServerAsHost)
    }
}
