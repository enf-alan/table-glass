import Foundation
import Testing
@testable import TableGlassKit

private final class ItemBackend: WorkspaceBackend, ItemManaging, StructureEditing, @unchecked Sendable {
    func definition(table: String, schema: String?) async throws -> TableDefinition {
        TableDefinition(columns: [StructureColumn(name: "id", dataType: "integer")], indexes: [])
    }
    func previewStructure(table: String, schema: String?, edits: [StructureEdit]) throws -> [String] { ["CREATE \(table);"] }
    func applyStructure(table: String, schema: String?, edits: [StructureEdit]) async throws {
        if case .createTable? = edits.first { tables.append(table) }
    }
    var dataTypes: [String] { ["integer"] }
    var hasColumnComments: Bool { false }

    var tables = ["orders", "customers", "notes"]
    var applied: [[ItemOperationRequest]] = []
    var failure: String?

    func serverVersion() async throws -> String { "Fake 1.0" }
    func loadItems() async throws -> [SidebarSection] {
        [
            SidebarSection(title: "Tables", items: tables.map { SidebarItem(name: $0, kind: .table, group: "Tables") }),
            SidebarSection(title: "Views", items: [SidebarItem(name: "recent", kind: .view, group: "Views")]),
            SidebarSection(title: "Functions", items: [SidebarItem(name: "total", kind: .function, group: "Functions")]),
        ]
    }
    func disconnect() async {}

    func previewItemOperations(_ operations: [ItemOperationRequest]) throws -> [String] {
        operations.map { "\($0.action) \($0.item.name);" }
    }

    func applyItemOperations(_ operations: [ItemOperationRequest]) async throws {
        if let failure { throw ConnectionFailure(failure) }
        applied.append(operations)
        for operation in operations {
            switch operation.action {
            case .delete: tables.removeAll { $0 == operation.item.name }
            case .resetCounter: break
            case .clone(let name, _): tables.append(name)
            case .truncate: break
            }
        }
    }

    var itemOptions: ItemOptions { ItemOptions(cascade: true, restartIdentity: true) }
    func quotedName(of item: SidebarItem) -> String { "\"\(item.name)\"" }
}

private struct ItemConnector: WorkspaceConnector {
    let backend: ItemBackend
    func open(_ connection: SavedConnection) async throws -> WorkspaceBackend { backend }
}

@MainActor
@Suite("Item list: delete, truncate and clone")
struct ItemOperationsTests {
    private func connected() async -> (WorkspaceModel, ItemBackend) {
        let backend = ItemBackend()
        let model = WorkspaceModel(connection: SavedConnection(driver: .postgres), connector: ItemConnector(backend: backend))
        await model.connect()
        return (model, backend)
    }

    private func item(_ model: WorkspaceModel, _ name: String) -> SidebarItem {
        model.sections.flatMap(\.items).first { $0.name == name }!
    }

    @Test("Delete and Truncate wait for Commit; Discard forgets them")
    func pending() async {
        let (model, backend) = await connected()
        model.ask(.delete, for: item(model, "notes"))
        model.dialogCascade = true
        await model.confirmItemDialog()
        model.ask(.truncate, for: item(model, "orders"))
        model.dialogRestartIdentity = true
        await model.confirmItemDialog()
        #expect(model.itemDialog == nil)
        #expect(backend.applied.isEmpty)
        #expect(model.pendingAction(for: item(model, "notes")) == .delete(cascade: true, ignoreForeignKeys: false))
        #expect(model.pendingAction(for: item(model, "orders")) == .truncate(cascade: false, restartIdentity: true))
        // The tick boxes start empty in every window.
        model.ask(.delete, for: item(model, "orders"))
        #expect(!model.dialogCascade)
        // A second mark on the same item takes the place of the first.
        await model.confirmItemDialog()
        #expect(model.pendingItemOperations.count == 2)
        #expect(model.pendingAction(for: item(model, "orders")) == .delete(cascade: false, ignoreForeignKeys: false))
        model.previewItemOperations()
        #expect(model.itemPreview?.count == 2)
        model.discardItemOperations()
        #expect(!model.hasPendingItemOperations)
    }

    @Test("Commit runs what waits, closes the tabs of deleted items and reads the list again")
    func commit() async {
        let (model, backend) = await connected()
        model.openItem(item(model, "notes"))
        model.openItem(item(model, "orders"), inNewTab: true)
        model.ask(.delete, for: item(model, "notes"))
        await model.confirmItemDialog()
        await model.commitItemOperations()
        #expect(backend.applied.count == 1)
        #expect(!model.hasPendingItemOperations)
        #expect(!model.sections.flatMap(\.items).contains { $0.name == "notes" })
        #expect(model.tabs.map(\.title) == ["orders"])
    }

    @Test("A commit the server refuses keeps the mark and says why")
    func refused() async {
        let (model, backend) = await connected()
        backend.failure = "other objects depend on it"
        model.ask(.delete, for: item(model, "orders"))
        await model.confirmItemDialog()
        await model.commitItemOperations()
        #expect(model.itemProblem == "other objects depend on it")
        #expect(model.pendingItemOperations.count == 1)
    }

    @Test("Clone is made at once; a failure stays in the window")
    func clone() async {
        let (model, backend) = await connected()
        model.ask(.clone, for: item(model, "orders"))
        #expect(model.cloneName == "orders_copy")
        backend.failure = "already exists"
        await model.confirmItemDialog()
        #expect(model.itemDialogProblem == "already exists")
        #expect(model.itemDialog != nil)
        backend.failure = nil
        model.cloneName = " orders_2 "
        model.cloneWithRows = false
        await model.confirmItemDialog()
        #expect(model.itemDialog == nil)
        #expect(backend.applied.last == [ItemOperationRequest(item: item(model, "orders"), action: .clone(name: "orders_2", withRows: false))])
        #expect(model.selectedItem?.name == "orders_2")
    }

    @Test("New Table opens a tab that becomes the table's tab after the commit")
    func newTable() async {
        let (model, _) = await connected()
        #expect(model.canCreateTable)
        model.newTable()
        #expect(model.selectedTab?.kind == .newTable)
        #expect(model.selectedTab?.title == "New Table")
        guard let structure = model.currentStructure else {
            Issue.record("no structure")
            return
        }
        #expect(structure.isNew)
        structure.tableName = "fresh"
        structure.add()
        #expect(model.selectedTab?.hasPendingChanges == true)
        await structure.commit()
        #expect(model.selectedTab?.kind == .item(name: "fresh"))
        #expect(model.selectedTab?.hasPendingChanges == false)
        #expect(model.newTables.isEmpty)
        // An unused new-table tab is taken by the next item that is opened.
        model.newTable()
        let tab = model.selectedTabID
        model.openItem(item(model, "orders"))
        #expect(model.selectedTabID == tab)
        #expect(model.selectedTab?.kind == .item(name: "orders"))
        #expect(model.newTables.isEmpty)
        // Closing the tab forgets the table that was being made.
        model.newTable()
        model.closeTab(model.selectedTabID!)
        #expect(model.newTables.isEmpty)
    }

    @Test("Only tables are emptied and copied; functions are only deleted; scripts go to the clipboard text")
    func limits() async {
        let (model, _) = await connected()
        model.ask(.truncate, for: item(model, "recent"))
        #expect(model.itemDialog == nil)
        model.ask(.delete, for: item(model, "total"))
        #expect(model.itemDialog?.item.name == "total")
        model.ask(.delete, for: item(model, "recent"))
        #expect(model.itemDialog?.kind == .delete)
        model.copyScript(.selectTop100, for: item(model, "orders"))
        #expect(model.copiedScript == "SELECT * FROM \"orders\" LIMIT 100;")
    }
}
