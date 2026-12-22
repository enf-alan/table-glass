import Foundation
import Testing
@testable import TableGlassKit

private final class Server: @unchecked Sendable {
    var names = ["app", "app_test", "logs"]
    var opened: [String] = []
    var failure: String?
}

private struct SwitchBackend: WorkspaceBackend, DatabaseSwitching {
    let server: Server
    let database: String

    func serverVersion() async throws -> String { "Fake 1.0" }
    func loadItems() async throws -> [SidebarSection] {
        [SidebarSection(title: "Tables", items: [SidebarItem(name: "\(database)_table", kind: .table, group: "Tables")])]
    }
    func disconnect() async {}

    func listDatabases() async throws -> [DatabaseEntry] {
        server.names.map { DatabaseEntry(name: $0, isCurrent: $0 == database) }
    }
    var managesDatabases: Bool { true }
    func createDatabase(named name: String) async throws {
        if let failure = server.failure { throw ConnectionFailure(failure) }
        server.names.append(name)
    }
    func dropDatabase(named name: String) async throws {
        if let failure = server.failure { throw ConnectionFailure(failure) }
        server.names.removeAll { $0 == name }
    }
}

private struct SwitchConnector: WorkspaceConnector {
    let server: Server
    func open(_ connection: SavedConnection) async throws -> WorkspaceBackend {
        server.opened.append(connection.database)
        return SwitchBackend(server: server, database: connection.database)
    }
}

@MainActor
@Suite("Database switcher")
struct DatabaseSwitcherTests {
    private func connected() async -> (WorkspaceModel, Server) {
        let server = Server()
        var connection = SavedConnection(driver: .postgres)
        connection.database = "app"
        let model = WorkspaceModel(connection: connection, connector: SwitchConnector(server: server))
        await model.connect()
        return (model, server)
    }

    @Test("The list shows the server's databases with the open one picked; search narrows it")
    func list() async {
        let (model, _) = await connected()
        #expect(model.switchesDatabases)
        model.openDatabasePicker()
        await model.loadDatabases()
        #expect(model.showsDatabases)
        #expect(model.databases.map(\.name) == ["app", "app_test", "logs"])
        #expect(model.selectedDatabase == "app")
        model.moveDatabaseSelection(by: 1)
        #expect(model.selectedDatabase == "app_test")
        model.moveDatabaseSelection(by: 5)
        #expect(model.selectedDatabase == "logs")
        model.moveDatabaseSelection(by: -9)
        #expect(model.selectedDatabase == "app")
        model.databaseSearch = "LOG"
        #expect(model.visibleDatabases.map(\.name) == ["logs"])
    }

    @Test("Open moves the workspace to the database without changing the saved connection")
    func open() async {
        let (model, server) = await connected()
        model.openItem(model.sections[0].items[0])
        let editor = model.newTab(.query)
        await model.loadDatabases()
        model.showsDatabases = true
        // Return with a search typed opens the first match.
        model.databaseSearch = "logs"
        await model.openSelectedDatabase()
        #expect(!model.showsDatabases)
        #expect(server.opened == ["app", "logs"])
        #expect(model.connection.database == "app")
        #expect(model.activeConnection.database == "logs")
        #expect(model.sections.first?.items.map(\.name) == ["logs_table"])
        // The table tab of the old database is closed; the editor stays.
        #expect(model.tabs.map(\.id) == [editor])
        // A reconnect stays on the chosen database.
        await model.connect()
        #expect(server.opened.last == "logs")
    }

    @Test("Opening the database that is already open only closes the list")
    func sameDatabase() async {
        let (model, server) = await connected()
        await model.loadDatabases()
        model.showsDatabases = true
        await model.switchDatabase(to: "app")
        #expect(!model.showsDatabases)
        #expect(server.opened == ["app"])
    }

    @Test("A change that waits keeps the workspace where it is")
    func pendingRefuses() async {
        let (model, server) = await connected()
        model.pendingItemOperations = [
            ItemOperationRequest(item: model.sections[0].items[0], action: .truncate(cascade: false, restartIdentity: false))
        ]
        await model.loadDatabases()
        model.showsDatabases = true
        await model.switchDatabase(to: "logs")
        #expect(model.databaseProblem != nil)
        #expect(model.showsDatabases)
        #expect(server.opened == ["app"])
    }

    @Test("New makes a database; a failure and an empty name are said")
    func create() async {
        let (model, server) = await connected()
        await model.loadDatabases()
        model.newDatabaseName = "  "
        await model.createDatabase()
        #expect(model.databaseProblem == "The database needs a name.")
        server.failure = "permission denied"
        model.newDatabaseName = "fresh"
        await model.createDatabase()
        #expect(model.databaseProblem == "permission denied")
        #expect(model.newDatabaseName == "fresh")
        server.failure = nil
        await model.createDatabase()
        #expect(model.databaseProblem == nil && model.newDatabaseName == nil)
        #expect(model.databases.map(\.name).contains("fresh"))
        #expect(model.selectedDatabase == "fresh")
    }

    @Test("Drop needs the name typed, and never takes the open database")
    func drop() async {
        let (model, server) = await connected()
        await model.loadDatabases()
        model.askDrop("app")
        #expect(model.dropTarget == nil)
        #expect(model.databaseProblem != nil)
        model.askDrop("logs")
        #expect(model.dropTarget == "logs" && model.databaseProblem == nil)
        model.dropConfirmText = "log"
        await model.dropDatabase()
        #expect(server.names.contains("logs"))
        model.dropConfirmText = "logs"
        await model.dropDatabase()
        #expect(!server.names.contains("logs"))
        #expect(model.dropTarget == nil)
        #expect(model.databases.map(\.name) == ["app", "app_test"])
    }
}
