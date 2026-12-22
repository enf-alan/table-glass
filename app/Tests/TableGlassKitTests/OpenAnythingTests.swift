import Foundation
import Testing
@testable import TableGlassKit

private struct AnyBackend: WorkspaceBackend {
    func serverVersion() async throws -> String { "Fake 1.0" }
    func loadItems() async throws -> [SidebarSection] {
        [
            SidebarSection(title: "Tables", items: ["customers", "order_items", "orders"].map { SidebarItem(name: $0, kind: .table, group: "Tables") }),
            SidebarSection(title: "Views", items: [SidebarItem(name: "active_customers", kind: .view, group: "Views")]),
        ]
    }
    func disconnect() async {}
}

private struct AnyConnector: WorkspaceConnector {
    func open(_ connection: SavedConnection) async throws -> WorkspaceBackend { AnyBackend() }
}

@MainActor
@Suite("Open Anything")
struct OpenAnythingTests {
    @Test("Matching: exact, start, inside, letters in order, anchors")
    func matcher() {
        let score = AnythingMatcher.score
        #expect(score("orders", "") == 0)
        #expect(score("orders", "ORDERS") == 0)
        #expect(score("orders", "ord") == 1)
        #expect(score("customer_orders", "ord")! > score("orders", "ord")!)
        #expect(score("customers", "cstm")! >= 1000)
        #expect(score("customers", "xyz") == nil)
        #expect(score("customers", "srm") == nil)
        // Anchors.
        #expect(score("orders", "^ord") != nil)
        #expect(score("customer_orders", "^ord") == nil)
        #expect(score("customers", "ers$") != nil)
        #expect(score("order_items", "ers$") == nil)
        #expect(score("orders", "^orders$") == 0)
        #expect(score("orders", "^order$") == nil)
        #expect(score("orders", "^") == 0)
    }

    private func opened() async -> WorkspaceModel {
        let model = WorkspaceModel(connection: SavedConnection(driver: .postgres), connector: AnyConnector())
        await model.connect()
        model.openAnything(commands: [AnythingCommand("Open a Database...", "⌘K", #selector(AppCommands.openDatabase(_:)))])
        return model
    }

    @Test("Nothing typed lists everything; typing narrows with the best match first")
    func results() async {
        let model = await opened()
        #expect(model.showsAnything)
        #expect(model.anythingResults.map(\.title) == ["customers", "order_items", "orders", "active_customers", "Open a Database..."])
        model.anythingQuery = "ord"
        #expect(model.anythingResults.map(\.title) == ["orders", "order_items"])
        #expect(model.anythingPicked?.title == "orders")
        model.anythingQuery = "cust"
        #expect(model.anythingResults.map(\.title) == ["customers", "active_customers"])
        model.anythingQuery = "data"
        #expect(model.anythingResults.map(\.detail) == ["⌘K"])
        model.anythingQuery = "zzz"
        #expect(model.anythingResults.isEmpty && model.anythingPicked == nil)
    }

    @Test("Arrows move the pick, Tab completes, Return opens, ⌘Return opens in a new tab")
    func keys() async {
        let model = await opened()
        model.anythingQuery = "ord"
        model.moveAnythingSelection(by: 1)
        #expect(model.anythingPicked?.title == "order_items")
        model.moveAnythingSelection(by: 5)
        #expect(model.anythingPicked?.title == "order_items")
        model.moveAnythingSelection(by: -5)
        #expect(model.anythingPicked?.title == "orders")
        model.moveAnythingSelection(by: 1)
        model.completeAnything()
        #expect(model.anythingQuery == "order_items")
        model.openAnythingSelection()
        #expect(!model.showsAnything)
        #expect(model.tabs.map(\.title) == ["order_items"])
        #expect(model.selectedItemID == "Tables/order_items")

        model.openAnything(commands: [])
        #expect(model.anythingQuery.isEmpty)
        model.anythingQuery = "^orders"
        model.openAnythingSelection(inNewTab: true)
        #expect(model.tabs.map(\.title) == ["order_items", "orders"])
    }

    @Test("A command is handed to the window")
    func command() async {
        let model = await opened()
        var ran: [Selector] = []
        model.onCommand = { ran.append($0) }
        model.anythingQuery = "open a"
        model.openAnythingSelection()
        #expect(ran == [#selector(AppCommands.openDatabase(_:))])
        #expect(!model.showsAnything)
    }
}
