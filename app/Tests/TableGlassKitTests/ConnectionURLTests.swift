import Foundation
import Testing
@testable import TableGlassKit

@Suite("Connection URLs")
struct ConnectionURLTests {
    @Test("A plain PostgreSQL URL")
    func plainPostgres() throws {
        let parsed = try ConnectionURL.parse("postgresql://tableglass:tableglass-test@127.0.0.1:54320/tableglass")
        #expect(parsed.connection.driver == .postgres)
        #expect(parsed.connection.user == "tableglass")
        #expect(parsed.password == "tableglass-test")
        #expect(parsed.connection.host == "127.0.0.1")
        #expect(parsed.connection.port == "54320")
        #expect(parsed.connection.database == "tableglass")
        #expect(parsed.connection.passwordMode == .keychain)
        #expect(parsed.connection.ssh.isEnabled == false)
    }

    @Test("Each scheme gives its driver", arguments: [
        ("postgres", Driver.postgres), ("postgresql", .postgres), ("mysql", .mysql), ("mariadb", .mariadb),
        ("redis", .redis), ("valkey", .valkey), ("MySQL", .mysql),
    ])
    func schemes(scheme: String, driver: Driver) throws {
        #expect(try ConnectionURL.parse("\(scheme)://host").connection.driver == driver)
    }

    @Test("No port means the driver's default port")
    func defaultPort() throws {
        let parsed = try ConnectionURL.parse("mysql://root@db.example.test/shop")
        #expect(parsed.connection.port == "")
        #expect(parsed.connection.effectivePort == 3306)
        #expect(parsed.password == nil)
        #expect(parsed.connection.passwordMode == .noPassword)
    }

    @Test("Percent-encoded user, password and database are decoded")
    func encoded() throws {
        let parsed = try ConnectionURL.parse("postgresql://us%40er:p%40ss%3Aw%2Frd%20x@host/my%20db")
        #expect(parsed.connection.user == "us@er")
        #expect(parsed.password == "p@ss:w/rd x")
        #expect(parsed.connection.database == "my db")
    }

    @Test("A password that holds an unencoded @ still splits at the last @")
    func atInPassword() throws {
        let parsed = try ConnectionURL.parse("mysql://root:a@b@host:3307/db")
        #expect(parsed.password == "a@b")
        #expect(parsed.connection.host == "host")
        #expect(parsed.connection.port == "3307")
    }

    @Test("The SSH form")
    func ssh() throws {
        let parsed = try ConnectionURL.parse(
            "postgresql+ssh://deploy:sshpw@bastion.example.test:2222/app:dbpw@10.0.0.5:5433/main?usePrivateKey=true"
        )
        let c = parsed.connection
        #expect(c.ssh.isEnabled)
        #expect(c.ssh.user == "deploy")
        #expect(parsed.sshPassword == "sshpw")
        #expect(c.ssh.host == "bastion.example.test")
        #expect(c.ssh.port == "2222")
        #expect(c.ssh.usesKey)
        #expect(c.user == "app")
        #expect(parsed.password == "dbpw")
        #expect(c.host == "10.0.0.5")
        #expect(c.port == "5433")
        #expect(c.database == "main")
    }

    @Test("An IPv6 host in brackets")
    func ipv6() throws {
        let parsed = try ConnectionURL.parse("redis://[::1]:63790/0")
        #expect(parsed.connection.host == "::1")
        #expect(parsed.connection.port == "63790")
        #expect(parsed.connection.database == "0")
    }

    @Test("Options: name, colour, tag, SSL mode, safe mode, dialect")
    func options() throws {
        let parsed = try ConnectionURL.parse(
            "mysql://u@h/d?name=Shop%20live&statusColor=ff3b30&env=production&tLSMode=2"
                + "&safeModeLevel=2&advancedSafeModeLevel=1&driverVersion=1"
        )
        let c = parsed.connection
        #expect(c.name == "Shop live")
        #expect(c.statusColor == "FF3B30")
        #expect(c.tag == "production")
        #expect(c.sslMode == "REQUIRED")
        #expect(c.safeMode == .safe2)
        #expect(c.dialect == "Old - Old MySQL")
    }

    @Test("Options with values that make no sense are ignored")
    func badOptions() throws {
        let c = try ConnectionURL.parse("mysql://u@h/d?statusColor=red&tLSMode=99&driverVersion=x&safeModeLevel=7").connection
        #expect(c.statusColor == "")
        #expect(c.sslMode == "")
        #expect(c.dialect == "")
        #expect(c.safeMode == .silent)
    }

    @Test("A SQLite URL is a file path")
    func sqlite() throws {
        let c = try ConnectionURL.parse("sqlite:///Users/me/My%20Data/shop.sqlite?name=Shop").connection
        #expect(c.driver == .sqlite)
        #expect(c.filePath == "/Users/me/My Data/shop.sqlite")
        #expect(c.name == "Shop")
    }

    @Test("A MongoDB URL is kept whole, without the app's own options")
    func mongo() throws {
        let c = try ConnectionURL.parse(
            "mongodb://tableglass:tableglass-test@127.0.0.1:27018/tableglass?authSource=admin&name=Mongo%20test&env=local"
        ).connection
        #expect(c.driver == .mongodb)
        #expect(c.url == "mongodb://tableglass:tableglass-test@127.0.0.1:27018/tableglass?authSource=admin")
        #expect(c.name == "Mongo test")
        #expect(c.tag == "local")
        #expect(c.subtitle == "mongodb://tableglass@127.0.0.1:27018/tableglass?authSource=admin")
    }

    @Test("rediss means TLS")
    func rediss() throws {
        #expect(try ConnectionURL.parse("rediss://cache.example.test").connection.sslMode == "SSL_VERIFY_PEER")
    }

    @Test("Wrong input gives a clear error", arguments: [
        ("", ConnectionURL.ParseError.empty),
        ("   ", .empty),
        ("localhost:5432", .noScheme),
        ("just some words", .noScheme),
        ("oracle://host/db", .unknownDriver("oracle")),
        ("postgresql://", .noHost),
        ("postgresql://user:pw@/db", .noHost),
        ("mysql://host:port/db", .badPort("port")),
        ("mysql://host:70000/db", .badPort("70000")),
        ("mongodb://", .noHost),
    ])
    func errors(text: String, expected: ConnectionURL.ParseError) {
        #expect(throws: expected) { try ConnectionURL.parse(text) }
        #expect(expected.errorDescription?.isEmpty == false)
    }

    @Test("Writing then reading gives the same connection", arguments: Driver.allCases)
    func roundTrip(driver: Driver) throws {
        var c = SavedConnection(driver: driver)
        c.name = "Round trip & more"
        c.statusColor = "34C759"
        c.tag = "staging"
        c.safeMode = .alert2
        switch driver {
        case .sqlite:
            c.filePath = "/tmp/a b/file.db"
        case .mongodb:
            c.url = "mongodb://u:p@h1:27017,h2:27017/db?replicaSet=rs0"
        default:
            c.host = "db.example.test"
            c.port = "6000"
            c.user = "us er"
            c.database = "main"
            c.sslMode = driver.sslModes[1]
            c.ssh.isEnabled = true
            c.ssh.host = "bastion"
            c.ssh.user = "ops"
            c.ssh.usesKey = true
        }
        if !driver.dialects.isEmpty {
            c.dialect = driver.dialects[1]
        }
        let needsPasswords = driver != .sqlite && driver != .mongodb
        let text = ConnectionURL.string(
            for: c, password: needsPasswords ? "p@ss/word" : nil, sshPassword: needsPasswords ? "s:sh" : nil
        )
        let parsed = try ConnectionURL.parse(text)
        var back = parsed.connection
        back.id = c.id
        if needsPasswords {
            #expect(parsed.password == "p@ss/word")
            #expect(parsed.sshPassword == "s:sh")
        }
        // Empty SSL mode and dialect mean "the first one"; compare what is in effect.
        #expect(back.effectiveSSLMode == c.effectiveSSLMode)
        back.sslMode = c.sslMode
        #expect(back == c)
    }

    @Test("Without a password given, none is written")
    func noPasswordWritten() {
        var c = SavedConnection(driver: .postgres)
        c.host = "h"
        c.user = "u"
        let text = ConnectionURL.string(for: c)
        #expect(text.hasPrefix("postgresql://u@h/?"))
    }

    @Test("A password is hidden for display")
    func hidden() {
        #expect(ConnectionURL.withoutPassword("mongodb://u:secret@h:1/db") == "mongodb://u@h:1/db")
        #expect(ConnectionURL.withoutPassword("mongodb://h:1/db") == "mongodb://h:1/db")
        #expect(ConnectionURL.withoutPassword("mongodb://u@h/db?x=a:b@c") == "mongodb://u@h/db?x=a:b@c")
        #expect(ConnectionURL.withoutPassword("not a url") == "not a url")
    }

    @Test("Another MongoDB database is opened with the same sign-in")
    func openingDatabase() {
        for (url, expected) in [
            ("mongodb://ada@h:1/shop", "mongodb://ada@h:1/other?authSource=shop"),
            ("mongodb://ada@h:1", "mongodb://ada@h:1/other?authSource=admin"),
            ("mongodb://ada@h:1/?tls=true", "mongodb://ada@h:1/other?tls=true&authSource=admin"),
            ("mongodb://ada@h:1/shop?authSource=admin&tls=true", "mongodb://ada@h:1/other?authSource=admin&tls=true"),
            ("mongodb://h:1/shop", "mongodb://h:1/other"),
        ] {
            #expect(ConnectionURL.openingDatabase("other", in: url) == expected)
        }
        #expect(ConnectionURL.openingDatabase("a b", in: "mongodb://h/x") == "mongodb://h/a%20b")
    }
}
