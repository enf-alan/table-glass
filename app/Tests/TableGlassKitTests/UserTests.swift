import Foundation
import Testing
@testable import TableGlassKit

private final class Server: @unchecked Sendable {
    var users: [ServerUser] = [
        ServerUser(name: "app", global: ["LOGIN"], scoped: ["public.orders": ["SELECT"]]),
        ServerUser(name: "boss", global: ["LOGIN", "SUPERUSER"]),
    ]
    var sent: [String] = []
    /// A statement that holds this text is refused.
    var refuses: String?
    var listFailure: String?
}

private struct FakeManager: UserManaging {
    let server: Server
    var userDialect: UserDialect? = .postgres

    func loadUserDirectory() async throws -> UserDirectory {
        if let failure = server.listFailure { throw ConnectionFailure(failure) }
        return UserDirectory(users: server.users, scopes: ["public.customers", "public.orders"])
    }

    func sendUserStatement(_ sql: String) async throws {
        if let refuses = server.refuses, sql.contains(refuses) { throw ConnectionFailure("permission denied") }
        server.sent.append(sql)
        // Enough of a server for the list to follow what was sent.
        if sql.hasPrefix("CREATE ROLE \"") {
            let name = String(sql.dropFirst(13).prefix { $0 != "\"" })
            server.users.append(ServerUser(name: name, global: sql.contains(" LOGIN") ? ["LOGIN"] : []))
        } else if sql.hasPrefix("DROP ROLE \"") {
            let name = String(sql.dropFirst(11).prefix { $0 != "\"" })
            server.users.removeAll { $0.name == name }
        }
    }
}

@MainActor
@Suite("User management")
struct UserTests {
    private func loaded(_ server: Server = Server()) async -> (UsersModel, Server) {
        let model = UsersModel(dialect: .postgres, manager: FakeManager(server: server))
        await model.load()
        return (model, server)
    }

    @Test("PostgreSQL: a new role, a change of attributes, grants and a drop become statements")
    func postgresStatements() {
        let new = ServerUser(id: "n", name: "re\"ad", global: ["LOGIN", "CREATEDB"], scoped: ["public.orders": ["SELECT", "INSERT"]], isNew: true)
        #expect(UserSQL.statements(from: nil, to: new, password: "it's", .postgres) == [
            "CREATE ROLE \"re\"\"ad\" LOGIN CREATEDB NOCREATEROLE NOSUPERUSER NOREPLICATION NOBYPASSRLS PASSWORD 'it''s'",
            "GRANT SELECT, INSERT ON TABLE \"public\".\"orders\" TO \"re\"\"ad\"",
        ])
        let old = ServerUser(name: "app", global: ["LOGIN"], scoped: ["public.orders": ["SELECT", "DELETE"]])
        var edited = old
        edited.name = "app2"
        edited.global = ["SUPERUSER"]
        edited.scoped = ["public.orders": ["SELECT", "UPDATE"], "shop.items": ["TRUNCATE"]]
        #expect(UserSQL.statements(from: old, to: edited, password: nil, .postgres) == [
            "ALTER ROLE \"app\" RENAME TO \"app2\"",
            "ALTER ROLE \"app2\" NOLOGIN SUPERUSER",
            "REVOKE DELETE ON TABLE \"public\".\"orders\" FROM \"app2\"",
            "GRANT UPDATE ON TABLE \"public\".\"orders\" TO \"app2\"",
            "GRANT TRUNCATE ON TABLE \"shop\".\"items\" TO \"app2\"",
        ])
        #expect(UserSQL.statements(from: old, to: old, password: nil, .postgres).isEmpty)
        #expect(UserSQL.statements(from: old, to: old, password: "x", .postgres) == ["ALTER ROLE \"app\" PASSWORD 'x'"])
        #expect(UserSQL.drop(old, .postgres) == ["REVOKE ALL ON TABLE \"public\".\"orders\" FROM \"app\"", "DROP ROLE \"app\""])
    }

    @Test("MySQL: users are named with their host; privileges, database grants and limits become statements")
    func mysqlStatements() {
        let new = ServerUser(id: "n", name: "bob", host: "%", global: ["SELECT", "CREATE VIEW"], scoped: ["sh`op": ["INSERT"]], limits: ["questions": 100], isNew: true)
        #expect(UserSQL.statements(from: nil, to: new, password: "a\\b'c", .mysql) == [
            "CREATE USER 'bob'@'%' IDENTIFIED BY 'a\\\\b''c'",
            "GRANT SELECT, CREATE VIEW ON *.* TO 'bob'@'%'",
            "GRANT INSERT ON `sh``op`.* TO 'bob'@'%'",
            "ALTER USER 'bob'@'%' WITH MAX_QUERIES_PER_HOUR 100",
        ])
        #expect(UserSQL.statements(from: nil, to: ServerUser(id: "n", name: "x", host: "localhost", isNew: true), password: nil, .mariadb) == ["CREATE USER 'x'@'localhost'"])
        let old = ServerUser(name: "bob", host: "%", global: ["SELECT", "SUPER"], scoped: ["shop": ["SELECT"]], limits: ["connections": 5])
        var edited = old
        edited.host = "10.0.0.%"
        edited.global = ["SELECT", "GRANT OPTION"]
        edited.scoped = [:]
        edited.limits = ["connections": 0, "updates": 9]
        #expect(UserSQL.statements(from: old, to: edited, password: "p", .mysql) == [
            "RENAME USER 'bob'@'%' TO 'bob'@'10.0.0.%'",
            "ALTER USER 'bob'@'10.0.0.%' IDENTIFIED BY 'p'",
            "REVOKE SUPER ON *.* FROM 'bob'@'10.0.0.%'",
            "GRANT GRANT OPTION ON *.* TO 'bob'@'10.0.0.%'",
            "REVOKE SELECT ON `shop`.* FROM 'bob'@'10.0.0.%'",
            "ALTER USER 'bob'@'10.0.0.%' WITH MAX_USER_CONNECTIONS 0 MAX_UPDATES_PER_HOUR 9",
        ])
        #expect(UserSQL.drop(old, .mysql) == ["DROP USER 'bob'@'%'"])
        #expect(UserSQL.mysqlColumn(for: "CREATE TEMPORARY TABLES") == "Create_tmp_table_priv")
        #expect(UserSQL.mysqlColumn(for: "ALTER ROUTINE") == "Alter_routine_priv")
        #expect(UserSQL.mysqlColumn(for: "SELECT") == "Select_priv")
    }

    @Test("A password is never shown: not in the preview, not in the log")
    func masked() {
        #expect(UserSQL.masked("CREATE USER 'a'@'%' IDENTIFIED BY 'se''cr\\'et'") == "CREATE USER 'a'@'%' IDENTIFIED BY '••••••'")
        #expect(UserSQL.masked("CREATE ROLE \"a\" LOGIN PASSWORD 'secret'") == "CREATE ROLE \"a\" LOGIN PASSWORD '••••••'")
        #expect(UserSQL.masked("ALTER ROLE \"a\" PASSWORD 'ends with \\'") == "ALTER ROLE \"a\" PASSWORD '••••••'")
        #expect(UserSQL.masked("GRANT SELECT ON *.* TO 'a'@'%'") == "GRANT SELECT ON *.* TO 'a'@'%'")
    }

    @Test("A user without a name, without a host, or named like another is refused before anything is sent")
    func checks() {
        let one = ServerUser(id: "1", name: "a", host: "%")
        #expect(UserSQL.problem(with: one, among: [one], .mysql) == nil)
        #expect(UserSQL.problem(with: ServerUser(id: "2", name: " ", host: "%"), among: [one], .mysql) == "A user needs a name.")
        #expect(UserSQL.problem(with: ServerUser(id: "2", name: "b", host: ""), among: [one], .mysql)?.contains("needs a host") == true)
        #expect(UserSQL.problem(with: ServerUser(id: "2", name: "a", host: "%"), among: [one], .mysql)?.contains("two users") == true)
        #expect(UserSQL.problem(with: ServerUser(id: "2", name: "a", host: "%", limits: ["questions": -1]), among: [], .mysql)?.contains("below 0") == true)
    }

    @Test("The list is read, searched, and a user is picked; nothing is pending at first")
    func listed() async {
        let (model, _) = await loaded()
        #expect(model.users.map(\.name) == ["app", "boss"])
        #expect(!model.hasChanges && model.pendingText == "No changes")
        model.search = "BO"
        #expect(model.visibleUsers.map(\.name) == ["boss"])
        model.search = ""
        model.pick("app")
        model.pickScope("public.orders")
        #expect(model.granted.map(\.sql) == ["SELECT"])
        #expect(model.available.count == 6)
        #expect(model.grantCount(on: "public.orders") == 1 && model.grantCount(on: "public.customers") == 0)
        #expect(model.tabs.map { model.title(of: $0) } == ["General", "Global Privileges", "Table Privileges"])
    }

    @Test("Edits wait for Apply; Apply sends them, logs them without the password and reads the list again")
    func applied() async {
        let (model, server) = await loaded()
        var logged: [String] = []
        model.log = { logged.append($0) }
        model.add()
        #expect(model.selected?.name == "new_role" && model.selected?.isNew == true)
        model.setName("reader")
        model.setPassword("s3cret")
        model.pickScope("public.customers")
        model.grant("SELECT")
        model.pick("boss")
        model.setGlobal("SUPERUSER", false)
        model.delete("app")
        #expect(model.users.map(\.name) == ["boss", "reader"])
        #expect(model.statements.count == 5 && server.sent.isEmpty)
        #expect(!model.preview.joined().contains("s3cret"))
        #expect(await model.apply())
        #expect(server.sent == [
            "REVOKE ALL ON TABLE \"public\".\"orders\" FROM \"app\"",
            "DROP ROLE \"app\"",
            "ALTER ROLE \"boss\" NOSUPERUSER",
            "CREATE ROLE \"reader\" LOGIN NOCREATEDB NOCREATEROLE NOSUPERUSER NOREPLICATION NOBYPASSRLS PASSWORD 's3cret'",
            "GRANT SELECT ON TABLE \"public\".\"customers\" TO \"reader\"",
        ])
        #expect(logged.count == 5 && !logged.joined().contains("s3cret"))
        #expect(model.note == "Applied 5 statements." && model.problem == nil)
        #expect(model.selected?.name == "boss")
    }

    @Test("Apply stops at the first refused statement, says what was applied, and keeps the other edits")
    func refused() async {
        let (model, server) = await loaded()
        model.add()
        model.setName("reader")
        model.pickScope("public.orders")
        model.grant("DELETE")
        server.refuses = "GRANT"
        #expect(!(await model.apply()))
        #expect(model.problem?.contains("permission denied") == true)
        #expect(model.problem?.contains("1 of 2 statements were applied") == true)
        // The role exists now, so the next Apply sends only what is left.
        #expect(model.statements == ["GRANT DELETE ON TABLE \"public\".\"orders\" TO \"reader\""])
        #expect(model.users.first { $0.name == "reader" }?.isNew == false)
        server.refuses = nil
        #expect(await model.apply())
        #expect(!model.hasChanges)
    }

    @Test("A wrong user is shown and nothing is sent; the safe mode question can stop the send; Reload drops the edits")
    func stopped() async {
        let (model, server) = await loaded()
        model.add()
        model.setName("")
        #expect(!(await model.apply()))
        #expect(model.problem == "A role needs a name." && server.sent.isEmpty)
        model.setName("app")
        #expect(!(await model.apply()))
        #expect(model.problem?.contains("two roles named app") == true)
        model.setName("ok")
        model.setPassword("pw")
        var asked: [String] = []
        model.confirm = { asked = $0; return false }
        #expect(!(await model.apply()))
        #expect(server.sent.isEmpty && asked.count == 1 && !asked[0].contains("'pw'"))
        await model.reload()
        #expect(model.users.map(\.name) == ["app", "boss"] && !model.hasChanges)
    }

    @Test("A list that cannot be read says so")
    func unreadable() async {
        let server = Server()
        server.listFailure = "permission denied for table user"
        let (model, _) = await loaded(server)
        #expect(model.users.isEmpty)
        #expect(model.problem?.contains("permission denied") == true)
    }
}
