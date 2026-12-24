import Foundation
import Testing
@testable import TableGlassKit

private final class DefinitionBackend: WorkspaceBackend, DefinitionReading, @unchecked Sendable {
    var failure: String?
    var reads = 0

    func serverVersion() async throws -> String { "Fake 1.0" }
    func loadItems() async throws -> [SidebarSection] {
        [
            SidebarSection(title: "Functions", items: [SidebarItem(name: "total", kind: .function, group: "Functions")]),
            SidebarSection(title: "Tables", items: [SidebarItem(name: "orders", kind: .table, group: "Tables")]),
            SidebarSection(title: "Views", items: [SidebarItem(name: "recent", kind: .view, group: "Views")]),
        ]
    }
    func disconnect() async {}

    func hasDefinition(_ item: SidebarItem) -> Bool { item.kind != .table }
    func definition(of item: SidebarItem) async throws -> String {
        reads += 1
        if let failure { throw ConnectionFailure(failure) }
        return "CREATE \(item.name);"
    }
}

private struct DefinitionConnector: WorkspaceConnector {
    let backend: DefinitionBackend
    func open(_ connection: SavedConnection) async throws -> WorkspaceBackend { backend }
}

@MainActor
@Suite("Definitions of functions and views")
struct DefinitionTests {
    private func connected() async -> (WorkspaceModel, DefinitionBackend) {
        let backend = DefinitionBackend()
        let model = WorkspaceModel(connection: SavedConnection(driver: .postgres), connector: DefinitionConnector(backend: backend))
        await model.connect()
        return (model, backend)
    }

    private func item(_ model: WorkspaceModel, _ name: String) -> SidebarItem {
        model.sections.flatMap(\.items).first { $0.name == name }!
    }

    @Test("A function's tab reads its definition; a failure is kept and a new read clears it")
    func functionTab() async {
        let (model, backend) = await connected()
        model.openItem(item(model, "total"))
        guard let definition = model.currentDefinition else {
            Issue.record("no definition for the tab")
            return
        }
        #expect(definition.isFirstLoad)
        backend.failure = "not allowed"
        await definition.load()
        #expect(definition.error == "not allowed" && definition.text.isEmpty && !definition.isFirstLoad)
        backend.failure = nil
        await definition.load()
        #expect(definition.error == nil && definition.text == "CREATE total;")
        // Another item in the same tab takes the definition away.
        model.openItem(item(model, "orders"))
        #expect(model.currentDefinition == nil)
        #expect(model.definitions.isEmpty)
    }

    @Test("Closing the tab forgets the definition; which items have one comes from the database")
    func lifetime() async {
        let (model, _) = await connected()
        #expect(model.hasDefinition(item(model, "recent")))
        #expect(!model.hasDefinition(item(model, "orders")))
        model.openItem(item(model, "total"))
        #expect(model.definitions.count == 1)
        model.closeTab(model.selectedTabID!)
        #expect(model.definitions.isEmpty)
    }

    @Test("Creation goes to the clipboard text; a failure is said")
    func creation() async {
        let (model, backend) = await connected()
        await model.copyCreation(of: item(model, "recent"))
        #expect(model.copiedScript == "CREATE recent;")
        backend.failure = "hidden"
        await model.copyCreation(of: item(model, "total"))
        #expect(model.itemProblem == "hidden")
    }
}
