import Foundation
import Testing
@testable import TableGlassKit

private final class AgentServer: WorkspaceBackend, QueryRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var asked: [String] = []
    private var stops = 0
    var ran: [String] { lock.withLock { asked } }
    var stopped: Int { lock.withLock { stops } }
    var usesBackslashEscapes: Bool { false }
    var runner: QueryRunning? { self }
    func serverVersion() async throws -> String { "Test 1" }
    func loadItems() async throws -> [SidebarSection] { [] }
    func disconnect() async {}
    func cancelQuery() async { lock.withLock { stops += 1 } }
    func run(sql: String, maxRows: Int?) async -> QueryOutcome {
        lock.withLock { asked.append(sql) }
        if sql.contains("slow") {
            let before = stopped
            for _ in 0..<500 where stopped == before { try? await Task.sleep(for: .milliseconds(10)) }
            var outcome = QueryOutcome(failure: "canceled")
            outcome.cancelled = true
            return outcome
        }
        if sql.contains("broken") { return QueryOutcome(failure: "no such table: broken") }
        guard sql.uppercased().hasPrefix("SELECT") else { return QueryOutcome(results: [QueryResult(rowsAffected: 1)]) }
        return QueryOutcome(results: [QueryResult(columns: [GridColumn(name: "city", typeName: "text"), GridColumn(name: "people", typeName: "int")], rows: [[.text("Bonn"), .number("3")]])])
    }
}

private struct AgentConnector: WorkspaceConnector {
    let server: AgentServer
    func open(_ connection: SavedConnection) async throws -> WorkspaceBackend { server }
}

@MainActor
private final class Agents {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tg-agents-\(UUID().uuidString)")
    let defaults = UserDefaults(suiteName: testSuite("tg-agents-\(UUID().uuidString)"))!
    let server = AgentServer()
    let shop: SavedConnection, archive: SavedConnection
    let workspace: WorkspaceModel
    let desk: AgentDesk
    let center: MCPCenter
    let group = UUID()

    init(_ mode: SafeMode = .silent) async {
        var shop = SavedConnection(driver: .postgres), archive = SavedConnection(driver: .postgres)
        shop.name = "Shop"
        shop.safeMode = mode
        archive.name = "Archive"
        self.shop = shop
        self.archive = archive
        let connector = AgentConnector(server: server), all = [shop, archive], group = group
        let workspace = WorkspaceModel(connection: shop, connector: connector)
        self.workspace = workspace
        await workspace.connect()
        var environment = AgentEnvironment(
            connections: { all }, workspaces: { [workspace] }, open: { _, _, _ in "No." }, close: { _ in },
            link: { connection, _ in WorkspaceModel(connection: connection, connector: connector) }, show: { _ in }
        )
        environment.groups = { $0 == archive.id ? [(group, "Old")] : [] }
        desk = AgentDesk(environment: environment)
        center = MCPCenter(desk: desk, folder: folder, defaults: defaults, secrets: MemoryNamedSecrets())
    }

    func caller(_ right: AgentCaller.Right = .write, asks: Bool = false) -> AgentCaller { AgentCaller(name: "Tester", asksBeforeChanges: asks) { _ in right } }

    func request(_ body: String, token: String?, session: String? = nil, headers: [String: String] = [:], method: String = "POST") async -> HTTPResponse {
        var all = headers
        if let token { all["authorization"] = "Bearer \(token)" }
        if let session { all["mcp-session-id"] = session }
        return await center.answer(HTTPRequest(method: method, path: "/mcp", headers: all, body: Data(body.utf8), peer: "127.0.0.1"))
    }

    func call(_ tool: String, _ arguments: String = "{}", token: String, session: String? = nil, id: Int = 7) async -> (text: String, failed: Bool) {
        let answer = await request(#"{"jsonrpc":"2.0","id":\#(id),"method":"tools/call","params":{"name":"\#(tool)","arguments":\#(arguments)}}"#, token: token, session: session)
        let json = try? JSONValue(strict: answer.body)
        return (json?["result"]?["content"]?.items?.first?["text"]?.stringValue ?? String(decoding: answer.body, as: UTF8.self), json?["result"]?["isError"]?.boolValue ?? true)
    }

    func secret(_ permission: AccessToken.Permission, limits: Set<UUID>? = nil, readOnly: Set<UUID> = [], name: String = "Test") -> String {
        var token = AccessToken(name: name)
        token.permission = permission
        token.limits = limits
        token.readOnly = readOnly
        return center.add(token)
    }

    /// Waits for the question about a query.
    func prompt() async -> SafePrompt? {
        for _ in 0..<400 {
            if let prompt = workspace.safePrompt { return prompt }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return nil
    }
}

@MainActor
@Suite("AI agents")
struct AgentTests {
    // MARK: The web server

    @Test func requestsComeInPieces() throws {
        var reader = HTTPReader()
        reader.add(Data("POST /mcp?x=1 HTTP/1.1\r\nHost: localhost\r\nContent-Le".utf8))
        #expect(try reader.next(from: "a") == nil)
        reader.add(Data("ngth: 4\r\n\r\nab".utf8))
        #expect(try reader.next(from: "a") == nil)
        reader.add(Data("cdGET /mcp HTTP/1.1\r\n\r\n".utf8))
        let first = try #require(try reader.next(from: "a"))
        #expect(first.method == "POST" && first.path == "/mcp" && first.body == Data("abcd".utf8) && first.headers["host"] == "localhost")
        #expect(try reader.next(from: "a")?.method == "GET")
        #expect(try reader.next(from: "a") == nil)
    }

    @Test func chunkedBodies() throws {
        var reader = HTTPReader()
        reader.add(Data("POST /mcp HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n3\r\nabc\r\n2;x=y\r\nde\r\n0\r\n".utf8))
        #expect(try reader.next(from: "a") == nil)
        reader.add(Data("\r\nGET / HTTP/1.1\r\n\r\n".utf8))
        #expect(try reader.next(from: "a")?.body == Data("abcde".utf8))
        #expect(try reader.next(from: "a")?.path == "/")
    }

    @Test(arguments: [
        "POST /mcp HTTP/1.1\r\nContent-Length: 1\r\nContent-Length: 2\r\n\r\n", "POST /mcp HTTP/1.1\r\nContent-Length: -1\r\n\r\n",
        "POST /mcp HTTP/1.1\r\nContent-Length: 3\r\nTransfer-Encoding: chunked\r\n\r\n", "POST /mcp HTTP/1.1\r\nContent-Length: 99999999\r\n\r\n",
        "hello\r\n\r\n", "POST /mcp HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\nzz\r\n",
    ]) func badRequestsAreRefused(_ text: String) {
        var reader = HTTPReader()
        reader.add(Data(text.utf8))
        #expect(throws: HTTPReader.Problem.self) { try reader.next(from: "a") }
    }

    @Test func anEndlessHeadIsRefused() {
        var reader = HTTPReader()
        reader.add(Data(repeating: 65, count: HTTPReader.mostHead + 1))
        #expect(throws: HTTPReader.Problem.self) { try reader.next(from: "a") }
    }

    // MARK: Tokens

    @Test func tokensAreKeptAsHashes() async throws {
        let agents = await Agents()
        let secret = agents.secret(.readOnly)
        let file = agents.folder.appendingPathComponent("tokens.json")
        let text = try String(contentsOf: file, encoding: .utf8)
        #expect(!text.contains(secret) && text.contains(secret.prefix(12)))
        #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)
        let again = MCPCenter(desk: agents.desk, folder: agents.folder, defaults: agents.defaults, secrets: MemoryNamedSecrets())
        #expect(again.tokens.map(\.name) == ["Test"])
    }

    @Test func rightsOfTokens() {
        let a = UUID(), b = UUID(), group = UUID()
        var token = AccessToken(name: "x")
        #expect(token.right(a, groups: []) == .read)
        token.permission = .readWrite
        token.limits = [group]
        #expect(token.right(a, groups: []) == nil)
        #expect(token.right(b, groups: [group]) == .write)
        token.permission = .custom
        token.readOnly = [b]
        #expect(token.right(b, groups: [group]) == .read)
        token.permission = .full
        #expect(token.right(a, groups: []) == .write)
        token.revoked = Date()
        #expect(token.right(a, groups: []) == nil)
    }

    // MARK: The protocol

    @Test func onlyWithATokenAndNotFromAWebPage() async {
        let agents = await Agents()
        let secret = agents.secret(.full), ping = #"{"jsonrpc":"2.0","id":1,"method":"ping"}"#
        #expect(await agents.request(ping, token: nil).status == 401)
        #expect(await agents.request(ping, token: "tgmcp_wrong").status == 401)
        #expect(await agents.request(ping, token: secret).status == 200)
        #expect(await agents.request(ping, token: secret, headers: ["origin": "https://evil.example"]).status == 403)
        #expect(await agents.request(ping, token: secret, headers: ["origin": "null"]).status == 403)
        #expect(await agents.request(ping, token: secret, headers: ["origin": "http://localhost:3000"]).status == 200)
        #expect(await agents.request(ping, token: secret, headers: ["host": "evil.example:51103"]).status == 403)
        #expect(await agents.request(ping, token: secret, headers: ["host": "127.0.0.1:51103"]).status == 200)
        #expect(await agents.request("", token: secret, method: "GET").status == 405)
        agents.center.revoke(agents.center.tokens[0].id)
        #expect(await agents.request(ping, token: secret).status == 401)
        #expect(agents.center.activity.filter { $0.status == .refused }.count == 3)
    }

    @Test func aSessionFromStartToEnd() async throws {
        let agents = await Agents()
        let secret = agents.secret(.full)
        let hello = await agents.request(#"{"jsonrpc":"2.0","id":"a","method":"initialize","params":{"protocolVersion":"2025-06-18","clientInfo":{"name":"Probe","version":"2"}}}"#, token: secret)
        let session = try #require(hello.headers["Mcp-Session-Id"]), json = try JSONValue(strict: hello.body)
        #expect(json["id"] == .string("a") && json["result"]?["protocolVersion"]?.stringValue == "2025-06-18")
        #expect(agents.center.clients.map(\.name) == ["Probe"])
        #expect(await agents.request(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#, token: secret, session: session).status == 202)
        let list = try JSONValue(strict: await agents.request(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#, token: secret, session: session).body)
        let tools = try #require(list["result"]?["tools"]?.items)
        #expect(tools.count == AgentTools.all.count && Set(tools.map { $0["name"]?.stringValue }).count == tools.count)
        let result = await agents.call("execute_read_query", #"{"query":"SELECT 1"}"#, token: secret, session: session)
        #expect(!result.failed && result.text.contains(#"["Bonn", 3]"#))
        #expect(agents.center.activity[0].client == "Probe" && agents.center.activity[0].connection == agents.workspace.shortName && agents.center.activity[0].query == "SELECT 1")
        // Another token cannot use the session.
        #expect(await agents.request(#"{"jsonrpc":"2.0","id":3,"method":"ping"}"#, token: agents.secret(.full), session: session).status == 404)
        #expect(await agents.request("", token: secret, session: session, method: "DELETE").status == 204)
        #expect(agents.center.clients.isEmpty)
        #expect(await agents.request(#"{"jsonrpc":"2.0","id":3,"method":"ping"}"#, token: secret, session: session).status == 404)
    }

    @Test func wrongMessages() async throws {
        let agents = await Agents(), secret = agents.secret(.full)
        func code(_ body: String) async throws -> Int? { try JSONValue(strict: await agents.request(body, token: secret).body)["error"]?["code"]?.intValue }
        #expect(try await code("nonsense") == -32700)
        #expect(try await code("[]") == -32600)
        #expect(try await code(#"{"id":1}"#) == -32600)
        #expect(try await code(#"{"id":1,"method":"resources/list"}"#) == -32601)
        #expect(try await code(#"{"id":1,"method":"tools/call","params":{"name":"rm"}}"#) == -32602)
        #expect(await agents.call("list_tables", #"{"odd":1}"#, token: secret).failed)
        #expect(await agents.call("execute_query", "[]", token: secret).failed)
        #expect(String(decoding: await agents.request(#"[{"id":1,"method":"ping"},{"id":2,"method":"ping"}]"#, token: secret).body, as: UTF8.self).hasPrefix("["))
    }

    // MARK: What an agent may do

    @Test func readersOnlyRead() async {
        let agents = await Agents(), reader = agents.secret(.readOnly), writer = agents.secret(.full)
        #expect(await !agents.call("execute_read_query", #"{"query":"SELECT 1"}"#, token: reader).failed)
        for query in ["DELETE FROM a", "SELECT 1; DROP TABLE a", "COMMIT", "WITH x AS (DELETE FROM a RETURNING *) SELECT * FROM x", "SELECT * INTO b FROM a", "EXPLAIN ANALYZE DELETE FROM a", "SET transaction_read_only = off", "COPY a TO '/tmp/x'"] {
            #expect(await agents.call("execute_read_query", "{\"query\":\(JSONValue.string(query).text)}", token: writer).failed, "\(query)")
        }
        #expect(await agents.call("execute_query", #"{"query":"SELECT 1"}"#, token: reader).failed)
        #expect(await agents.call("metrics_board_create", #"{"name":"x"}"#, token: reader).failed)
        #expect(agents.server.ran == ["BEGIN TRANSACTION READ ONLY", "SELECT 1", "ROLLBACK"])
    }

    @Test func theReadCheckKnowsEachLanguage() {
        #expect(!BoardQuery.onlyReads("SELECT 1 /*! INTO OUTFILE '/tmp/x' */", language: .sql, backslashEscapes: true))
        #expect(!BoardQuery.onlyReads("/*!50000 DROP TABLE a */", language: .sql, backslashEscapes: true))
        #expect(!BoardQuery.onlyReads("SELECT * FROM a INTO OUTFILE '/tmp/x'", language: .sql, backslashEscapes: true))
        #expect(!BoardQuery.onlyReads("PRAGMA query_only = 0", language: .sql, backslashEscapes: false))
        #expect(!BoardQuery.onlyReads("db.a.aggregate([{$out: 'b'}])", language: .mongo, backslashEscapes: false))
        #expect(!BoardQuery.onlyReads("db.a.aggregate([{\"$merge\": {into: 'b'}}])", language: .mongo, backslashEscapes: false))
        #expect(BoardQuery.onlyReads("db.a.find({})", language: .mongo, backslashEscapes: false))
        #expect(!BoardQuery.onlyReads("SORT a STORE b", language: .redis, backslashEscapes: false))
        #expect(!BoardQuery.onlyReads("CONFIG SET dir /tmp", language: .redis, backslashEscapes: false))
        #expect(BoardQuery.onlyReads("GET a", language: .redis, backslashEscapes: false))
    }

    @Test func hiddenConnections() async {
        let agents = await Agents(), secret = agents.secret(.readWrite, limits: [agents.group])
        let list = await agents.call("list_connections", token: secret)
        #expect(list.text.contains("Archive") && !list.text.contains("Shop"))
        #expect(await agents.call("list_open_connections", token: secret).text == "[]")
        let query = await agents.call("execute_read_query", "{\"query\":\"SELECT 1\",\"workspace_id\":\"\(agents.desk.id(of: agents.workspace))\"}", token: secret)
        #expect(query.failed && !query.text.contains("Shop"))
        #expect(await agents.call("open_connection", "{\"connection_id\":\"\(agents.shop.id)\"}", token: secret).failed)
        #expect(agents.server.ran.isEmpty)
        #expect(agents.center.activity.allSatisfy { !$0.connection.contains("Shop") })
    }

    @Test func passwordsAreNotTold() async {
        let agents = await Agents(), text = await agents.call("list_connections", token: agents.secret(.full)).text
        #expect(!text.lowercased().contains("password") && !text.contains("\"user\""))
    }

    @Test func theUserIsAskedBeforeAChange() async throws {
        let agents = await Agents(), secret = agents.secret(.full)
        let first = Task { await agents.call("execute_query", #"{"query":"DELETE FROM a"}"#, token: secret) }
        let asked = try #require(await agents.prompt())
        #expect(asked.agent == "Test" && agents.server.ran.isEmpty)
        agents.workspace.answerSafePrompt(send: false)
        let refused = await first.value
        #expect(refused.failed && refused.text.contains("did not allow") && agents.server.ran.isEmpty)
        let second = Task { await agents.call("execute_query", #"{"query":"DELETE FROM a"}"#, token: secret) }
        _ = try #require(await agents.prompt())
        agents.workspace.answerSafePrompt(send: true)
        #expect(await !second.value.failed)
        #expect(agents.server.ran == ["DELETE FROM a"])
        // Reading asks nothing in Silent Mode, nor does anything once the user has turned it off.
        #expect(await !agents.call("execute_query", #"{"query":"SELECT 1"}"#, token: secret).failed)
        agents.center.asksBeforeChanges = false
        #expect(await !agents.call("execute_query", #"{"query":"DELETE FROM b"}"#, token: secret).failed)
        #expect(agents.workspace.safePrompt == nil)
    }

    @Test func safeModeStillAsks() async throws {
        let agents = await Agents(.alert1), secret = agents.secret(.full)
        agents.center.asksBeforeChanges = false
        let task = Task { await agents.call("execute_read_query", #"{"query":"SELECT 1"}"#, token: secret) }
        _ = try #require(await agents.prompt())
        agents.workspace.answerSafePrompt(send: true)
        #expect(await !task.value.failed)
    }

    @Test func aRequestIsCancelled() async throws {
        let agents = await Agents(), secret = agents.secret(.full)
        let task = Task { await agents.call("execute_read_query", #"{"query":"SELECT slow"}"#, token: secret, id: 42) }
        while !agents.server.ran.contains("SELECT slow") { try await Task.sleep(for: .milliseconds(5)) }
        #expect(await agents.request(#"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":42}}"#, token: secret).status == 202)
        let result = await task.value
        #expect(result.failed && result.text.contains("cancelled") && agents.server.stopped == 1)
        // The question of a request that is gone goes too.
        let change = Task { await agents.call("execute_query", #"{"query":"DELETE FROM a"}"#, token: secret, id: 43) }
        _ = try #require(await agents.prompt())
        _ = await agents.request(#"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":43}}"#, token: secret)
        #expect(await change.value.failed)
        #expect(agents.workspace.safePrompt == nil && !agents.server.ran.contains("DELETE FROM a"))
    }

    @Test func aLongQueryIsStopped() async {
        let agents = await Agents()
        agents.desk.timeLimit = .milliseconds(50)
        await #expect(throws: ConnectionFailure.self) { _ = try await agents.desk.run("SELECT slow", on: agents.workspace, mustRead: true, maxRows: 5, for: agents.caller()) }
        #expect(agents.server.stopped == 1)
    }

    @Test func bigResultsAreCut() throws {
        let long = String(repeating: "x", count: 50_000)
        let text = AgentRows.text([QueryResult(columns: [GridColumn(name: "a", typeName: "text")], rows: (0..<20).map { _ in [.text(long)] })])
        #expect(text.utf8.count < AgentRows.mostText + 10_000 && text.contains("There are more rows"))
        let values = AgentRows.text([QueryResult(columns: [GridColumn(name: "a", typeName: "")], rows: [[.number("12345678901234567890"), .number("NaN"), .number("1.5"), .null, .bool(true)]])])
        #expect(values.contains(#"["12345678901234567890", "NaN", 1.5, null, true]"#))
        _ = try JSONValue(strict: Data(values.utf8))
    }

    // MARK: Over the network

    @Test func theServerAnswersOverHTTP() async throws {
        let agents = await Agents(), secret = agents.secret(.readOnly)
        agents.center.port = Int.random(in: 40_000...60_000)
        agents.center.isOn = true
        func wait() async -> Int? {
            for _ in 0..<1000 {
                if case .running(let port) = agents.center.state { return port }
                if case .failed(let reason) = agents.center.state { Issue.record("\(reason)"); return nil }
                try? await Task.sleep(for: .milliseconds(10))
            }
            return nil
        }
        let port = try #require(await wait())
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/mcp")!)
        request.httpMethod = "POST"
        request.httpBody = Data(#"{"jsonrpc":"2.0","id":1,"method":"ping"}"#.utf8)
        #expect((try await URLSession.shared.data(for: request).1 as? HTTPURLResponse)?.statusCode == 401)
        request.setValue("Bearer \(secret)", forHTTPHeaderField: "Authorization")
        for _ in 0..<3 { #expect((try await URLSession.shared.data(for: request).1 as? HTTPURLResponse)?.statusCode == 200) }
        let helper = agents.folder.appendingPathComponent("helper.json")
        #expect(try FileManager.default.attributesOfItem(atPath: helper.path)[.posixPermissions] as? Int == 0o600)
        // The port is taken now: another server goes to the next.
        let second = MCPCenter(desk: agents.desk, folder: agents.folder.appendingPathComponent("b"), defaults: UserDefaults(suiteName: testSuite("tg-agents-\(UUID().uuidString)"))!, secrets: MemoryNamedSecrets())
        second.port = port
        second.isOn = true
        for _ in 0..<500 { if case .running = second.state { break }; try await Task.sleep(for: .milliseconds(10)) }
        #expect(second.state == .running(port + 1))
        second.close()
        // With TLS.
        agents.center.allowsRemote = true
        try await Task.sleep(for: .milliseconds(20))
        let secure = try #require(await wait())
        let result = try await LocalCommand.run("/usr/bin/curl", ["-s", "-o", "/dev/null", "-w", "%{http_code}", "--cacert", agents.center.certificateFile.path, "https://localhost:\(secure)/mcp"], timeout: 20)
        #expect(result.output == "401")
        agents.center.isOn = false
        #expect(agents.center.state == .off && !FileManager.default.fileExists(atPath: helper.path))
    }

    // MARK: Activity

    @Test func theActivityLogIsKept() async throws {
        let agents = await Agents(), secret = agents.secret(.full)
        _ = await agents.call("execute_read_query", #"{"query":"SELECT 1"}"#, token: secret)
        _ = await agents.call("execute_read_query", #"{"query":"SELECT broken"}"#, token: secret)
        let again = MCPCenter(desk: agents.desk, folder: agents.folder, defaults: agents.defaults, secrets: MemoryNamedSecrets())
        #expect(again.activity.map(\.status) == [.failed, .ok])
        let model = ActivityModel(center: again)
        model.search = "BROKEN"
        #expect(model.entries.count == 1)
        model.search = ""
        model.span = .day
        model.token = "Other"
        #expect(model.entries.isEmpty)
        #expect(model.countToClear(.week) == 0 && model.countToClear(.all) == 2)
        again.clearActivity(olderThan: Date().addingTimeInterval(-60))
        #expect(again.activity.count == 2)
        again.clearActivity(olderThan: nil)
        #expect(again.activity.isEmpty)
        var entry = AgentActivity()
        entry.query = "=1+1, \"x\""
        #expect(ActivityModel.csv([entry]).contains("\"'=1+1, \"\"x\"\"\""))
    }

    // MARK: Setting up clients

    @Test func codexSettingsKeepTheRest() async throws {
        var setup = ClientSetup()
        setup.home = FileManager.default.temporaryDirectory.appendingPathComponent("tg-home-\(UUID().uuidString)")
        setup.program = "/Apps/One.app/tableglass-mcp"
        #expect(setup.state(.codex) == .absent && setup.state(.claude) == .absent)
        let file = setup.home.appendingPathComponent(".codex/config.toml")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let mine = "model = \"x\"\n\n[mcp_servers.other]\ncommand = \"a\"\n"
        try mine.write(to: file, atomically: true, encoding: .utf8)
        try await setup.add(.codex)
        #expect(setup.state(.codex) == .added)
        setup.program = "/Apps/Two.app/tableglass-mcp"
        #expect(setup.state(.codex) == .stale)
        try await setup.add(.codex)
        let text = try String(contentsOf: file, encoding: .utf8)
        #expect(text.hasPrefix(mine) && !text.contains("One.app") && setup.state(.codex) == .added)
        try (text + "\n[mcp_servers.tableglass.env]\nA = \"b\"\n\n[tui]\ntheme = \"y\"\n").write(to: file, atomically: true, encoding: .utf8)
        try await setup.remove(.codex)
        #expect(try String(contentsOf: file, encoding: .utf8) == mine + "\n[tui]\ntheme = \"y\"\n")
    }

    @Test(arguments: ClientSetup.Other.allCases) func snippetsAreJSON(_ other: ClientSetup.Other) throws {
        let text = other.text(program: "/A \"b\"/tableglass-mcp", endpoint: "http://127.0.0.1:1/mcp")
        if text.hasPrefix("{") { #expect(try JSONValue(strict: Data(text.utf8)).text.contains("tableglass-mcp")) }
    }

    // MARK: Boards

    @Test func boardsAreChangedAsAWhole() async throws {
        let agents = await Agents(), caller = agents.caller(), old = MetricsBoard(name: "Sales")
        func apply(_ text: String) throws -> MetricsBoard { try BoardTools.applying(JSONValue(strict: Data(text.utf8)).items ?? [], to: old, agents.desk, caller) }
        let board = try apply(#"""
        [{"op":"add","ref":"city","item":{"kind":"\#(BoardObject.Kind.dropdown.rawValue)","variable":"$city","choices":["Bonn","Ulm"],"x":0,"y":0}},
         {"op":"add","ref":"rows","item":{"kind":"\#(BoardObject.Kind.table.rawValue)","query":"SELECT $city","refresh":60,"width":333}},
         {"op":"connect","from":"city","to":"rows"},{"op":"settings","name":"Cities","shows_grid":false}]
        """#)
        #expect(board.name == "Cities" && !board.showsGrid && board.objects.count == 2 && board.links.count == 1)
        #expect(board.objects[0].variable == "city" && board.objects[0].choices == "Bonn\nUlm" && board.objects[1].refresh == .every(60))
        #expect(!board.objects[0].frame.intersects(board.objects[1].frame))
        let text = BoardTools.json(board).text
        #expect(text.contains("\"refresh\": 60") && text.contains("SELECT $city"))
        for wrong in ["[]", #"[{"op":"add","item":{"kind":"odd"}}]"#, #"[{"op":"add","item":{"kind":"\#(BoardObject.Kind.table.rawValue)","color":"red"}}]"#, #"[{"op":"remove","item_id":"x"}]"#, #"[{"op":"fly"}]"#] {
            #expect(throws: ConnectionFailure.self) { try apply(wrong) }
        }
    }
}
