import Foundation
import TableGlassCore
import Testing
@testable import TableGlassKit

/// Answers the questions of a connection, and remembers them.
private final class FakeAsker: ConnectionAsking, @unchecked Sendable {
    var text: String? = "typed"
    var keep = false
    var accepts = true
    private(set) var asked: [String] = []
    private(set) var details: [String] = []

    func secret(title: String, message: String, offersToKeep: Bool) async -> (text: String, keep: Bool)? {
        asked.append(title)
        return text.map { ($0, keep) }
    }
    func confirm(title: String, message: String, detail: String, button: String) async -> Bool {
        asked.append(title)
        details.append(detail)
        return accepts
    }
}

@Suite("Connection options: passwords to ask for, commands, SSH, certificates")
struct ConnectionOptionTests {
    private func defaults() -> UserDefaults {
        let name = "tg-options-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: testSuite(name))!
        defaults.removePersistentDomain(forName: testSuite(name))
        return defaults
    }

    private func connector(_ asker: FakeAsker, secrets: SecretStore = MemorySecretStore(), allowed: AllowedCommands? = nil) -> CoreConnector {
        let own = defaults()
        return CoreConnector(secrets: secrets, asking: asker, knownHosts: KnownSSHHosts(defaults: own), allowed: allowed ?? AllowedCommands(defaults: own))
    }

    private func config(_ connection: SavedConnection, password: String = "") async throws -> ConnectionConfig {
        try await CoreConnector.config(for: connection, password: password, sshPassword: "", sshKeyPassphrase: nil)
    }

    @Test("Every field of the form reaches the core")
    func fields() async throws {
        var pg = SavedConnection(driver: .postgres)
        pg.host = "db"
        pg.sslKeyPath = "~/k.pem"
        pg.sslCertPath = "/c.pem"
        pg.sslCAPath = "/ca.pem"
        pg.sslNegotiation = "DIRECT"
        pg.options = [SavedConnection.Option.disableChannelBinding, SavedConnection.Option.loadSystemSchemas]
        var made = try await config(pg)
        #expect(made.tlsKeyPath == NSHomeDirectory() + "/k.pem" && made.tlsCertPath == "/c.pem" && made.tlsCaPath == "/ca.pem")
        #expect(made.tlsDirect && made.disableChannelBinding && made.systemSchemas && !made.localInfile)
        pg.host = "/tmp"
        pg.port = "5433"
        made = try await config(pg)
        #expect(made.socketPath == "/tmp" && made.port == 5433)

        var my = SavedConnection(driver: .mysql)
        my.options = [SavedConnection.Option.cleartextPlugin, SavedConnection.Option.loadDataLocalInfile]
        made = try await config(my)
        #expect(made.cleartextPassword && made.localInfile && !made.tlsDirect && made.tlsCertPath == nil)

        var redis = SavedConnection(driver: .redis)
        redis.host = "a,b:26380"
        redis.redisMode = "Sentinel"
        made = try await config(redis)
        #expect(made.sentinel && made.host == "a,b:26380" && made.port == nil)
        redis.port = "7000"
        #expect(try await config(redis).port == 7000)
        redis.usesSocket = true
        #expect(try await config(redis).sentinel == false)

        var mongo = SavedConnection(driver: .mongodb)
        mongo.url = "mongodb://h/admin?tls=true"
        mongo.sslMode = "NO SSL"
        #expect(try await config(mongo).tls == .required)
        mongo.url = "mongodb://h/admin"
        #expect(try await config(mongo).tls == .disabled)
        mongo.sslMode = "USE SSL"
        mongo.sslKeyPath = "/both.pem"
        made = try await config(mongo)
        #expect(made.tls == .verifyFull && made.tlsKeyPath == "/both.pem")
    }

    @Test("Ask every time: asked once per connect, again after a failure, and Cancel says so")
    func asks() async throws {
        let asker = FakeAsker()
        let connector = connector(asker)
        var connection = SavedConnection(driver: .postgres)
        connection.name = "Shop"
        connection.host = "127.0.0.1"
        connection.port = "1"
        connection.passwordMode = .askEveryTime
        await #expect(throws: ConnectionFailure.self) { _ = try await connector.open(connection) }
        await #expect(throws: ConnectionFailure.self) { _ = try await connector.open(connection) }
        #expect(asker.asked == ["Password for Shop", "Password for Shop"])
        // The dump tools and the connection share one answer until it is forgotten.
        #expect(try await connector.password(for: connection) == "typed")
        #expect(try await connector.password(for: connection) == "typed")
        #expect(asker.asked.count == 3)
        connector.forgetAsked(connection.id)
        asker.text = nil
        await #expect(throws: ConnectionFailure("Not connected: no password was given.", isCancelled: true)) { _ = try await connector.password(for: connection) }
        // Typed in the form: Test does not ask.
        await #expect(throws: ConnectionFailure.self) { _ = try await connector.test(connection, password: "x", sshPassword: "") }
        #expect(asker.asked.count == 4)
    }

    @Test("Bootstrap: the script runs before and the SQL after; a failure of either closes the connection")
    func bootstrap() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tg-boot-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let asker = FakeAsker()
        let connector = connector(asker)
        var connection = SavedConnection(driver: .sqlite)
        connection.filePath = folder.appendingPathComponent("a.db").path
        connection.bootstrapScript = "echo ran > '\(folder.path)/ran.txt'"
        connection.bootstrapSQL = "CREATE TABLE made (id INTEGER); INSERT INTO made VALUES (7);"
        let backend = try await connector.open(connection)
        #expect(FileManager.default.fileExists(atPath: folder.path + "/ran.txt"))
        #expect(try await backend.loadItems().flatMap(\.items).map(\.name) == ["made"])
        await backend.disconnect()
        // It was asked about once, with the script to read.
        #expect(asker.asked == ["Run a script on this Mac?"] && asker.details == [connection.bootstrapScript])

        await #expect(throws: ConnectionFailure.self) { _ = try await connector.open(connection) }
        #expect(asker.asked.count == 1)

        connection.bootstrapSQL = ""
        connection.bootstrapScript = "echo no luck >&2; exit 3"
        do {
            _ = try await connector.open(connection)
            Issue.record("a failing script must not connect")
        } catch {
            #expect(error.localizedDescription.contains("status 3") && error.localizedDescription.contains("no luck"))
        }
        asker.accepts = false
        connection.bootstrapScript = "touch '\(folder.path)/never.txt'"
        await #expect(throws: ConnectionFailure.self) { _ = try await connector.open(connection) }
        #expect(!FileManager.default.fileExists(atPath: folder.path + "/never.txt"))
    }

    @Test("A command typed in the form is allowed; one that came with the connection is not")
    @MainActor
    func allowedCommands() {
        let allowed = AllowedCommands(defaults: defaults())
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("tg-\(UUID().uuidString).json")
        var imported = SavedConnection(driver: .sqlite)
        imported.name = "x"
        imported.filePath = "/tmp/x.db"
        imported.bootstrapScript = "came with the file"
        let form = ConnectionFormModel(connection: imported, isNew: false, store: ConnectionStore(fileURL: file), secrets: MemorySecretStore(), allowed: allowed)
        #expect(form.save())
        #expect(!allowed.isAllowed("came with the file", for: imported.id))
        form.draft.bootstrapScript = "typed here"
        #expect(form.save())
        #expect(allowed.isAllowed("typed here", for: imported.id))
        #expect(!allowed.isAllowed("typed here", for: UUID()))
    }

    @Test("A script that leaves something running does not hold the connection; one that hangs is stopped")
    func scripts() async throws {
        let start = Date()
        let left = try await LocalCommand.run("/bin/bash", ["-c", "sleep 5 & echo done"], timeout: 4)
        #expect(left.status == 0 && left.output == "done" && Date().timeIntervalSince(start) < 3)
        await #expect(throws: ConnectionFailure.self) { _ = try await LocalCommand.run("/bin/bash", ["-c", "sleep 5"], timeout: 0.2) }
    }

    @Test("What ssh -G prints becomes host, port, user and keys")
    func sshConfig() async throws {
        let entry = SSHConfigEntry(output: "user deploy\nhostname 10.0.0.5\nport 2222\nidentityfile ~/.ssh/work key\nidentityfile /k2\nforwardagent no")
        #expect(entry.host == "10.0.0.5" && entry.port == 2222 && entry.user == "deploy")
        #expect(entry.keys == [NSHomeDirectory() + "/.ssh/work key", "/k2"])
        await #expect(throws: ConnectionFailure.self) { _ = try await SSHConfigEntry.read(host: "-oProxyCommand=x") }
    }

    @Test("Known SSH hosts are kept per host and port")
    func hosts() {
        let known = KnownSSHHosts(defaults: defaults())
        known.remember("SHA256:a", host: "Box", port: 22)
        #expect(known.fingerprint(host: "box", port: 22) == "SHA256:a" && known.fingerprint(host: "box", port: 23) == nil)
        known.remember("SHA256:b", host: "box", port: 22)
        #expect(known.fingerprint(host: "box", port: 22) == "SHA256:b")
    }
}
