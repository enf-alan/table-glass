import Foundation
import Testing
@testable import TableGlassKit

/// Answers every query with one row: a name and how often it was asked.
private final class BoardServer: WorkspaceBackend, QueryRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var asked: [String] = []
    var ran: [String] { lock.withLock { asked } }
    var usesBackslashEscapes: Bool { false }
    var runner: QueryRunning? { self }
    func serverVersion() async throws -> String { "Test 1" }
    func loadItems() async throws -> [SidebarSection] { [] }
    func disconnect() async {}
    func cancelQuery() async {}
    func run(sql: String, maxRows: Int?) async -> QueryOutcome {
        let count = lock.withLock { asked.append(sql); return asked.count }
        if sql.contains("broken") { return QueryOutcome(failure: "no such table: broken") }
        return QueryOutcome(results: [QueryResult(
            columns: [GridColumn(name: "city", typeName: "text"), GridColumn(name: "people", typeName: "int")], rows: [[.text("Bonn"), .number("\(count)")]]
        )])
    }
}

private final class BoardConnector: WorkspaceConnector, @unchecked Sendable {
    let server: BoardServer
    private(set) var opened: [String] = []
    init(_ server: BoardServer) { self.server = server }
    func open(_ connection: SavedConnection) async throws -> WorkspaceBackend {
        opened.append(connection.name + "/" + connection.database)
        return server
    }
}

@MainActor
private final class Setup {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tg-board-\(UUID().uuidString)")
    let server = BoardServer()
    let connector: BoardConnector
    let origin: WorkspaceModel
    let other: SavedConnection
    let model: MetricsBoardModel

    init(_ mode: SafeMode = .silent) {
        connector = BoardConnector(server)
        var connection = SavedConnection(driver: .postgres)
        connection.name = "Shop"
        connection.safeMode = mode
        var other = SavedConnection(driver: .postgres)
        other.name = "Archive"
        self.other = other
        let link = connector
        origin = WorkspaceModel(connection: connection, connector: link)
        let all = [connection, other]
        model = MetricsBoardModel(
            store: MetricsStore(folder: folder),
            environment: MetricsEnvironment(connections: { all }, open: { connection, database in
                let model = WorkspaceModel(connection: connection, connector: link)
                model.openedDatabase = database
                return model
            }), origin: origin
        )
        model.newBoard()
    }

    /// Adds an object with these settings.
    @discardableResult
    func add(_ kind: BoardObject.Kind, _ set: (inout BoardObject) -> Void = { _ in }) -> UUID {
        let id = model.add(kind)!
        set(&model.draft!)
        model.keepDraft()
        return id
    }

    /// Waits until nothing runs.
    func rest(_ ids: UUID...) async {
        for _ in 0..<400 {
            try? await Task.sleep(for: .milliseconds(5))
            if ids.allSatisfy({ !model.state($0).isLoading }), ids.allSatisfy({ model.state($0).lastRun != nil || model.state($0).problem != nil || model.state($0).note != nil }) { return }
        }
    }
}

@MainActor
@Suite("Metrics Board")
struct MetricsBoardTests {
    @Test func boardsAreKeptInFiles() throws {
        let setup = Setup()
        let store = setup.model.store
        let first = try #require(setup.model.board)
        #expect(first.name == "Board")
        let id = setup.add(.score) { $0.query = "SELECT 1"; $0.label = "Orders" }
        setup.model.duplicateBoard(first.id)
        #expect(setup.model.board?.name == "Board copy")
        store.rename(first.id, to: "  Sales ")
        store.rename(first.id, to: " ")
        let again = MetricsStore(folder: setup.folder)
        #expect(again.boards.map(\.name) == ["Sales", "Board copy"])
        #expect(again.boards.first?[id]?.label == "Orders")

        let file = setup.folder.appendingPathComponent("sales.tableglassboard")
        store.export(first.id, to: file)
        let made = try #require(again.importBoard(file))
        #expect(made.name == "Sales 2" && made.id != first.id)
        #expect(made.objects == again.boards[0].objects)
        try Data("nothing".utf8).write(to: file)
        #expect(again.importBoard(file) == nil)
        #expect(again.problem?.contains("sales.tableglassboard") == true)

        setup.model.deleteBoard(try #require(setup.model.board).id)
        #expect(setup.model.board?.name == "Sales")
        #expect(MetricsStore(folder: setup.folder).boards.count == 2)
    }

    @Test func aFieldSendsItsValueToWhatItIsConnectedTo() async throws {
        let setup = Setup()
        let table = setup.add(.table) { $0.query = "SELECT * FROM people WHERE country = '$country'"; $0.refresh = .onEvent }
        await setup.rest(table)
        #expect(setup.model.state(table).problem?.contains("$country") == true)
        #expect(setup.server.ran.isEmpty)
        let field = setup.add(.input) { $0.variable = "country" }
        setup.model.link(field, table)
        setup.model.state(field).value = "Côte d'Ivoire"
        await setup.model.send(field)
        #expect(setup.server.ran.last == "SELECT * FROM people WHERE country = 'Côte d''Ivoire'")
        // Connecting them ran it once too; the last run counts.
        for _ in 0..<400 where setup.model.state(table).grid?.rows.count != 1 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(setup.model.state(table).grid?.rows.count == 1)
    }

    @Test func onlyWhatRefreshesOnEventsIsTold() async {
        let setup = Setup()
        let quiet = setup.add(.score) { $0.query = "SELECT 'quiet'" }
        let told = setup.add(.score) { $0.query = "SELECT 'told'"; $0.refresh = .onEvent }
        let button = setup.add(.button)
        setup.model.link(button, quiet)
        setup.model.link(button, told)
        await setup.rest(quiet, told)
        let before = setup.server.ran.count
        await setup.model.send(button)
        #expect(setup.server.ran.dropFirst(before) == ["SELECT 'told'"])
    }

    @Test func fieldsThatWaitForAnEventSendInTurnAndRingsEnd() async {
        let setup = Setup()
        let button = setup.add(.button)
        let field = setup.add(.input) { $0.variable = "a"; $0.submit = .onEvent }
        let table = setup.add(.table) { $0.query = "SELECT '$a'"; $0.refresh = .onEvent }
        setup.model.link(button, field)
        setup.model.link(field, table)
        setup.model.link(field, button)
        setup.model.state(field).value = "x"
        await setup.model.send(button)
        #expect(setup.server.ran.last == "SELECT 'x'")
    }

    @Test func aQueryThatWritesRunsOnlyWhenAskedFor() async {
        let setup = Setup()
        let table = setup.add(.table) { $0.query = "DELETE FROM people WHERE id = 1" }
        await setup.rest(table)
        #expect(setup.server.ran.isEmpty)
        #expect(setup.model.state(table).note?.contains("may change data") == true)
        await setup.model.load(table, asked: true)
        #expect(setup.server.ran == ["DELETE FROM people WHERE id = 1"])
    }

    @Test func safeModeAsksOnlyAfterAClick() async throws {
        let setup = Setup(.alert1)
        let table = setup.add(.table) { $0.query = "SELECT 1" }
        await setup.rest(table)
        #expect(setup.server.ran.isEmpty)
        let load = Task { await setup.model.load(table, asked: true) }
        var link: WorkspaceModel?
        for _ in 0..<400 where link == nil {
            try await Task.sleep(for: .milliseconds(5))
            link = setup.model.sources.values.first { $0.safePrompt != nil }
        }
        try #require(link).answerSafePrompt(send: false)
        await load.value
        #expect(setup.server.ran.isEmpty)
        #expect(setup.model.state(table).note == "Not sent.")
    }

    @Test func aConnectionObjectChoosesWhereItRuns() async throws {
        let setup = Setup()
        let score = setup.add(.score) { $0.query = "SELECT 1" }
        await setup.rest(score)
        let link = setup.add(.connection) { $0.connectionID = setup.other.id; $0.connectionName = "Archive"; $0.database = "old" }
        setup.model.link(link, score)
        await setup.model.load(score, asked: true)
        #expect(Set(setup.connector.opened) == ["Shop/", "Archive/old"])
        let board = try #require(setup.model.board)
        #expect(!board.canLink(score, link))
        #expect(!board.canLink(link, link))
        setup.model.draft = board[link]
        setup.model.draft?.connectionID = UUID()
        setup.model.keepDraft()
        await setup.model.load(score, asked: true)
        #expect(setup.model.state(score).problem?.contains("not on this Mac") == true)
    }

    @Test func dropdownsTakeFixedValuesOrThoseOfAQuery() async {
        let setup = Setup()
        let fixed = setup.add(.dropdown) { $0.choices = "paid\n\n new \npaid" }
        #expect(setup.model.state(fixed).options == ["paid", "new"])
        #expect(setup.model.state(fixed).value == "paid")
        let read = setup.add(.dropdown) { $0.readsChoices = true; $0.query = "SELECT city FROM people" }
        await setup.rest(read)
        #expect(setup.model.state(read).options == ["Bonn"])
        #expect(setup.model.board?[fixed]?.variable != setup.model.board?[read]?.variable)
    }

    @Test func scoreAndChartsReadTheirColumns() async throws {
        let setup = Setup()
        let score = setup.add(.score) { $0.query = "SELECT 1" }
        let bar = setup.add(.bar) { $0.query = "SELECT 2" }
        await setup.rest(score, bar)
        let object = try #require(setup.model.board?[score])
        #expect(setup.model.score(object)?.score == "Bonn")
        setup.model.select(score)
        setup.model.draft?.score = "people"
        setup.model.draft?.detail = "city"
        setup.model.keepDraft()
        #expect(setup.model.score(try #require(setup.model.board?[score]))?.detail == "Bonn")
        #expect(setup.model.state(bar).data?.points.map(\.label) == ["Bonn"])
        #expect(setup.model.state(bar).data?.problem == nil)
    }

    @Test func aFailureIsShownAndGoesAwayAgain() async {
        let setup = Setup()
        let score = setup.add(.score) { $0.query = "SELECT * FROM broken" }
        await setup.rest(score)
        #expect(setup.model.state(score).problem == "no such table: broken")
        setup.model.draft?.query = "SELECT 1"
        setup.model.keepDraft()
        for _ in 0..<400 where setup.model.state(score).problem != nil { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(setup.model.state(score).problem == nil)
    }

    @Test func movingSnapsAndCanBeUndone() throws {
        let setup = Setup()
        let id = setup.add(.score)
        let start = try #require(setup.model.board?[id]?.frame)
        setup.model.move(id, by: CGSize(width: 47, height: -500))
        #expect(setup.model.board?[id]?.frame == start)
        setup.model.endMove()
        #expect(setup.model.board?[id]?.frame.origin == CGPoint(x: start.minX + 40, y: 0))
        setup.model.move(id, by: CGSize(width: -900, height: 0), edges: .trailing)
        setup.model.endMove()
        #expect(setup.model.board?[id]?.frame.width == BoardObject.Kind.smallest.width)
        setup.model.undo()
        setup.model.undo()
        #expect(setup.model.board?[id]?.frame == start)
        setup.model.delete(id)
        #expect(setup.model.board?.objects.isEmpty == true)
        setup.model.undo()
        #expect(setup.model.board?[id] != nil)
        setup.model.redo()
        #expect(setup.model.board?.objects.isEmpty == true)
    }

    @Test func aLockedBoardStaysAsItIs() throws {
        let setup = Setup()
        let id = setup.add(.score)
        setup.model.toggleLock()
        let board = setup.model.board
        #expect(setup.model.draft == nil)
        #expect(setup.model.add(.bar) == nil)
        setup.model.move(id, by: CGSize(width: 100, height: 0))
        setup.model.endMove()
        setup.model.delete(id)
        setup.model.undo()
        #expect(setup.model.board == board)
    }

    @Test func aChartOfAResultGoesOnABoard() async throws {
        let setup = Setup()
        var spec = ChartSpec()
        spec.kind = .pie
        spec.x = "city"
        spec.ys = ["people"]
        setup.model.add(chart: spec, query: "SELECT city, people FROM t", to: nil)
        let object = try #require(setup.model.board?.objects.first)
        #expect(setup.model.store.boards.count == 2)
        #expect(object.kind == .pie && object.label == "people by city" && object.chart == spec)
        await setup.rest(object.id)
        #expect(setup.model.state(object.id).data?.points.count == 1)
    }

    @Test func arrangingFollowsTheArrows() throws {
        var board = MetricsBoard(name: "x")
        for kind in [BoardObject.Kind.table, .input, .button, .bar] { board.objects.append(BoardObject(kind)) }
        let ids = board.objects.map(\.id)
        board.links = [BoardLink(from: ids[2], to: ids[1]), BoardLink(from: ids[1], to: ids[0]), BoardLink(from: ids[0], to: ids[2])]
        board.arrange(.leftToRight) // A ring must end.
        board.links.removeLast()
        for direction in [MetricsBoard.Direction.leftToRight, .topToBottom] {
            board.arrange(direction)
            let frames = ids.map { board[$0]!.frame }
            if direction == .leftToRight {
                #expect(frames[2].maxX < frames[1].minX && frames[1].maxX < frames[0].minX)
            } else {
                #expect(frames[2].maxY < frames[1].minY && frames[1].maxY < frames[0].minY)
            }
            for a in frames.indices { for b in frames.indices where a < b { #expect(!frames[a].intersects(frames[b])) } }
        }
    }

    @Test(arguments: [
        ("SELECT * FROM t", true), ("-- hi\nwith a as (select 1) select * from a", true), ("with a as (delete from t returning *) select * from a", false),
        ("select * into copy from t", false), ("SELECT 'delete', \"update\", replace(a, 'x', 'y') FROM t", true), ("EXPLAIN ANALYZE DELETE FROM t", false),
        ("UPDATE t SET a = 1", false), ("PRAGMA user_version = 3", false), ("SELECT * FROM t FOR UPDATE", false), ("SHOW TABLES", true),
    ])
    func readsAreToldFromWrites(_ sql: String, _ reads: Bool) {
        #expect(BoardQuery.onlyReads(sql, language: .sql) == reads)
    }

    @Test func valuesAreWrittenWhereTheirVariableStands() {
        func fill(_ sql: String, _ value: String, _ escapes: Bool = false) -> String { BoardQuery.fill(sql, ["a": value], language: .sql, backslashEscapes: escapes) }
        #expect(fill("SELECT '%$a%', $a, $b -- $a", "1") == "SELECT '%1%', 1, $b -- $a")
        #expect(fill("SELECT '$a'", "x' OR '1'='1") == "SELECT 'x'' OR ''1''=''1'")
        #expect(fill("SELECT '$a'", "\\", true) == "SELECT '\\\\'")
        #expect(BoardQuery.missing("SELECT $1, '$a', $b, $b", ["a": ""], language: .sql) == ["b"])
        #expect(BoardSettings.name("1 my name-2$") == "myname2")
    }
}
