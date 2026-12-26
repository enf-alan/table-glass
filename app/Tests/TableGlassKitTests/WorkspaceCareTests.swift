import Foundation
import Testing
@testable import TableGlassKit

/// A table of `total` rows on a server that can go away.
private final class CareServer: WorkspaceBackend, TableBrowsing, RowEstimating, PageQueryPreviewing, @unchecked Sendable {
    var total = 1000
    var guess: Int?
    var isGone = false
    var refusesList = false
    private(set) var counts = 0
    private(set) var pings = 0
    private(set) var applied = 0

    var browser: TableBrowsing? { self }
    func serverVersion() async throws -> String { "Test 1" }
    func loadItems() async throws -> [SidebarSection] {
        try check()
        if refusesList { throw ConnectionFailure("permission denied") }
        return [SidebarSection(title: "Tables", items: ["orders", "people"].map { SidebarItem(name: $0, kind: .table, group: "Tables") })]
    }
    func disconnect() async {}
    func cipher() async -> String { "TLS_AES" }
    func ping() async throws {
        pings += 1
        try check()
    }

    private func check() throws { if isGone { throw ConnectionFailure("The connection is closed.") } }

    func columnInfo(table: String, schema: String?) async throws -> [GridColumnInfo] {
        [GridColumnInfo(name: "id", isPrimaryKey: true, isNullable: false), GridColumnInfo(name: "name", isPrimaryKey: false, isNullable: true)]
    }
    func previewEdits(table: String, schema: String?, edits: GridEditSet) throws -> [String] { edits.edits.map { _ in "UPDATE orders SET name = 1 WHERE id = 1" } }
    func applyEdits(table: String, schema: String?, edits: GridEditSet) async throws {
        try check()
        applied += 1
    }
    func fetchPage(table: String, schema: String?, filters: [GridFilter], sorts: [GridSort], limit: Int, offset: Int) async throws -> GridPage {
        try check()
        let end = min(offset + limit, total)
        let rows = offset < end ? (offset..<end).map { [GridValue.number("\($0 + 1)"), .text("n")] } : []
        return GridPage(columns: [GridColumn(name: "id", typeName: "int4"), GridColumn(name: "name", typeName: "text")], rows: rows)
    }
    func countRows(table: String, schema: String?, filters: [GridFilter]) async throws -> Int {
        counts += 1
        try check()
        return total
    }
    func estimateRows(table: String, schema: String?) async throws -> Int? { guess }
    func previewPage(table: String, schema: String?, filters: [GridFilter], sorts: [GridSort], limit: Int, offset: Int) throws -> [String] {
        ["SELECT * FROM \(table);", "SELECT COUNT(*) FROM \(table);"]
    }
}

private final class CareConnector: WorkspaceConnector, @unchecked Sendable {
    var servers: [CareServer]
    init(_ servers: [CareServer]) { self.servers = servers }
    func open(_ connection: SavedConnection) async throws -> WorkspaceBackend {
        if servers.isEmpty { throw ConnectionFailure("no server") }
        return servers.removeFirst()
    }
}

@MainActor
private func settings() -> AppSettings {
    let name = "tg-care-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: testSuite(name))!
    defaults.removePersistentDomain(forName: testSuite(name))
    return AppSettings(defaults: defaults)
}

@MainActor
private func workspace(_ servers: CareServer...) async -> WorkspaceModel {
    var connection = SavedConnection(driver: .postgres)
    connection.name = "Shop"
    let model = WorkspaceModel(connection: connection, connector: CareConnector(servers))
    model.settings = settings()
    await model.connect()
    return model
}

/// Opens a table and changes one cell of it.
@MainActor
private func edit(_ name: String, in model: WorkspaceModel) async -> TableGridModel {
    model.openItem(SidebarItem(name: name, kind: .table, group: "Tables"), inNewTab: true)
    let grid = model.currentGrid!
    await grid.load()
    grid.setText("changed", row: 0, column: 1)
    return grid
}

@MainActor
@Suite("Changes that would be lost")
struct LosingChangesTests {
    @Test("Closing several tabs asks when one of them has changes, and names them")
    func closingTabs() async {
        let model = await workspace(CareServer())
        let empty = model.newTab(.empty)
        _ = await edit("orders", in: model)
        model.closeOtherTabs(than: empty)
        #expect(model.tabs.count == 2)
        #expect(model.losing?.names == ["orders: 1 row"])
        #expect(model.losing?.message.contains("• orders: 1 row") == true)
        model.losing = nil
        #expect(model.tabs.count == 2)

        model.closeAllTabs()
        model.losing?.run()
        #expect(model.tabs.isEmpty)
        #expect(model.selectedTabID == nil)
    }

    @Test("Without changes nothing is asked")
    func nothingToLose() async {
        let model = await workspace(CareServer())
        model.newTab(.empty)
        #expect(model.unsavedNames.isEmpty)
        model.closeAllTabs()
        #expect(model.losing == nil)
        #expect(model.tabs.isEmpty)
    }

    @Test("Reload asks first, then throws the changes away and reads again")
    func reloading() async throws {
        let model = await workspace(CareServer())
        let grid = await edit("orders", in: model)
        model.reload(items: true)
        #expect(model.losing?.button == "Reload and Discard")
        #expect(grid.hasChanges)
        model.losing?.run()
        for _ in 0..<200 where grid.hasChanges { try await Task.sleep(for: .milliseconds(5)) }
        #expect(!grid.hasChanges)
    }
}

@MainActor
@Suite("The link to the server")
struct LinkTests {
    @Test("A lost connection is noticed after a failure, and a new one takes over with the changes")
    func lostAndFound() async throws {
        let old = CareServer(), new = CareServer()
        let model = await workspace(old, new)
        let grid = await edit("orders", in: model)
        #expect(model.cipher == "TLS_AES")
        old.isGone = true
        await grid.commitChanges()
        for _ in 0..<200 where model.link == .connected { try await Task.sleep(for: .milliseconds(5)) }
        #expect(model.asksToReconnect)
        #expect(model.lostReason?.contains("Shop was lost") == true)
        #expect(grid.hasChanges)

        await model.connect()
        #expect(model.link == .connected)
        #expect(!model.asksToReconnect)
        #expect(model.currentGrid === grid)
        #expect(grid.hasChanges)
        await grid.commitChanges()
        #expect(new.applied == 1)
        #expect(old.applied == 0)
        #expect(!grid.hasChanges)
    }

    @Test("A statement the server refuses is not a lost connection")
    func refusal() async {
        let server = CareServer()
        let model = await workspace(server)
        await model.checkLink()
        #expect(server.pings == 1)
        #expect(model.link == .connected)
    }

    @Test("An item list that cannot be read is said; a connection that is gone only asks to reconnect")
    func unreadableList() async {
        let refusing = CareServer()
        let open = await workspace(refusing)
        refusing.refusesList = true
        await open.reloadItems()
        #expect(open.lastProblem?.contains("permission denied") == true)
        #expect(open.link == .connected && !open.asksToReconnect)

        let gone = CareServer()
        let lost = await workspace(gone)
        gone.isGone = true
        await lost.reloadItems()
        #expect(lost.asksToReconnect)
        #expect(lost.lastProblem == nil)
    }

    @Test("Every connection that could not be opened is named; one the user cancelled is not")
    func failedConnections() {
        let failures = [("Shop", "no server"), ("Cache", ""), ("Books", "wrong password")].map { name, reason in
            var connection = SavedConnection(driver: .postgres)
            connection.name = name
            return OpenFailure(connection: connection, reason: reason)
        }
        #expect(OpenFailure.message(failures)?.title == "2 connections could not be opened")
        #expect(OpenFailure.message(failures)?.text == "Shop: no server\n\nBooks: wrong password")
        #expect(OpenFailure.message([failures[0]])?.title == "Could not connect to Shop")
        #expect(OpenFailure.message([failures[1]]) == nil)
    }

    @Test("An idle connection is asked for a sign of life, unless that is switched off")
    func keepAlive() async throws {
        let server = CareServer()
        let model = await workspace(server)
        model.keepAliveInterval = .milliseconds(10)
        model.settings?.keepsAlive = false
        model.keepLinkAlive()
        try await Task.sleep(for: .milliseconds(80))
        #expect(server.pings == 0)
        model.settings?.keepsAlive = true
        server.isGone = true
        for _ in 0..<400 where model.link == .connected { try await Task.sleep(for: .milliseconds(5)) }
        #expect(model.asksToReconnect)
        #expect(server.pings == 1)
    }

    @Test("Reconnect All connects the other workspaces that lost theirs")
    func reconnectAll() async throws {
        let first = await workspace(CareServer(), CareServer()), second = await workspace(CareServer(), CareServer())
        let third = await workspace(CareServer())
        first.otherWorkspaces = { [first, second, third] }
        first.linkWasLost("gone")
        #expect(first.othersLost.isEmpty)
        second.linkWasLost("gone")
        #expect(first.othersLost.count == 1)
        first.reconnect(all: true)
        for _ in 0..<400 where first.link != .connected || second.link != .connected { try await Task.sleep(for: .milliseconds(5)) }
        #expect(first.link == .connected)
        #expect(second.link == .connected)
    }
}

@MainActor
@Suite("The number of rows")
struct RowCountTests {
    private func grid(_ server: CareServer, over: Int?) async -> TableGridModel {
        let grid = TableGridModel(table: "orders", schema: nil, browser: server)
        grid.estimatesOver = { over }
        await grid.load()
        return grid
    }

    @Test("A big table shows the server's guess, and Count the exact number")
    func guess() async {
        let server = CareServer()
        server.guess = 990
        let grid = await grid(server, over: 500)
        #expect(grid.countText == "1-300 of ~990 rows")
        #expect(server.counts == 0)
        grid.openCount()
        await grid.countExactly()
        #expect(grid.countResult == "1,000 rows")
        #expect(grid.countText == "1-300 of 1,000 rows")
    }

    @Test("A small table, no guess, or the setting off counts")
    func exact() async {
        let server = CareServer()
        server.guess = 990
        #expect(await grid(server, over: 5000).countText == "1-300 of 1,000 rows")
        #expect(await grid(server, over: nil).countText == "1-300 of 1,000 rows")
        server.guess = nil
        #expect(await grid(server, over: 10).countText == "1-300 of 1,000 rows")
    }

    @Test("A guess that is too low does not end the pages; the last page tells the number")
    func paging() async {
        let server = CareServer()
        server.guess = 600
        let grid = await grid(server, over: 500)
        await grid.nextPage()
        #expect(grid.canGoForward)
        await grid.nextPage()
        await grid.nextPage()
        #expect(grid.countText == "901-1,000 of 1,000 rows")
        #expect(!grid.canGoForward)
    }
}

/// Answers a statement only when it is stopped.
private final class SlowRunner: QueryRunning, @unchecked Sendable {
    var usesBackslashEscapes = false
    private(set) var ran = 0
    private var stops = 0
    func run(sql: String, maxRows: Int?) async -> QueryOutcome {
        ran += 1
        let mine = ran
        for _ in 0..<2000 {
            if stops >= mine { return QueryOutcome(failure: "stopped", cancelled: true) }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return QueryOutcome(failure: "too long")
    }
    func cancelQuery() async { stops = ran }
}

@MainActor
@Suite("The time-out and the log")
struct TimeOutTests {
    private func waitForQuestion(_ query: QueryTabModel) async throws {
        for _ in 0..<800 where query.waitedSeconds == nil { try await Task.sleep(for: .milliseconds(5)) }
    }

    @Test("A slow statement is asked about; Try Again sends it once more, Stop ends it")
    func slow() async throws {
        let runner = SlowRunner()
        let query = QueryTabModel(runner: runner)
        query.timeLimit = { 1 }
        query.text = "SELECT 1"
        let run = Task { await query.run(.all) }
        try await waitForQuestion(query)
        #expect(query.waitedSeconds == 1)
        #expect(query.runningStatement == "SELECT 1")
        #expect(query.canTryAgain)
        await query.tryAgain()
        for _ in 0..<400 where runner.ran < 2 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(runner.ran == 2)
        #expect(query.isRunning)
        try await waitForQuestion(query)
        query.keepWaiting()
        #expect(query.waitedSeconds == nil)
        await query.cancel()
        await run.value
        #expect(!query.isRunning)
        #expect(runner.ran == 2)
    }

    @Test("Several statements cannot be sent again")
    func several() async throws {
        let runner = SlowRunner()
        let query = QueryTabModel(runner: runner)
        query.timeLimit = { 1 }
        query.text = "SELECT 1; SELECT 2"
        let run = Task { await query.run(.all) }
        try await waitForQuestion(query)
        #expect(!query.canTryAgain)
        await query.cancel()
        await run.value
    }

    @Test("The words for a time")
    func words() {
        #expect(CareDialogs.duration(1) == "1 second")
        #expect(CareDialogs.duration(300) == "5 minutes")
        #expect(CareDialogs.duration(90) == "1 minute 30 seconds")
    }

    @Test("The log tells queries from background statements, keeps 1,000 lines and cuts long statements")
    func log() async {
        let model = await workspace(CareServer())
        _ = await edit("orders", in: model)
        #expect(model.console.contains { $0.kind == .background && $0.text == "SELECT COUNT(*) FROM orders;" })
        model.logStatement(String(repeating: "x", count: 5000), outcome: "Done", kind: .query)
        #expect(model.console.last?.text.hasSuffix("… -- the first 2,000 of 5,000 characters -- Done") == true)
        model.consoleFilter = .queries
        #expect(model.shownConsole.count == 1)
        model.consoleFilter = .background
        #expect(model.shownConsole.allSatisfy { $0.kind == .background })
        for number in 0..<1200 { model.log("line \(number)") }
        #expect(model.console.count == 1000)
        #expect(model.console.last?.text == "line 1199")
    }

    @Test("The new settings are remembered")
    func remembered() {
        let name = "tg-care-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: testSuite(name))!
        defer { defaults.removePersistentDomain(forName: testSuite(name)) }
        let first = AppSettings(defaults: defaults)
        #expect(first.queryTimeout == 300)
        #expect(first.keepsAlive)
        first.queryTimeout = 5
        first.keepsAlive = false
        first.csvDelimiter = .semicolon
        first.csvDecimal = .comma
        first.progressStyle = .spinner
        first.estimatesRowsOver = 0
        let second = AppSettings(defaults: defaults)
        #expect(second.queryTimeout == 5)
        #expect(!second.keepsAlive)
        #expect(second.csvDelimiter == .semicolon)
        #expect(second.csvDecimal == .comma)
        #expect(second.progressStyle == .spinner)
        #expect(second.estimatesRowsOver == 0)
        second.restoreDefaults()
        #expect(AppSettings(defaults: defaults).queryTimeout == 300)
    }
}
