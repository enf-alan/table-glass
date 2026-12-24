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
        model.pinDefaults = UserDefaults(suiteName: "tg-schema-\(UUID())")!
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
        #expect(model.completionCatalog.tables.contains("sales"))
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
