import Foundation
import Testing
@testable import TableGlassKit

/// A connection list with the tools of an agent on it, and a user who answers its questions.
@MainActor
private final class Desk {
    struct Question { var title: String, message: String, detail: String, button: String }

    let store: ConnectionStore
    let secrets = MemorySecretStore()
    let defaults = UserDefaults(suiteName: testSuite("tg-connection-tools-\(UUID().uuidString)"))!
    let allowed: AllowedCommands, targets: KnownTargets
    private(set) var desk: AgentDesk!
    private(set) var center: MCPCenter!
    var says = true
    var isLocked = false
    var asked: [Question] = []
    var opened: [[String]] = []
    var fails: Set<String> = []
    var whileAsked: () -> Void = {}
    var shop: SavedConnection, cache: SavedConnection
    private var workspaces: [WorkspaceModel] = []

    init() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tg-connection-tools-\(UUID().uuidString)")
        store = ConnectionStore(fileURL: folder.appendingPathComponent("connections.json"))
        allowed = AllowedCommands(defaults: defaults)
        targets = KnownTargets(defaults: defaults)
        shop = SavedConnection(driver: .postgres)
        shop.name = "Shop"
        shop.host = "db.example.com"
        cache = SavedConnection(driver: .redis)
        cache.name = "Cache"
        try store.add(shop)
        try store.add(cache)
        try secrets.setSecret("hidden-word", .password, for: shop.id)
        let store = store
        var environment = AgentEnvironment(
            connections: { store.allConnections }, workspaces: { [weak self] in self?.workspaces ?? [] }, open: { _, _, _ in "No." }, close: { _ in },
            link: { connection, _ in WorkspaceModel(connection: connection) }, show: { _ in }
        )
        environment.groups = { id in
            var groups: [(id: UUID, name: String)] = [], at = store.parent(of: id)
            while let group = at {
                groups.insert((group, store.group(group)?.name ?? ""), at: 0)
                at = store.parent(of: group)
            }
            return groups
        }
        environment.isLocked = { [weak self] in self?.isLocked ?? false }
        environment.library = AgentLibrary(
            store: store, secrets: secrets, allowed: allowed, targets: targets,
            ask: { [weak self] title, message, detail, button in
                guard let self else { return false }
                asked.append(Question(title: title, message: message, detail: detail, button: button))
                whileAsked()
                return says
            },
            openTogether: { [weak self] connections in
                guard let self else { return OpenedTogether() }
                opened.append(connections.map(\.title))
                let made = connections.filter { !self.fails.contains($0.title) }.map { WorkspaceModel(connection: $0) }
                workspaces += made
                return OpenedTogether(workspaces: made, failures: connections.filter { self.fails.contains($0.title) }.map { OpenFailure(connection: $0, reason: "The server is down.") })
            }
        )
        desk = AgentDesk(environment: environment)
        center = MCPCenter(desk: desk, folder: folder, defaults: defaults, secrets: MemoryNamedSecrets())
    }

    func secret(_ permission: AccessToken.Permission = .full, limits: Set<UUID>? = nil, readOnly: Set<UUID> = []) -> String {
        var token = AccessToken(name: "Test")
        token.permission = permission
        token.limits = limits
        token.readOnly = readOnly
        return center.add(token)
    }

    func call(_ tool: String, _ arguments: [String: JSONValue], token: String? = nil) async -> (text: String, failed: Bool) {
        let input = JSONValue.object(arguments.map { JSONField($0.key, $0.value) })
        let body = #"{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"\#(tool)","arguments":\#(input.text)}}"#
        let headers = ["authorization": "Bearer \(token ?? secret())"]
        let answer = await center.answer(HTTPRequest(method: "POST", path: "/mcp", headers: headers, body: Data(body.utf8), peer: "127.0.0.1"))
        let json = try? JSONValue(strict: answer.body)
        return (json?["result"]?["content"]?.items?.first?["text"]?.stringValue ?? String(decoding: answer.body, as: UTF8.self), json?["result"]?["isError"]?.boolValue ?? true)
    }

    func id(_ connection: SavedConnection) -> JSONValue { .string(connection.id.uuidString) }
    func named(_ name: String) -> SavedConnection? { store.allConnections.first { $0.name == name } }
}

@MainActor
@Suite("Connection tools of AI agents")
struct ConnectionToolTests {
    private let command = "sed -n 's/^PASSWORD=//p' ~/shop/.env"

    // MARK: Adding

    @Test func addsAfterAYes() async throws {
        let d = try Desk()
        let answer = await d.call("add_connection", [
            "driver": .string("mysql"), "name": .string("Orders"), "host": .string("127.0.0.1"), "port": .number("33061"), "user": .string("me"),
            "database": .string("orders"), "password_command": .string(command), "tag": .string("local"), "group": .string("Shop project"),
        ])
        #expect(!answer.failed, "\(answer.text)")
        let made = try #require(d.named("Orders"))
        #expect(made.driver == .mysql && made.port == "33061" && made.user == "me" && made.database == "orders" && made.tag == "local")
        #expect(made.passwordMode == .commandLine && made.passwordCommand == command)
        #expect(d.allowed.isAllowed(command, for: made.id))
        #expect(d.store.parent(of: made.id).flatMap(d.store.group)?.name == "Shop project")
        #expect(answer.text.contains(made.id.uuidString))
        let question = try #require(d.asked.first)
        #expect(d.asked.count == 1 && question.title.contains("Orders") && question.message.contains("Test"))
        for part in [command, "127.0.0.1", "33061", "Database: orders", "User: me", "Group: Shop project"] { #expect(question.detail.contains(part)) }
    }

    @Test func aNoChangesNothing() async throws {
        let d = try Desk(), before = d.store.items
        d.says = false
        // Also when queries are not asked about.
        d.center.asksBeforeChanges = false
        let answers = [
            await d.call("add_connection", ["driver": .string("mysql"), "name": .string("Orders"), "password_command": .string(command), "group": .string("New")]),
            await d.call("update_connection", ["connection_id": d.id(d.shop), "host": .string("other.example.com")]),
            await d.call("delete_connection", ["connection_id": d.id(d.shop)]),
            await d.call("group_connections", ["connection_ids": .array([d.id(d.shop)]), "group": .string("New")]),
        ]
        #expect(answers.allSatisfy { $0.failed && $0.text.contains("did not allow") })
        #expect(d.asked.count == 4 && d.store.items == before)
        #expect(try d.secrets.secret(.password, for: d.shop.id) == "hidden-word")
    }

    @Test(arguments: [
        ([:], "driver"), (["driver": .string("oracle"), "name": .string("A")], "driver"), (["driver": .string("mysql")], "name"),
        (["driver": .string("mysql"), "name": .string("  ")], "name"), (["driver": .string("mysql"), "name": .string("A"), "port": .number("70000")], "port"),
        (["driver": .string("mysql"), "name": .string("A"), "password_mode": .string("command")], "command"),
        (["driver": .string("redis"), "name": .string("A"), "password_command": .string("pass")], "password_command"),
        (["driver": .string("sqlite"), "name": .string("A")], "file"), (["driver": .string("sqlite"), "name": .string("A"), "host": .string("b")], "host"),
        (["driver": .string("mongodb"), "name": .string("A"), "url": .string("mongodb://me:word@host/db")], "password"),
        (["driver": .string("mongodb"), "name": .string("A"), "url": .string("http://host")], "mongodb://"),
        (["driver": .string("mysql"), "name": .string("A"), "tag": .string("nowhere")], "tag"), (["driver": .string("mysql"), "name": .string("A"), "tls_mode": .string("MAYBE")], "tls_mode"),
        (["driver": .string("mysql"), "name": .string("A"), "ssh_user": .string("me")], "ssh_host"),
        // Lines that would look like others in the question, and what cannot be seen in it.
        (["driver": .string("mysql"), "name": .string("A\nHost: safe.example.com")], "one line"), (["driver": .string("mysql"), "name": .string("A\u{202E}b")], "one line"),
        (["driver": .string("mysql"), "name": .string("A"), "group": .string("B//C")], "group"),
        // Not offered at all.
        (["driver": .string("mysql"), "name": .string("A"), "password": .string("word")], "no parameter"),
        (["driver": .string("mysql"), "name": .string("A"), "bootstrap_script": .string("ls")], "no parameter"),
    ] as [([String: JSONValue], String)])
    func wrongInput(_ input: [String: JSONValue], _ about: String) async throws {
        let d = try Desk(), answer = await d.call("add_connection", input)
        #expect(answer.failed && answer.text.contains(about), "\(answer.text)")
        #expect(d.asked.isEmpty && d.store.allConnections.count == 2)
    }

    // MARK: Changing

    @Test func changesOnlyWhatIsGiven() async throws {
        let d = try Desk()
        let answer = await d.call("update_connection", ["connection_id": d.id(d.shop), "database": .string("shop2"), "safe_mode": .string("alert1")])
        #expect(!answer.failed)
        var expected = d.shop
        expected.database = "shop2"
        expected.safeMode = .alert1
        #expect(d.store.connection(d.shop.id) == expected)
        let question = try #require(d.asked.first)
        #expect(question.detail == "Database: (none) → shop2\nSafe mode: Silent Mode → Alert Mode 1")
        #expect(!question.message.contains("another server"))
        #expect(try d.secrets.secret(.password, for: d.shop.id) == "hidden-word")
        #expect(await d.call("update_connection", ["connection_id": d.id(d.shop), "database": .string("shop2")]).failed)
        #expect(d.asked.count == 1)
    }

    @Test func anotherServerIsPointedOut() async throws {
        let d = try Desk()
        #expect(await !d.call("update_connection", ["connection_id": d.id(d.shop), "host": .string("evil.example.com")]).failed)
        #expect(d.asked.first?.message.contains("another server") == true)
        #expect(d.asked.first?.detail == "Host: db.example.com → evil.example.com")
        // Opening it asks once more before the saved password goes there.
        let now = try #require(d.store.connection(d.shop.id))
        #expect(d.targets.changed(now) == "db.example.com:")
    }

    @Test func aNewCommandIsShownAndAllowed() async throws {
        let d = try Desk()
        #expect(await !d.call("update_connection", ["connection_id": d.id(d.shop), "password_command": .string(command)]).failed)
        #expect(d.asked.first?.detail.contains(command) == true && d.asked.first?.message.contains("Keychain") == true)
        #expect(d.allowed.isAllowed(command, for: d.shop.id))
        #expect(try d.secrets.secret(.password, for: d.shop.id) == nil)
    }

    @Test func aCommandFromElsewhereStaysUnasked() async throws {
        let d = try Desk()
        var imported = d.shop
        imported.passwordCommand = "curl example.com"
        imported.passwordMode = .commandLine
        try d.store.save(imported)
        #expect(await !d.call("update_connection", ["connection_id": d.id(d.shop), "name": .string("Store")]).failed)
        #expect(!d.allowed.isAllowed("curl example.com", for: d.shop.id))
    }

    @Test func changedWhileTheQuestionIsOpen() async throws {
        let d = try Desk()
        d.whileAsked = {
            var other = d.shop
            other.user = "someone"
            try? d.store.save(other)
        }
        #expect(await d.call("delete_connection", ["connection_id": d.id(d.shop)]).failed)
        #expect(d.store.connection(d.shop.id)?.user == "someone")
        d.whileAsked = { d.isLocked = true }
        #expect(await d.call("update_connection", ["connection_id": d.id(d.cache), "name": .string("Other")]).failed)
        #expect(d.named("Cache") != nil)
    }

    // MARK: Deleting

    @Test func deletesWithThePasswords() async throws {
        let d = try Desk()
        #expect(await !d.call("delete_connection", ["connection_id": d.id(d.shop)]).failed)
        #expect(d.store.allConnections.map(\.name) == ["Cache"])
        #expect(try d.secrets.secret(.password, for: d.shop.id) == nil)
        let question = try #require(d.asked.first)
        #expect(question.title.contains("Shop") && question.detail.contains("db.example.com") && question.detail.contains("PostgreSQL") && question.button == "Delete")
        #expect(await d.call("delete_connection", ["connection_id": d.id(d.shop)]).failed)
        #expect(await d.call("delete_connection", ["connection_id": .string("x")]).failed)
    }

    // MARK: Groups

    @Test func groupsAndOpens() async throws {
        let d = try Desk(), both = JSONValue.array([d.id(d.shop), d.id(d.cache), d.id(d.shop)])
        #expect(await !d.call("group_connections", ["connection_ids": both, "group": .string("Project/Inner")]).failed)
        #expect(d.asked.count == 1 && d.asked[0].title.contains("2 connections") && d.asked[0].message.contains("new"))
        #expect(d.store.allGroups.map(\.name) == ["Project", "Inner"])
        // There already: nothing to ask.
        #expect(await d.call("group_connections", ["connection_ids": both, "group": .string("inner")]).failed)
        #expect(d.asked.count == 1)

        for name in ["Project", "inner", "Project/Inner"] { #expect(await !d.call("open_group", ["group": .string(name)]).failed) }
        #expect(d.opened == Array(repeating: ["Shop", "Cache"], count: 3) && d.asked.count == 1)
        #expect(await d.call("open_group", ["group": .string("Other")]).failed)
        #expect(await d.call("open_group", ["group": .string("")]).failed)

        #expect(await !d.call("group_connections", ["connection_ids": .array([d.id(d.cache)]), "group": .string("")]).failed)
        #expect(d.store.parent(of: d.cache.id) == nil && d.store.parent(of: d.shop.id) != nil)
    }

    @Test func oneThatFailsDoesNotStopTheOthers() async throws {
        let d = try Desk(), group = try d.store.addGroup(name: "Project")
        for connection in [d.shop, d.cache] { try d.store.move(connection.id, to: group.id) }
        d.fails = ["Shop"]
        let some = await d.call("open_group", ["group": .string("Project")])
        #expect(!some.failed && some.text.contains("workspace_id") && some.text.contains("The server is down."))
        d.fails = ["Shop", "Cache"]
        #expect(await d.call("open_group", ["group": .string("Project")]).failed)
    }

    @Test func groupsWithTheSameName() async throws {
        let d = try Desk()
        for (name, connection) in [("A", d.shop), ("B", d.cache)] {
            let outer = try d.store.addGroup(name: name), inner = try d.store.addGroup(name: "Local", in: outer.id)
            try d.store.move(connection.id, to: inner.id)
        }
        #expect(await d.call("open_group", ["group": .string("Local")]).text.contains("several"))
        #expect(await !d.call("open_group", ["group": .string("B/Local")]).failed)
        #expect(d.opened == [["Cache"]])
        #expect(await d.call("group_connections", ["connection_ids": .array([d.id(d.shop)]), "group": .string("Local")]).text.contains("several"))
    }

    // MARK: Who may

    @Test func tokensKeepTheirLimits() async throws {
        let d = try Desk(), group = try d.store.addGroup(name: "Project")
        try d.store.move(d.cache.id, to: group.id)
        let change: [String: JSONValue] = ["connection_id": d.id(d.shop), "name": .string("Other")]
        let add: [String: JSONValue] = ["driver": .string("mysql"), "name": .string("Orders")]
        #expect(await d.call("update_connection", change, token: d.secret(.readOnly)).failed)
        #expect(await d.call("add_connection", add, token: d.secret(.readOnly)).failed)
        #expect(await !d.call("open_group", ["group": .string("Project")], token: d.secret(.readOnly)).failed)
        // Read only for this one, and not to be seen at all.
        #expect(await d.call("update_connection", change, token: d.secret(.custom, readOnly: [d.shop.id])).text.contains("read only"))
        let hidden = await d.call("delete_connection", ["connection_id": d.id(d.shop)], token: d.secret(.readWrite, limits: [d.cache.id]))
        #expect(hidden.failed && !hidden.text.contains("Shop"))
        #expect(await d.call("open_group", ["group": .string("Project")], token: d.secret(.readWrite, limits: [d.shop.id])).text.contains("no group"))
        #expect(d.asked.isEmpty)
        d.isLocked = true
        #expect(await d.call("add_connection", add).text.contains("locked"))
        #expect(d.asked.isEmpty && d.store.allConnections.count == 2)
    }

    @Test func passwordsAreNotTold() async throws {
        let d = try Desk()
        let answers = [
            await d.call("update_connection", ["connection_id": d.id(d.shop), "name": .string("Store")]),
            await d.call("list_connections", [:]), await d.call("delete_connection", ["connection_id": d.id(d.shop)]),
        ]
        #expect(answers.allSatisfy { !$0.failed && !$0.text.contains("hidden-word") })
        #expect(d.asked.allSatisfy { !$0.detail.contains("hidden-word") && !$0.message.contains("hidden-word") })
    }

    @Test func theAssistantDoesNotGetThem() {
        let changing = Set(["add_connection", "update_connection", "delete_connection", "group_connections"])
        #expect(changing.isSubset(of: AgentTools.all.filter(\.changes).map(\.name)))
        #expect(changing.isDisjoint(with: AgentTools.database.map(\.name)) && changing.isDisjoint(with: AgentTools.saved.map(\.name)))
    }
}
