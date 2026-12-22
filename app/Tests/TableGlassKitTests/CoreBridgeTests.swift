import Foundation
import TableGlassCore
import Testing
@testable import TableGlassKit

@Suite("Saved connection to core settings")
struct CoreBridgeTests {
    private func config(_ c: SavedConnection, password: String = "pw", ssh: String = "sshpw") async throws -> ConnectionConfig {
        try await CoreConnector.config(for: c, password: password, sshPassword: ssh, sshKeyPassphrase: "phrase")
    }

    @Test("Host, port, user, password, database and the default port")
    func basics() async throws {
        var c = SavedConnection(driver: .postgres)
        c.host = " db.example.test "
        c.user = "shop"
        c.database = "orders"
        var made = try await config(c)
        #expect(made.engine == .postgres)
        #expect(made.host == "db.example.test")
        #expect(made.port == 5432)
        #expect(made.user == "shop")
        #expect(made.password == "pw")
        #expect(made.database == "orders")
        #expect(made.tls == .preferred)
        #expect(made.ssh == nil)

        c.port = "6543"
        made = try await config(c)
        #expect(made.port == 6543)

        c.port = "70000"
        await #expect(throws: ConnectionFailure("Port must be a number from 1 to 65535.")) {
            _ = try await config(c)
        }
    }

    @Test("No password mode sends no password")
    func noPassword() async throws {
        var c = SavedConnection(driver: .mysql)
        c.host = "h"
        c.passwordMode = .noPassword
        #expect(try await config(c).password == nil)
    }

    @Test("The password command's output is the password; a failing command is reported")
    func passwordCommand() async throws {
        var c = SavedConnection(driver: .mysql)
        c.host = "h"
        c.passwordMode = .commandLine
        c.passwordCommand = "printf 'from-command\\n'"
        #expect(try await config(c).password == "from-command")
        c.passwordCommand = "exit 3"
        await #expect(throws: ConnectionFailure("The password command ended with status 3.")) {
            _ = try await config(c)
        }
        c.passwordCommand = "  "
        await #expect(throws: ConnectionFailure("The password command is empty.")) {
            _ = try await config(c)
        }
    }

    @Test("Every SSL mode name of every driver has a level")
    func tls() {
        #expect(CoreConnector.tls("DISABLED") == .disabled)
        #expect(CoreConnector.tls("SSL_OFF") == .disabled)
        #expect(CoreConnector.tls("NO SSL") == .disabled)
        #expect(CoreConnector.tls("PREFERRED") == .preferred)
        #expect(CoreConnector.tls("REQUIRED") == .required)
        #expect(CoreConnector.tls("ENFORCE") == .required)
        #expect(CoreConnector.tls("SSL_VERIFY_NONE") == .required)
        #expect(CoreConnector.tls("VERIFY-CA") == .verifyCa)
        #expect(CoreConnector.tls("VERIFY-FULL") == .verifyFull)
        #expect(CoreConnector.tls("VERIFY-IDENTITY") == .verifyFull)
        #expect(CoreConnector.tls("SSL_VERIFY_PEER") == .verifyFull)
        #expect(CoreConnector.tls("USE SSL") == .verifyFull)
        // No name of the form is left to the fallback.
        let known: Set<String> = [
            "DISABLED", "SSL_OFF", "NO SSL", "PREFERRED", "ALLOW", "REQUIRED", "ENFORCE", "SSL_VERIFY_NONE",
            "USE SSL (Allow Invalid Certificates)", "VERIFY-CA", "VERIFY-FULL", "VERIFY-IDENTITY",
            "VERIFY-SERVER-CERT", "SSL_VERIFY_PEER", "USE SSL",
        ]
        for driver in Driver.allCases {
            for mode in driver.sslModes {
                #expect(known.contains(mode), "\(driver) \(mode)")
            }
        }
    }

    @Test("SQLite uses the file, a socket uses the socket path")
    func fileAndSocket() async throws {
        var file = SavedConnection(driver: .sqlite)
        file.filePath = "~/shop.sqlite"
        let made = try await config(file)
        #expect(made.filePath == NSString(string: "~/shop.sqlite").expandingTildeInPath)
        #expect(made.createFile)

        var socket = SavedConnection(driver: .mysql)
        socket.usesSocket = true
        socket.host = "/tmp/mysql.sock"
        #expect(try await config(socket).socketPath == "/tmp/mysql.sock")
    }

    @Test("SSH with a password and with a key")
    func ssh() async throws {
        var c = SavedConnection(driver: .postgres)
        c.host = "db"
        c.ssh.isEnabled = true
        c.ssh.host = "bastion.example.test"
        c.ssh.user = "deploy"
        var tunnel = try #require(try await config(c).ssh)
        #expect(tunnel.host == "bastion.example.test")
        #expect(tunnel.port == 22)
        #expect(tunnel.user == "deploy")
        #expect(tunnel.auth == .password(password: "sshpw"))

        c.ssh.usesKey = true
        c.ssh.keyPath = "/keys/id_ed25519"
        c.ssh.port = "2222"
        tunnel = try #require(try await config(c).ssh)
        #expect(tunnel.port == 2222)
        #expect(tunnel.auth == .privateKey(path: "/keys/id_ed25519", passphrase: "phrase"))
    }

    @Test("A MongoDB URL gets its password back")
    func mongoURL() async throws {
        var c = SavedConnection(driver: .mongodb)
        c.url = "mongodb://shop@127.0.0.1:27018/orders?authSource=admin"
        let made = try await config(c, password: "secret")
        #expect(made.engine == .mongodb)
        #expect(made.host == "127.0.0.1")
        #expect(made.port == 27018)
        #expect(made.user == "shop")
        #expect(made.password == "secret")
        #expect(made.database == "orders")
    }
}
