import Foundation
import TableGlassCore

/// Turns a saved connection into what the database core needs, and opens it.
public final class CoreConnector: ConnectionTester, WorkspaceConnector, @unchecked Sendable {
    private let secrets: SecretStore
    private let asking: ConnectionAsking?
    private let knownHosts: KnownSSHHosts
    private let allowed: AllowedCommands
    private let log: SetupLog
    private let targets: KnownTargets
    /// Passwords of "Ask every time", kept in memory while the connection is in use, so that
    /// a reconnect or another database of the same workspace does not ask again.
    private let lock = NSLock()
    private var asked: [String: String] = [:]
    /// What identity providers gave, for the next connection of the same workspace.
    private var tokens: [UUID: BrowserSignIn.Kept] = [:]
    /// The passwords of links, which are not in the connection list and leave nothing in the Keychain.
    private var lent: [UUID: (password: String?, ssh: String?)] = [:]

    public init(
        secrets: SecretStore, asking: ConnectionAsking? = nil, knownHosts: KnownSSHHosts = .shared, allowed: AllowedCommands = .shared,
        log: SetupLog = .shared, targets: KnownTargets = .shared
    ) {
        self.secrets = secrets
        self.asking = asking
        self.knownHosts = knownHosts
        self.allowed = allowed
        self.log = log
        self.targets = targets
    }

    public func forgetAsked(_ connection: UUID) {
        lock.withLock {
            asked = asked.filter { !$0.key.hasPrefix(connection.uuidString) }
            tokens[connection] = nil
        }
    }

    public func lend(password: String?, sshPassword: String?, to connection: UUID) {
        lock.withLock { lent[connection] = (password, sshPassword) }
    }

    func lentPasswords(_ connection: UUID) -> (password: String?, ssh: String?)? { lock.withLock { lent[connection] } }

    /// The saved password, or the one that came with a link.
    func savedPassword(_ connection: UUID) -> String? {
        if let saved = (try? secrets.secret(.password, for: connection)) ?? nil, !saved.isEmpty { return saved }
        return lock.withLock { lent[connection]?.password }
    }
    /// Of an encrypted SQLite file.
    private func savedPassphrase(_ connection: UUID) -> String? { (try? secrets.secret(.sqlitePassphrase, for: connection)) ?? nil }
    private func savedSSHPassword(_ connection: UUID) -> String? {
        if let saved = (try? secrets.secret(.sshPassword, for: connection)) ?? nil, !saved.isEmpty { return saved }
        return lock.withLock { lent[connection]?.ssh }
    }

    // MARK: Test (the connection form, with the passwords typed in the form)

    public func test(_ connection: SavedConnection, password: String, sshPassword: String) async throws -> String {
        defer { forgetAsked(connection.id) }
        return try await connecting(connection, password: password, sshPassword: sshPassword) { config in
            try await testConnection(config: config, signIn: browserSignIn(for: connection))
        }
    }

    // MARK: Open (a workspace window, with the saved passwords)

    public func open(_ connection: SavedConnection) async throws -> WorkspaceBackend {
        let password = connection.driver == .sqlite ? savedPassphrase(connection.id) : savedPassword(connection.id), sshPassword = savedSSHPassword(connection.id)
        if !(password ?? "").isEmpty || !(sshPassword ?? "").isEmpty { try await checkTarget(connection) }
        return try await connecting(connection, password: password ?? "", sshPassword: sshPassword ?? "") { config -> WorkspaceBackend in
            switch connection.driver {
            case .postgres, .mysql, .mariadb, .sqlite:
                let link = try await connectSql(config: config)
                try await Self.runBootstrapSQL(connection, on: link)
                return SQLBackend(link: link)
            case .redis, .valkey:
                return KeyValueBackend(link: try await connectKeyValue(config: config))
            case .mongodb:
                return DocumentBackend(link: try await connectDocument(config: config, signIn: browserSignIn(for: connection)), database: config.database)
            }
        }
    }

    /// Everything around making a connection: the script before it, the passwords to ask for, the
    /// SSH server's key, and one more try when the user accepts a key that changed.
    private func connecting<T>(
        _ connection: SavedConnection, password: String, sshPassword: String, _ connect: (ConnectionConfig) async throws -> T
    ) async throws -> T {
        do {
            try await checkCommand(connection.bootstrapScript, "a script", of: connection)
            if connection.passwordMode == .commandLine { try await checkCommand(connection.passwordCommand, "a command", of: connection) }
            try await Self.runBootstrapScript(connection, log: log)
            var password = password
            if connection.passwordMode == .askEveryTime, !connection.driver.passwordModes.isEmpty, password.isEmpty {
                password = try await ask("password", for: connection, title: "Password for \(connection.title)", message: "\(connection.driver.displayName) user: \(connection.user.isEmpty ? "(none)" : connection.user)")
            }
            var config = try await Self.config(for: connection, password: password, sshPassword: sshPassword, sshKeyPassphrase: nil)
            if let ssh = config.ssh { log.write(connection.title, "SSH: looking for the server \(ssh.host):\(ssh.port)") }
            try await finishSSH(&config, of: connection)
            let passphraseSlot = "\(connection.id.uuidString).file"
            if connection.driver == .sqlite, password.isEmpty { config.passphrase = lock.withLock { asked[passphraseSlot] } }
            do {
                return try await logged(connection, config, connect)
            } catch let error as CoreError {
                if case .AuthFailed = error, connection.driver == .sqlite, let asking {
                    return try await withPassphrase(connection, config, slot: passphraseSlot, asking, connect)
                }
                guard case .Ssh = error, let changed = try await acceptedNewHostKey(config, of: connection) else { throw error }
                config.ssh?.hostKeyFingerprint = changed
                return try await logged(connection, config, connect)
            }
        } catch {
            // A wrong password must be asked for again, not used again.
            forgetAsked(connection.id)
            if connection.ssh.isEnabled, connection.driver.supportsSSH {
                log.write(connection.title, "SSH: not connected: \((error as? CoreError)?.text ?? error.localizedDescription)")
            }
            if let error = error as? CoreError {
                if case .Cancelled = error { throw ConnectionFailure(error.text, isCancelled: true) }
                throw ConnectionFailure(error.text)
            }
            throw error
        }
    }

    /// Asks for the passphrase of an encrypted file until one opens it or the user cancels.
    private func withPassphrase<T>(
        _ connection: SavedConnection, _ config: ConnectionConfig, slot: String, _ asking: ConnectionAsking,
        _ connect: (ConnectionConfig) async throws -> T
    ) async throws -> T {
        let file = "“\(URL(fileURLWithPath: connection.filePath).lastPathComponent)”"
        var config = config
        var message = (config.passphrase ?? "").isEmpty ? "\(file) is encrypted, or it is not a SQLite database." : "The saved passphrase does not open \(file)."
        while true {
            guard let answer = await asking.secret(title: "Passphrase for \(connection.title)", message: message, offersToKeep: true) else {
                throw ConnectionFailure("Not connected: no passphrase was given.", isCancelled: true)
            }
            config.passphrase = answer.text
            do {
                let opened = try await connect(config)
                lock.withLock { asked[slot] = answer.text }
                if answer.keep { try secrets.setSecret(answer.text, .sqlitePassphrase, for: connection.id) }
                return opened
            } catch CoreError.AuthFailed {
                message = "This passphrase does not open \(file). Try again."
            }
        }
    }

    /// The way to an identity provider, for a MongoDB server that asks for one.
    private func browserSignIn(for connection: SavedConnection) -> BrowserSignIn {
        let id = connection.id
        return BrowserSignIn(
            title: connection.title, server: KnownTargets.target(of: connection), kept: lock.withLock { tokens[id] },
            isKnown: { [allowed] in allowed.isAllowed("sign-in \($0)", for: id) },
            allow: { [allowed] in allowed.allow("sign-in \($0)", for: id) },
            keep: { [weak self] kept in self?.lock.withLock { self?.tokens[id] = kept } },
            asking: asking
        )
    }

    /// Connects, and tells the log how it went when it goes through an SSH server.
    private func logged<T>(_ connection: SavedConnection, _ config: ConnectionConfig, _ connect: (ConnectionConfig) async throws -> T) async throws -> T {
        guard let ssh = config.ssh, log.isOn else { return try await connect(config) }
        let auth = if case .privateKey(let path, _) = ssh.auth { "the key \(path)" } else { "a password" }
        log.write(connection.title, "SSH: connecting to \(ssh.user)@\(ssh.host):\(ssh.port) with \(auth), then to \(config.host):\(config.port.map(String.init) ?? "the usual port")")
        let start = Date()
        let opened = try await connect(config)
        log.write(connection.title, "SSH: connected after \(Int(Date().timeIntervalSince(start) * 1000)) ms")
        return opened
    }

    private func ask(_ kind: String, for connection: SavedConnection, title: String, message: String) async throws -> String {
        let key = "\(connection.id.uuidString).\(kind)"
        if let known = lock.withLock({ asked[key] }) { return known }
        guard let asking else { throw ConnectionFailure("This connection asks for its password every time.") }
        guard let answer = await asking.secret(title: title, message: message, offersToKeep: false) else {
            throw ConnectionFailure("Not connected: no password was given.", isCancelled: true)
        }
        lock.withLock { asked[key] = answer.text }
        return answer.text
    }

    /// A command that came with a connection file runs only after the user has seen it.
    private func checkCommand(_ command: String, _ what: String, of connection: SavedConnection) async throws {
        guard !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !allowed.isAllowed(command, for: connection.id) else { return }
        guard let asking, await asking.confirm(
            title: "Run \(what) on this Mac?",
            message: "\(connection.title) runs \(what) before it connects. It was not typed on this Mac. Run it only when you know what it does.",
            detail: command, button: "Run"
        ) else {
            throw ConnectionFailure("Not connected: \(what) of this connection was not allowed to run.", isCancelled: true)
        }
        allowed.allow(command, for: connection.id)
    }

    /// The saved passwords go only to the server they were saved for, or to one the user has said yes to.
    private func checkTarget(_ connection: SavedConnection) async throws {
        if let before = targets.changed(connection) {
            guard let asking, await asking.confirm(
                title: "Send the password to another server?",
                message: "\(connection.title) points to another server than when its password was saved on this Mac. Someone who shares this connection may have changed it. Go on only when you know the new server.",
                detail: "Before: \(before)\nNow:    \(KnownTargets.target(of: connection))", button: "Connect"
            ) else {
                throw ConnectionFailure("Not connected: \(connection.title) points to another server than before.", isCancelled: true)
            }
        }
        targets.remember(connection)
    }

    /// The parts of the SSH settings that need this Mac: ~/.ssh/config, the key's passphrase, the server's known key.
    private func finishSSH(_ config: inout ConnectionConfig, of connection: SavedConnection) async throws {
        guard var ssh = config.ssh else { return }
        if case .privateKey(let path, _) = ssh.auth {
            var key = path
            if key.isEmpty {
                let entry = try await SSHConfigEntry.read(host: ssh.host)
                ssh.host = entry.host.isEmpty ? ssh.host : entry.host
                if connection.ssh.port.trimmingCharacters(in: .whitespaces).isEmpty { ssh.port = entry.port }
                if ssh.user.isEmpty { ssh.user = entry.user }
                guard let found = entry.keys.first(where: { FileManager.default.isReadableFile(atPath: $0) }) else {
                    throw ConnectionFailure("No SSH key is chosen, and ~/.ssh/config names none for \(connection.ssh.host) that exists.")
                }
                key = found
            }
            var passphrase = ((try? secrets.secret(.sshKeyPassphrase, for: connection.id)) ?? nil).flatMap { $0.isEmpty ? nil : $0 }
            if passphrase == nil, sshKeyNeedsPassphrase(path: key) {
                let slot = "\(connection.id.uuidString).passphrase"
                if let known = lock.withLock({ asked[slot] }) {
                    passphrase = known
                } else {
                    guard let asking else { throw ConnectionFailure("The SSH key \(key) needs its passphrase.") }
                    guard let answer = await asking.secret(title: "Passphrase of the SSH key", message: "\(key) is protected with a passphrase.", offersToKeep: true) else {
                        throw ConnectionFailure("Not connected: the SSH key needs its passphrase.", isCancelled: true)
                    }
                    passphrase = answer.text
                    lock.withLock { asked[slot] = answer.text }
                    if answer.keep { try secrets.setSecret(answer.text, .sshKeyPassphrase, for: connection.id) }
                }
            }
            ssh.auth = .privateKey(path: key, passphrase: passphrase)
        } else if connection.ssh.passwordMode == .askEveryTime, case .password(let typed) = ssh.auth, typed.isEmpty {
            ssh.auth = .password(password: try await ask("ssh", for: connection, title: "SSH password for \(connection.title)", message: "\(ssh.user) at \(ssh.host)"))
        }
        if let known = knownHosts.fingerprint(host: ssh.host, port: ssh.port) {
            ssh.hostKeyFingerprint = known
        } else {
            let shown = try await sshHostKey(host: ssh.host, port: ssh.port)
            knownHosts.remember(shown, host: ssh.host, port: ssh.port)
            log.write(connection.title, "SSH: \(ssh.host):\(ssh.port) is new. Its key \(shown) is remembered.")
            ssh.hostKeyFingerprint = shown
        }
        config.ssh = ssh
    }

    /// After a failed SSH connection: the server's new key, when it has changed and the user accepts it.
    private func acceptedNewHostKey(_ config: ConnectionConfig, of connection: SavedConnection) async throws -> String? {
        guard let ssh = config.ssh, let known = ssh.hostKeyFingerprint, let asking else { return nil }
        let shown = try await sshHostKey(host: ssh.host, port: ssh.port)
        guard shown != known else { return nil }
        log.write(connection.title, "SSH: \(ssh.host):\(ssh.port) shows the key \(shown) instead of \(known)")
        guard await asking.confirm(
            title: "The key of the SSH server has changed",
            message: "\(ssh.host) shows another key than before. The server may have been set up again, or someone may be listening in between. Go on only when you know why it changed.",
            detail: "Before: \(known)\nNow:    \(shown)", button: "Accept New Key"
        ) else {
            throw ConnectionFailure("Not connected: the SSH server at \(ssh.host) shows another key than before.", isCancelled: true)
        }
        knownHosts.remember(shown, host: ssh.host, port: ssh.port)
        return shown
    }

    // MARK: Bootstrap commands

    static func runBootstrapScript(_ connection: SavedConnection, log: SetupLog = .shared) async throws {
        let script = connection.bootstrapScript
        guard connection.driver.supportsBootstrap, !script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        do {
            log.write(connection.title, "Bash script: started (\(script.split(whereSeparator: \.isNewline).count) lines)")
            let start = Date()
            let result = try await LocalCommand.run("/bin/bash", ["-c", script], timeout: 60)
            let printed = [("output", result.output), ("errors", result.errors)].filter { !$1.isEmpty }.map { "\n\($0): \($1)" }.joined()
            log.write(connection.title, "Bash script: status \(result.status) after \(Int(Date().timeIntervalSince(start) * 1000)) ms\(printed)")
            guard result.status == 0 else {
                throw ConnectionFailure("it ended with status \(result.status). \(result.errors.prefix(300))")
            }
        } catch {
            log.write(connection.title, "Bash script: failed: \(error.localizedDescription)")
            throw ConnectionFailure("Not connected. The bash script of this connection failed: \(error.localizedDescription)")
        }
    }

    /// The statements may set a role or a limit that the user counts on, so a failure closes the connection.
    private static func runBootstrapSQL(_ connection: SavedConnection, on link: SqlConnection) async throws {
        let sql = connection.bootstrapSQL
        guard !sql.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let run = await link.runQuery(sql: sql, maxRows: 1)
        if let failure = run.failure {
            await link.disconnect()
            throw ConnectionFailure("Not connected. A bootstrap SQL statement of this connection failed: \(failure.message)")
        }
    }

    // MARK: What the dump tools need

    /// The password the connection signs in with, read the way the connection says.
    public func password(for connection: SavedConnection) async throws -> String {
        switch connection.passwordMode {
        case .noPassword: return ""
        case .commandLine:
            try await checkCommand(connection.passwordCommand, "a command", of: connection)
            return try await Self.runPasswordCommand(connection.passwordCommand)
        case .askEveryTime where !connection.driver.passwordModes.isEmpty:
            return try await ask("password", for: connection, title: "Password for \(connection.title)", message: "\(connection.driver.displayName) user: \(connection.user)")
        case .keychain, .askEveryTime:
            let saved = savedPassword(connection.id) ?? ""
            if !saved.isEmpty { try await checkTarget(connection) }
            return saved
        }
    }

    /// What a dump tool needs to reach the server; with SSH a tunnel is opened for it.
    public func access(to connection: SavedConnection) async throws -> DumpAccess {
        let password = try await password(for: connection)
        guard connection.ssh.isEnabled, connection.driver.supportsSSH else { return DumpAccess(connection: connection, password: password) }
        let sshPassword = savedSSHPassword(connection.id)
        do {
            // The password was read above, also when a command gives it.
            var plain = connection
            plain.passwordMode = .keychain
            var config = try await Self.config(for: plain, password: password, sshPassword: sshPassword ?? "", sshKeyPassphrase: nil)
            try await finishSSH(&config, of: connection)
            return DumpAccess(connection: connection, password: password, tunnel: try await openTunnel(config: config))
        } catch let error as CoreError {
            throw ConnectionFailure(error.text)
        }
    }

    /// The version of the server and the tables of one database.
    public func facts(of connection: SavedConnection, database: String) async throws -> DatabaseFacts {
        var there = connection
        there.database = database
        let backend = try await open(there)
        defer { Task { await backend.disconnect() } }
        var facts = DatabaseFacts(version: try await backend.serverVersion())
        guard let family = DumpFamily(connection.driver), let runner = backend.runner else { return facts }
        let outcome = await runner.run(sql: DatabaseFacts.query(family), maxRows: nil)
        if let failure = outcome.failure { throw ConnectionFailure(failure) }
        facts.tables = outcome.results.first?.rows.compactMap { row in
            guard row.count == 2 else { return nil }
            return DatabaseFacts.Table(schema: row[0].plain, name: row[1].plain)
        } ?? []
        if family == .postgres {
            let links = await runner.run(sql: DatabaseFacts.usesQuery, maxRows: nil)
            for row in links.results.first?.rows ?? [] where row.count == 4 {
                facts.uses.insert(.init(used: .init(schema: row[0].plain, name: row[1].plain), by: .init(schema: row[2].plain, name: row[3].plain)))
            }
        }
        return facts
    }

    /// The names of the server's databases, read over a connection of its own.
    public func databaseNames(of connection: SavedConnection) async throws -> [String] {
        let backend = try await open(connection)
        defer { Task { await backend.disconnect() } }
        guard let switcher = backend as? DatabaseSwitching else { return [] }
        return try await switcher.listDatabases().map(\.name)
    }

    public func createDatabase(named name: String, on connection: SavedConnection) async throws {
        let backend = try await open(connection)
        defer { Task { await backend.disconnect() } }
        guard let switcher = backend as? DatabaseSwitching else { return }
        try await switcher.createDatabase(named: name)
    }

    // MARK: Saved connection to core settings

    /// The core's settings for a saved connection. Pure apart from the password
    /// command, which is run when the connection asks for it.
    static func config(
        for connection: SavedConnection, password: String, sshPassword: String, sshKeyPassphrase: String?
    ) async throws -> ConnectionConfig {
        var password = password
        switch connection.passwordMode {
        case .noPassword:
            password = ""
        case .commandLine:
            password = try await runPasswordCommand(connection.passwordCommand)
        case .keychain, .askEveryTime:
            break
        }

        var config: ConnectionConfig
        if connection.driver == .mongodb, !connection.url.trimmingCharacters(in: .whitespaces).isEmpty {
            // MongoDB connections are kept as a URL, with the password stored apart.
            config = try parseConnectionUrl(url: ConnectionURL.insertPassword(password, into: connection.url))
            // "NO SSL" leaves it to the URL, so that the popup never takes away encryption the URL asks for.
            if connection.effectiveSSLMode != "NO SSL" { config.tls = tls(connection.effectiveSSLMode) }
        } else {
            config = defaultConnectionConfig(engine: engine(connection.driver))
            config.user = connection.user
            config.password = password.isEmpty ? nil : password
            config.database = connection.database
            if connection.driver == .sqlite {
                config.password = nil
                config.passphrase = password.isEmpty ? nil : password
                config.filePath = expand(connection.filePath)
                // Like the reference app: a path with no file yet makes a new database.
                config.createFile = true
            } else if connection.usesSocket {
                config.socketPath = expand(connection.host)
            } else if connection.driver == .postgres, connection.host.trimmingCharacters(in: .whitespaces).hasPrefix("/") {
                // "Host/Socket": a path is the folder of the server's socket, as in psql.
                config.socketPath = expand(connection.host)
                config.port = connection.effectivePort.flatMap(UInt16.init(exactly:))
            } else {
                config.host = connection.host.trimmingCharacters(in: .whitespaces)
                guard let port = connection.effectivePort.flatMap(UInt16.init(exactly:)) else {
                    throw ConnectionFailure("Port must be a number from 1 to 65535.")
                }
                config.port = port
                if connection.usesSentinel {
                    config.sentinel = true
                    // A Sentinel has a usual port of its own.
                    if connection.port.trimmingCharacters(in: .whitespaces).isEmpty { config.port = nil }
                }
            }
            config.tls = tls(connection.effectiveSSLMode)
        }
        func file(_ path: String) -> String? { path.trimmingCharacters(in: .whitespaces).isEmpty ? nil : expand(path) }
        config.tlsCaPath = file(connection.sslCAPath) ?? config.tlsCaPath
        config.tlsCertPath = file(connection.sslCertPath) ?? config.tlsCertPath
        config.tlsKeyPath = file(connection.sslKeyPath) ?? config.tlsKeyPath
        config.tlsDirect = connection.driver == .postgres && connection.sslNegotiation == "DIRECT"
        config.disableChannelBinding = connection.options.contains(SavedConnection.Option.disableChannelBinding)
        config.systemSchemas = connection.options.contains(SavedConnection.Option.loadSystemSchemas)
        config.cleartextPassword = connection.options.contains(SavedConnection.Option.cleartextPlugin)
        if connection.driver == .mysql || connection.driver == .mariadb {
            let name = connection.sniName.trimmingCharacters(in: .whitespaces)
            config.tlsServerName = name.isEmpty ? nil : name
            config.oldServer = connection.driver.dialects.firstIndex(of: connection.dialect) == 1
        }
        config.localInfile = connection.options.contains(SavedConnection.Option.loadDataLocalInfile)

        if connection.driver.supportsSSH, connection.ssh.isEnabled {
            guard let port = UInt16(exactly: connection.ssh.effectivePort) else {
                throw ConnectionFailure("SSH port must be a number from 1 to 65535.")
            }
            let auth: SshAuth = connection.ssh.usesKey
                ? .privateKey(path: file(connection.ssh.keyPath) ?? "", passphrase: sshKeyPassphrase.flatMap { $0.isEmpty ? nil : $0 })
                : .password(password: sshPassword)
            config.ssh = SshTunnel(
                host: connection.ssh.host.trimmingCharacters(in: .whitespaces), port: port,
                user: connection.ssh.user, auth: auth, hostKeyFingerprint: nil
            )
        }
        return config
    }

    static func engine(_ driver: Driver) -> Engine {
        switch driver {
        case .postgres: .postgres
        case .mysql: .mysql
        case .mariadb: .mariadb
        case .sqlite: .sqlite
        case .redis: .redis
        case .valkey: .valkey
        case .mongodb: .mongodb
        }
    }

    /// The form's "SSL mode" names, of every driver, as the core's five levels.
    static func tls(_ mode: String) -> TlsMode {
        switch mode {
        case "DISABLED", "SSL_OFF", "NO SSL": .disabled
        case "PREFERRED", "ALLOW", "": .preferred
        case "REQUIRED", "ENFORCE", "SSL_VERIFY_NONE", "USE SSL (Allow Invalid Certificates)": .required
        case "VERIFY-CA": .verifyCa
        case "VERIFY-FULL", "VERIFY-IDENTITY", "VERIFY-SERVER-CERT", "SSL_VERIFY_PEER", "USE SSL": .verifyFull
        default: .preferred
        }
    }

    private static func expand(_ path: String) -> String {
        NSString(string: path.trimmingCharacters(in: .whitespaces)).expandingTildeInPath
    }

    /// Runs the connection's own "password from a command" and returns what it prints.
    private static func runPasswordCommand(_ command: String) async throws -> String {
        let command = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !command.isEmpty else { throw ConnectionFailure("The password command is empty.") }
        return try await Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-c", command]
            let output = Pipe()
            process.standardOutput = output
            process.standardError = Pipe()
            do {
                try process.run()
            } catch {
                throw ConnectionFailure("The password command could not be started: \(error.localizedDescription)")
            }
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                throw ConnectionFailure("The password command ended with status \(process.terminationStatus).")
            }
            return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)
        }.value
    }
}

/// A failure to connect, with a message ready to show.
public struct ConnectionFailure: LocalizedError, Equatable {
    public let message: String
    /// The user pressed Cancel at a question: nothing to tell them about.
    public let isCancelled: Bool

    public init(_ message: String, isCancelled: Bool = false) {
        self.message = message
        self.isCancelled = isCancelled
    }

    public var errorDescription: String? { message }
}

extension CoreError {
    /// The message of the error, without the name of its kind.
    var text: String {
        switch self {
        case .AuthFailed(let message), .Unreachable(let message), .UnknownDatabase(let message),
             .Tls(let message), .Ssh(let message), .InvalidInput(let message), .NotSupported(let message),
             .Cancelled(let message), .Database(let message), .Internal(let message):
            message
        }
    }
}

// MARK: The three kinds of open connection, as the workspace sees them

private func failure(_ error: Error) -> Error {
    (error as? CoreError).map { ConnectionFailure($0.text) } ?? error
}

private func translating<T>(_ work: () async throws -> T) async throws -> T {
    do {
        return try await work()
    } catch {
        throw failure(error)
    }
}

extension ColumnSpec {
    init(_ column: StructureColumn) {
        self.init(
            name: column.name, dataType: column.dataType, nullable: column.isNullable, defaultValue: column.defaultValue,
            comment: column.comment, isAutoIncrement: column.isAutoIncrement, extra: column.extra
        )
    }
}

extension IndexSpec {
    init(_ index: StructureIndex) {
        self.init(name: index.name, columns: index.columns, isUnique: index.isUnique)
    }
}

extension ForeignKeyInfo {
    init(_ key: StructureForeignKey) {
        self.init(
            name: key.name, columns: key.columns, referencedSchema: key.referencedSchema, referencedTable: key.referencedTable,
            referencedColumns: key.referencedColumns, onUpdate: key.onUpdate, onDelete: key.onDelete
        )
    }
}

extension CheckInfo {
    init(_ check: StructureCheck) {
        self.init(name: check.name, expression: check.expression, options: check.options)
    }
}

extension StructureChange {
    init(_ edit: StructureEdit) {
        switch edit {
        case .addColumn(let column): self = .addColumn(column: ColumnSpec(column))
        case .changeColumn(let from, let to): self = .changeColumn(from: ColumnSpec(from), to: ColumnSpec(to))
        case .dropColumn(let name): self = .dropColumn(name: name)
        case .moveColumn(let column, let after): self = .moveColumn(column: ColumnSpec(column), after: after)
        case .addIndex(let index): self = .addIndex(index: IndexSpec(index))
        case .changeIndex(let from, let to): self = .changeIndex(from: IndexSpec(from), to: IndexSpec(to))
        case .dropIndex(let name): self = .dropIndex(name: name)
        case .renameTable(let name): self = .renameTable(name: name)
        case .addForeignKey(let key): self = .addForeignKey(key: ForeignKeyInfo(key))
        case .dropForeignKey(let name): self = .dropForeignKey(name: name)
        case .addCheck(let check): self = .addCheck(check: CheckInfo(check))
        case .changeCheck(let from, let to): self = .changeCheck(from: CheckInfo(from), to: CheckInfo(to))
        case .dropCheck(let name): self = .dropCheck(name: name)
        case .createSequence(let name): self = .createSequence(name: name)
        case .changePrimaryKey(let oldName, let columns): self = .changePrimaryKey(oldName: oldName, columns: columns)
        case .createTable(let columns, let indexes, let foreignKeys, let checks):
            self = .createTable(
                columns: columns.map(ColumnSpec.init), primaryKey: columns.filter(\.isPrimaryKey).map(\.name),
                indexes: indexes.map(IndexSpec.init), foreignKeys: foreignKeys.map(ForeignKeyInfo.init),
                checks: checks.map(CheckInfo.init)
            )
        }
    }
}

extension ItemOperation {
    init(_ request: ItemOperationRequest) {
        let change: ItemChange
        switch request.action {
        case .delete(let cascade, let ignoreForeignKeys):
            let type: ItemType = switch request.item.group {
            case "Views": .view
            case "Materialized Views": .materializedView
            case "Functions": .function
            case "Procedures": .procedure
            case "Sequences": .sequence
            case "Types": .type
            default: .table
            }
            change = .drop(itemType: type, cascade: cascade, ignoreForeignKeys: ignoreForeignKeys)
        case .truncate(let cascade, let restartIdentity):
            change = .truncate(cascade: cascade, restartIdentity: restartIdentity)
        case .clone(let name, let withRows):
            change = .clone(name: name, withRows: withRows)
        case .resetCounter(let column, let next):
            change = .resetAutoIncrement(column: column, next: next)
        }
        self.init(item: TableRef(schema: request.item.schema, name: request.item.name), arguments: request.item.arguments, change: change)
    }
}

extension SQLBackend: EncodingViewing {
    func viewUsing(encoding: String?) async throws { try await translating { try await link.viewUsingEncoding(encoding: encoding) } }
}

extension SQLBackend: DefinitionReading {
    private func objectKind(_ item: SidebarItem) -> ObjectKind {
        switch item.group {
        case "Functions": .function
        case "Procedures": .procedure
        case "Views": .view
        case "Materialized Views": .materializedView
        case "Sequences": .sequence
        case "Types": .type
        default: .table
        }
    }

    func hasDefinition(_ item: SidebarItem) -> Bool {
        switch item.kind {
        case .function: link.engine() != .sqlite
        case .view: true
        case .table, .sequence, .type: true
        case .key, .database: false
        }
    }

    func definition(of item: SidebarItem) async throws -> String {
        let kind = objectKind(item)
        return try await translating { try await link.objectDefinition(object: TableRef(schema: item.schema, name: item.name), kind: kind) }
    }

    func previewDefinition(of item: SidebarItem, text: String, isNew: Bool) throws -> [String] {
        do {
            return try link.previewDefinition(object: TableRef(schema: item.schema, name: item.name), kind: objectKind(item), text: text, isNew: isNew)
        } catch {
            throw failure(error)
        }
    }

    func saveDefinition(of item: SidebarItem, text: String, isNew: Bool) async throws {
        let kind = objectKind(item)
        try await translating {
            try await link.saveDefinition(object: TableRef(schema: item.schema, name: item.name), kind: kind, text: text, isNew: isNew)
        }
    }

    var newItemGroups: [String] {
        switch link.engine() {
        case .postgres: ["Views", "Materialized Views", "Functions", "Procedures"]
        case .sqlite: ["Views"]
        default: ["Views", "Functions", "Procedures"]
        }
    }

    func newItemTemplate(_ group: String) -> String? {
        guard newItemGroups.contains(group) else { return nil }
        let postgres = link.engine() == .postgres
        switch group {
        case "Views":
            return "CREATE VIEW new_view AS\nSELECT\n  *\nFROM\n  table_name;"
        case "Materialized Views":
            return "CREATE MATERIALIZED VIEW new_materialized_view AS\nSELECT\n  *\nFROM\n  table_name;"
        case "Functions":
            return postgres
                ? "CREATE FUNCTION new_function(a integer, b integer)\nRETURNS integer\nLANGUAGE sql\nAS $$\n  SELECT a + b;\n$$;"
                : "CREATE FUNCTION new_function(a INT, b INT)\nRETURNS INT\nDETERMINISTIC\nRETURN a + b;"
        case "Procedures":
            return postgres
                ? "CREATE PROCEDURE new_procedure()\nLANGUAGE sql\nAS $$\n  SELECT 1;\n$$;"
                : "CREATE PROCEDURE new_procedure()\nBEGIN\n  SELECT 1;\nEND;"
        default:
            return nil
        }
    }
}

extension SQLBackend: ObjectEditing {
    var objectGroups: [String] { link.engine() == .postgres ? ["Sequences", "Types"] : [] }

    func loadObject(_ item: SidebarItem) async throws -> ObjectFields {
        let place = TableRef(schema: item.schema, name: item.name)
        if item.kind == .sequence {
            let info = try await translating { try await link.sequence(item: place) }
            var fields = SequenceFields()
            fields.name = info.name
            fields.owner = info.owner
            fields.comment = info.comment ?? ""
            fields.dataType = info.dataType
            fields.current = info.current.map(String.init) ?? ""
            fields.minimum = String(info.min)
            fields.maximum = String(info.max)
            fields.start = String(info.start)
            fields.increment = String(info.increment)
            fields.cache = String(info.cache)
            fields.cycles = info.cycles
            fields.usedBy = info.usedBy
            return .sequence(fields)
        }
        let info = try await translating { try await link.userType(item: place) }
        var fields = TypeFields()
        fields.name = info.name
        fields.kind = switch info.kind {
        case .enumeration: .enumeration
        case .composite: .composite
        case .domain: .domain
        case .range: .range
        }
        fields.owner = info.owner
        fields.comment = info.comment ?? ""
        fields.base = info.base ?? ""
        fields.defaultValue = info.defaultValue ?? ""
        fields.notNull = info.notNull
        fields.entries = info.entries.map { TypeFields.Entry(name: $0.name, detail: $0.detail, original: $0.original) }
        return .type(fields)
    }

    private func info(_ fields: SequenceFields) throws -> SequenceInfo {
        func number(_ text: String, _ label: String) throws -> Int64 {
            guard let value = Int64(text.trimmingCharacters(in: .whitespaces)) else { throw ConnectionFailure("\(label) has to be a whole number.") }
            return value
        }
        let current = fields.current.trimmingCharacters(in: .whitespaces)
        return SequenceInfo(
            name: fields.name, owner: fields.owner, comment: fields.comment.isEmpty ? nil : fields.comment, dataType: fields.dataType,
            current: current.isEmpty ? nil : try number(current, "The current value"), min: try number(fields.minimum, "The minimum"),
            max: try number(fields.maximum, "The maximum"), start: try number(fields.start, "The start"),
            increment: try number(fields.increment, "The increment"), cache: try number(fields.cache, "The cache size"),
            cycles: fields.cycles, usedBy: fields.usedBy
        )
    }

    private func info(_ fields: TypeFields) -> TypeInfo {
        let kind: TypeKind = switch fields.kind {
        case .enumeration: .enumeration
        case .composite: .composite
        case .domain: .domain
        case .range: .range
        }
        return TypeInfo(
            name: fields.name, kind: kind, owner: fields.owner, comment: fields.comment.isEmpty ? nil : fields.comment,
            entries: fields.entries.map { TypeEntry(name: $0.name, detail: $0.detail, original: $0.original) },
            base: fields.base.isEmpty ? nil : fields.base, defaultValue: fields.defaultValue.isEmpty ? nil : fields.defaultValue, notNull: fields.notNull
        )
    }

    func previewObject(schema: String?, from: ObjectFields?, to: ObjectFields) throws -> [String] {
        do {
            switch to {
            case .sequence(let fields):
                var old: SequenceInfo?
                if case .sequence(let before)? = from { old = try info(before) }
                return try link.previewSequence(schema: schema, from: old, to: try info(fields))
            case .type(let fields):
                var old: TypeInfo?
                if case .type(let before)? = from { old = info(before) }
                return try link.previewType(schema: schema, from: old, to: info(fields))
            }
        } catch let error as ConnectionFailure {
            throw error
        } catch {
            throw failure(error)
        }
    }

    func saveObject(schema: String?, from: ObjectFields?, to: ObjectFields) async throws {
        switch to {
        case .sequence(let fields):
            var old: SequenceInfo?
            if case .sequence(let before)? = from { old = try info(before) }
            let (sent, new) = (old, try info(fields))
            try await translating { try await link.saveSequence(schema: schema, from: sent, to: new) }
        case .type(let fields):
            var old: TypeInfo?
            if case .type(let before)? = from { old = info(before) }
            let (sent, new) = (old, info(fields))
            try await translating { try await link.saveType(schema: schema, from: sent, to: new) }
        }
    }
}

extension SQLBackend: DatabaseSwitching {
    private var usesBackticks: Bool { link.engine() == .mysql || link.engine() == .mariadb }

    private func quoted(_ name: String) -> String {
        usesBackticks ? "`" + name.replacingOccurrences(of: "`", with: "``") + "`" : "\"" + name.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    func listDatabases() async throws -> [DatabaseEntry] {
        try await translating { try await link.listDatabases() }.map { DatabaseEntry(name: $0.name, isCurrent: $0.isCurrent) }
    }

    /// A SQLite file is one database.
    var managesDatabases: Bool { link.engine() != .sqlite }

    func runAlone(_ sql: String) async throws {
        let run = await link.runQuery(sql: sql, maxRows: 1)
        if let failure = run.failure { throw ConnectionFailure(failure.message) }
    }

    func createDatabase(named name: String) async throws {
        try await runAlone("CREATE DATABASE \(quoted(name))")
    }

    /// The rows of a small question, as text; a NULL is an empty text.
    private func texts(_ sql: String) async throws -> [[String]] {
        let run = await link.runQuery(sql: sql, maxRows: nil)
        if let failure = run.failure { throw ConnectionFailure(failure.message) }
        return (run.results.last?.rows ?? []).map { $0.map { $0 == .null ? "" : GridValue($0).copyText } }
    }

    private func literal(_ text: String) -> String {
        let text = usesBackticks ? text.replacingOccurrences(of: "\\", with: "\\\\") : text
        return "'" + text.replacingOccurrences(of: "'", with: "''") + "'"
    }

    var newDatabaseNote: String { "What is left at \"Default\" is chosen by the server." }

    func newDatabaseChoices() async throws -> NewDatabaseChoices? {
        if usesBackticks {
            let sets = try await texts("SHOW CHARACTER SET").compactMap(\.first).sorted()
            var collations: [String: [String]] = [:]
            for row in try await texts("SHOW COLLATION") where row.count > 1 { collations[row[1], default: []].append(row[0]) }
            // Without an encoding, a collation brings its own.
            return NewDatabaseChoices(
                encodings: sets.map { .init(name: $0, collations: (collations[$0] ?? []).sorted()) },
                collations: collations.filter { !$0.key.isEmpty }.values.flatMap { $0 }.sorted()
            )
        }
        guard link.engine() == .postgres else { return nil }
        // Encodings a database can be stored in; the numbers above 34 are for clients only.
        let names = try await texts("SELECT pg_encoding_to_char(n) FROM generate_series(0, 34) AS n WHERE pg_encoding_to_char(n) <> '' ORDER BY n = 6 DESC, 1").compactMap(\.first)
        let known = try await texts(
            "SELECT DISTINCT collcollate, CASE WHEN collencoding < 0 THEN '' ELSE pg_encoding_to_char(collencoding) END"
                + " FROM pg_collation WHERE collprovider = 'c' AND collcollate <> '' ORDER BY 1"
        )
        func collations(_ encoding: String?) -> [String] {
            var seen = Set<String>()
            return known.filter { $0.count > 1 && (encoding == nil || $0[1].isEmpty || $0[1] == encoding) }.map { $0[0] }.filter { seen.insert($0).inserted }
        }
        return NewDatabaseChoices(encodings: names.map { .init(name: $0, collations: collations($0)) }, collations: collations(nil))
    }

    func createStatement(_ name: String, encoding: String?, collation: String?) -> String {
        var sql = "CREATE DATABASE \(quoted(name))"
        if usesBackticks {
            if let encoding { sql += " CHARACTER SET \(encoding)" }
            if let collation { sql += " COLLATE \(collation)" }
        } else if encoding != nil || collation != nil {
            // Only the empty template can be copied into another encoding or collation.
            sql += " TEMPLATE template0"
            if let encoding { sql += " ENCODING \(literal(encoding))" }
            if let collation { sql += " LC_COLLATE \(literal(collation)) LC_CTYPE \(literal(collation))" }
        }
        return sql
    }

    func createDatabase(named name: String, encoding: String?, collation: String?) async throws {
        try await runAlone(createStatement(name, encoding: encoding, collation: collation))
    }

    var renamesDatabases: Bool { managesDatabases }

    /// MySQL has no statement for it: a new database is made, the tables move over, and the old, empty one goes.
    /// Views, triggers, functions and events cannot move that way, so a database with any of them is left alone.
    func renameStatements(_ name: String, to new: String) async throws -> [String] {
        guard usesBackticks else { return ["ALTER DATABASE \(quoted(name)) RENAME TO \(quoted(new))"] }
        let schema = literal(name)
        let fixed = try await texts("""
            SELECT 'views', COUNT(*) FROM information_schema.VIEWS WHERE TABLE_SCHEMA = \(schema)
            UNION ALL SELECT 'triggers', COUNT(*) FROM information_schema.TRIGGERS WHERE TRIGGER_SCHEMA = \(schema)
            UNION ALL SELECT 'functions and procedures', COUNT(*) FROM information_schema.ROUTINES WHERE ROUTINE_SCHEMA = \(schema)
            UNION ALL SELECT 'events', COUNT(*) FROM information_schema.EVENTS WHERE EVENT_SCHEMA = \(schema)
            """).filter { $0.count > 1 && $0[1] != "0" }
        if !fixed.isEmpty {
            throw ConnectionFailure("\(usesMariaDB ? "MariaDB" : "MySQL") cannot rename a database. TableGlass moves its tables to a new one instead, but this one also has \(fixed.map { "\($0[0]) (\($0[1]))" }.joined(separator: ", ")), which cannot be moved. Nothing was changed.")
        }
        let look = try await texts("SELECT DEFAULT_CHARACTER_SET_NAME, DEFAULT_COLLATION_NAME FROM information_schema.SCHEMATA WHERE SCHEMA_NAME = \(schema)").first
        let tables = try await texts("SELECT TABLE_NAME FROM information_schema.TABLES WHERE TABLE_SCHEMA = \(schema) ORDER BY TABLE_NAME").compactMap(\.first)
        var statements = [createStatement(new, encoding: look?.first, collation: look?.last)]
        if !tables.isEmpty {
            statements.append("RENAME TABLE " + tables.map { "\(quoted(name)).\(quoted($0)) TO \(quoted(new)).\(quoted($0))" }.joined(separator: ", "))
        }
        return statements + ["DROP DATABASE \(quoted(name))"]
    }

    private var usesMariaDB: Bool { link.engine() == .mariadb }

    func renameDatabase(_ name: String, to new: String) async throws {
        var statements = try await renameStatements(name, to: new)
        guard usesBackticks else { return try await runAlone(statements[0]) }
        let drop = statements.removeLast()
        try await runAlone(statements.removeFirst())
        do {
            for sql in statements { try await runAlone(sql) }
        } catch {
            // The tables move all together or not at all, so the new database is empty here.
            try? await runAlone("DROP DATABASE \(quoted(new))")
            throw error
        }
        // Someone may have added a table in the meantime: then the old database stays.
        let left = try await texts("SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = \(literal(name))").first?.first
        guard left == "0" else {
            throw ConnectionFailure("The tables are in \"\(new)\" now, but \"\(name)\" got new ones meanwhile and was kept.")
        }
        try await runAlone(drop)
    }

    func dropDatabase(named name: String) async throws {
        try await runAlone("DROP DATABASE \(quoted(name))")
    }
}

extension DocumentBackend: DatabaseSwitching {
    func listDatabases() async throws -> [DatabaseEntry] {
        try await translating { try await link.listDatabases() }.map { DatabaseEntry(name: $0.name, isCurrent: $0.name == database) }
    }

    var managesDatabases: Bool { true }

    /// MongoDB keeps a database once it has a collection, so the first one is made with it.
    static let firstCollection = "default"
    var newDatabaseNote: String { "MongoDB keeps a database once it has a collection, so an empty collection \"\(Self.firstCollection)\" is made in it." }

    func databaseStatement(creating: Bool, _ name: String) -> String {
        "db.getSiblingDB(\(JSONValue.string(name).text))." + (creating ? "createCollection(\"\(Self.firstCollection)\")" : "dropDatabase()")
    }

    func createDatabase(named name: String) async throws {
        if name.count > 63 || name.contains(where: { "/\\. \"$*<>:|?".contains($0) }) {
            throw ConnectionFailure("\"\(name)\" cannot be the name of a database: at most 63 characters, without spaces, dots and / \\ \" $ * < > : | ?")
        }
        guard !(try await listDatabases().contains { $0.name.lowercased() == name.lowercased() }) else { throw ConnectionFailure("There is already a database \"\(name)\".") }
        _ = try await CoreMongo(link: link, databaseName: name, log: log).command(JSONValue.object(["create": .string(Self.firstCollection)]).text, admin: false)
    }

    func dropDatabase(named name: String) async throws {
        guard !["admin", "config", "local"].contains(name) else { throw ConnectionFailure("\"\(name)\" belongs to the server itself and is not dropped here.") }
        _ = try await CoreMongo(link: link, databaseName: name, log: log).command(JSONValue.object(["dropDatabase": .number("1")]).text, admin: false)
    }
}

extension DocumentBackend: StructureEditing {
    func definition(table: String, schema: String?) async throws -> TableDefinition { try await structure.definition(table: table, schema: schema) }
    func previewStructure(table: String, schema: String?, edits: [StructureEdit]) throws -> [String] {
        try structure.previewStructure(table: table, schema: schema, edits: edits)
    }
    func applyStructure(table: String, schema: String?, edits: [StructureEdit]) async throws {
        try await structure.applyStructure(table: table, schema: schema, edits: edits)
    }
    var dataTypes: [String] { structure.dataTypes }
    var hasColumnComments: Bool { false }
    var changesForeignKeys: Bool { false }
    var changesChecks: Bool { false }
    var defaultChoices: [String] { [] }
    var columnsAreFields: Bool { true }
    // With no database chosen there is no place for a collection.
    var canCreateTables: Bool { !database.isEmpty }
}

extension DocumentBackend: ItemManaging {
    func previewItemOperations(_ operations: [ItemOperationRequest]) throws -> [String] { try structure.previewItemOperations(operations) }
    func applyItemOperations(_ operations: [ItemOperationRequest]) async throws { try await structure.applyItemOperations(operations) }
    var itemOptions: ItemOptions { ItemOptions() }
    func quotedName(of item: SidebarItem) -> String { structure.quotedName(of: item) }
    func selectStatement(for item: SidebarItem) -> String { structure.selectStatement(for: item) }
}

extension SQLBackend: SchemaListing {
    var hasSchemas: Bool { link.engine() == .postgres }

    func listSchemas(includingSystem: Bool) async throws -> [SchemaEntry] {
        // The temporary schemas of sessions are never of use here.
        let filter = includingSystem ? "nspname !~ '^pg_(temp|toast)'" : "nspname !~ '^pg_' AND nspname <> 'information_schema'"
        return try await rows("SELECT nspname, (nspname = current_schema())::text FROM pg_namespace WHERE \(filter) ORDER BY nspname")
            .map { SchemaEntry(name: $0[0], isDefault: $0[1] == "true") }
    }

    func useSchema(_ name: String?) async throws {
        guard let name else { return try await runAlone("RESET search_path") }
        // The connection's own schemas stay behind it, so that names found there before are still found.
        let usual = try await rows("SELECT reset_val FROM pg_settings WHERE name = 'search_path'").first?.first ?? ""
        try await runAlone("SET search_path TO \(quoted(name))" + (usual.isEmpty ? "" : ", " + usual))
    }

    func createSchemaStatement(_ name: String) -> String { "CREATE SCHEMA \(quoted(name));" }

    func createSchema(named name: String) async throws {
        try await runAlone("CREATE SCHEMA \(quoted(name))")
    }

    func loadItems(inSchema name: String) async throws -> [SidebarSection] { try await loadItems(schema: name) }
}

extension SQLBackend: ProcessListing {
    private var isMySQL: Bool { link.engine() == .mysql || link.engine() == .mariadb }

    /// A SQLite file has no other sessions.
    var hasProcessList: Bool { link.engine() != .sqlite }

    func listProcesses() async throws -> ProcessTable {
        // The session that asks is left out: stopping it would close this window's connection.
        let sql = isMySQL
            ? "SELECT ID AS id, USER AS user, HOST AS host, DB AS db, COMMAND AS command, TIME AS time, STATE AS state, INFO AS info FROM information_schema.PROCESSLIST WHERE ID <> CONNECTION_ID() ORDER BY ID"
            : "SELECT pid, usename AS \"user\", datname AS database, COALESCE(host(client_addr), 'local') AS client, state, COALESCE(EXTRACT(EPOCH FROM (now() - query_start))::bigint, 0) AS seconds, query FROM pg_stat_activity WHERE pid <> pg_backend_pid() AND backend_type = 'client backend' ORDER BY pid"
        let outcome = await run(sql: sql, maxRows: 5000)
        if let failure = outcome.failure { throw ConnectionFailure(failure) }
        guard let result = outcome.results.first else { return ProcessTable(columns: [], rows: []) }
        return ProcessTable(
            columns: result.columns.map(\.name),
            rows: result.rows.map { row in row.map { $0 == .null ? "" : $0.copyText } },
            idColumn: 0, databaseColumn: isMySQL ? 3 : 2
        )
    }

    func killStatement(for id: String) -> String {
        // Only digits reach the statement.
        let number = id.filter(\.isNumber)
        return isMySQL ? "KILL \(number)" : "SELECT pg_terminate_backend(\(number))"
    }

    func killProcess(id: String) async throws {
        guard !id.isEmpty, id.allSatisfy(\.isNumber) else { throw ConnectionFailure("\"\(id)\" is not the number of a session.") }
        try await runAlone(killStatement(for: id))
    }
}

extension SQLBackend: InsertRuling {
    func insertRules(table: String, schema: String?) async throws -> InsertRules {
        if link.engine() == .postgres {
            let place = quotedName(of: SidebarItem(name: table, kind: .table, group: "Tables", schema: schema)).replacingOccurrences(of: "'", with: "''")
            // Read through to_jsonb: servers before 12 have no computed columns, and before 10 no identity.
            let found = try await rows("SELECT attname, COALESCE(to_jsonb(a)->>'attgenerated', ''), COALESCE(to_jsonb(a)->>'attidentity', '') FROM pg_attribute a WHERE attrelid = '\(place)'::regclass AND attnum > 0 AND NOT attisdropped")
            return InsertRules(computed: Set(found.filter { $0.count > 2 && !$0[1].isEmpty }.map { $0[0] }), overridesIdentity: found.contains { $0.last == "a" })
        }
        if link.engine() == .sqlite {
            let place = [schema, table].compactMap { $0 }.map { "'" + $0.replacingOccurrences(of: "'", with: "''") + "'" }
            let found = try await rows("SELECT name, hidden FROM pragma_table_xinfo(\(place.reversed().joined(separator: ", ")))")
            return InsertRules(computed: Set(found.filter { $0.last == "2" || $0.last == "3" }.map { $0[0] }))
        }
        let columns = try await definition(table: table, schema: schema).columns
        return InsertRules(computed: Set(columns.filter { ($0.extra ?? "").uppercased().contains(" GENERATED") }.map(\.name)))
    }
}

extension SQLBackend: UserManaging {
    var userDialect: UserDialect? {
        switch link.engine() {
        case .postgres: .postgres
        case .mysql: .mysql
        case .mariadb: .mariadb
        default: nil
        }
    }

    private func rows(_ sql: String) async throws -> [[String]] {
        let outcome = await run(sql: sql, maxRows: 100_000)
        if let failure = outcome.failure { throw ConnectionFailure(failure) }
        return (outcome.results.first?.rows ?? []).map { row in row.map { $0 == .null ? "" : $0.copyText } }
    }

    func loadUserDirectory() async throws -> UserDirectory {
        guard let dialect = userDialect else { return UserDirectory() }
        return dialect == .postgres ? try await postgresUsers() : try await mysqlUsers(dialect)
    }

    private func postgresUsers() async throws -> UserDirectory {
        let attributes = UserSQL.globalGroups(.postgres).flatMap(\.privileges).map(\.sql)
        let columns = ["rolcanlogin", "rolcreatedb", "rolcreaterole", "rolsuper", "rolreplication", "rolbypassrls"]
        var users: [ServerUser] = []
        // The roles the server keeps for itself (pg_...) are not shown.
        for row in try await rows("SELECT rolname, \(columns.map { "\($0)::int" }.joined(separator: ", ")) FROM pg_roles WHERE rolname !~ '^pg_' ORDER BY rolname") {
            var global: Set<String> = []
            for (index, attribute) in attributes.enumerated() where index + 1 < row.count && row[index + 1] == "1" { global.insert(attribute) }
            users.append(ServerUser(name: row[0], global: global))
        }
        let outside = "table_schema NOT IN ('pg_catalog', 'information_schema')"
        let known = Set(UserSQL.scopedPrivileges(.postgres).map(\.sql))
        for row in try await rows("SELECT grantee, table_schema || '.' || table_name, privilege_type FROM information_schema.role_table_grants WHERE \(outside)") {
            guard row.count == 3, known.contains(row[2]), let index = users.firstIndex(where: { $0.name == row[0] }) else { continue }
            users[index].scoped[row[1], default: []].insert(row[2])
        }
        let tables = try await rows("SELECT table_schema || '.' || table_name FROM information_schema.tables WHERE \(outside) AND table_type = 'BASE TABLE' ORDER BY 1")
        return UserDirectory(users: users, scopes: tables.compactMap(\.first))
    }

    private func mysqlUsers(_ dialect: UserDialect) async throws -> UserDirectory {
        let globals = UserSQL.globalGroups(dialect).flatMap(\.privileges).map(\.sql)
        let scoped = UserSQL.scopedPrivileges(dialect).map(\.sql)
        let limits = ["max_user_connections", "max_questions", "max_updates"]
        var users: [ServerUser] = []
        let userColumns = (globals.map(UserSQL.mysqlColumn) + limits).joined(separator: ", ")
        for row in try await rows("SELECT User, Host, \(userColumns) FROM mysql.user ORDER BY User, Host") {
            guard row.count == 2 + globals.count + limits.count else { continue }
            var user = ServerUser(name: row[0], host: row[1])
            for (index, privilege) in globals.enumerated() where row[index + 2] == "Y" { user.global.insert(privilege) }
            for (index, limit) in UserSQL.limits.enumerated() {
                let value = Int(Double(row[2 + globals.count + index]) ?? 0)
                if value != 0 { user.limits[limit.key] = value }
            }
            users.append(user)
        }
        for row in try await rows("SELECT User, Host, Db, \(scoped.map(UserSQL.mysqlColumn).joined(separator: ", ")) FROM mysql.db") {
            guard row.count == 3 + scoped.count, let index = users.firstIndex(where: { $0.name == row[0] && $0.host == row[1] }) else { continue }
            let has = Set(scoped.enumerated().filter { row[$0.offset + 3] == "Y" }.map(\.element))
            // In mysql.db an underscore in the name is written with a backslash.
            if !has.isEmpty { users[index].scoped[row[2].replacingOccurrences(of: "\\", with: ""), default: []].formUnion(has) }
        }
        let system: Set<String> = ["information_schema", "performance_schema", "mysql", "sys"]
        let databases = try await rows("SELECT SCHEMA_NAME FROM information_schema.SCHEMATA ORDER BY 1").compactMap(\.first).filter { !system.contains($0) }
        return UserDirectory(users: users, scopes: databases)
    }

    func sendUserStatement(_ sql: String) async throws {
        try await runAlone(sql)
    }
}

extension SQLBackend: ItemManaging {
    func previewItemOperations(_ operations: [ItemOperationRequest]) throws -> [String] {
        do {
            return try link.previewItemOperations(operations: operations.map(ItemOperation.init))
        } catch {
            throw failure(error)
        }
    }

    func applyItemOperations(_ operations: [ItemOperationRequest]) async throws {
        let mapped = operations.map(ItemOperation.init)
        try await translating { try await link.applyItemOperations(operations: mapped) }
    }

    var itemOptions: ItemOptions {
        switch link.engine() {
        case .postgres: ItemOptions(cascade: true, restartIdentity: true)
        case .mysql, .mariadb: ItemOptions(ignoreForeignKeys: true)
        case .sqlite: ItemOptions(countsOnRequest: true)
        default: ItemOptions()
        }
    }

    func quotedName(of item: SidebarItem) -> String {
        let mysql = link.engine() == .mysql || link.engine() == .mariadb
        let quote: (String) -> String = { mysql ? "`" + $0.replacingOccurrences(of: "`", with: "``") + "`" : "\"" + $0.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
        return [item.schema, item.name].compactMap { $0 }.filter { !$0.isEmpty }.map(quote).joined(separator: ".")
    }
}

extension SQLBackend: TriggerEditing {
    func triggers(table: String, schema: String?) async throws -> [TableTrigger] {
        try await translating { try await link.listTriggers(table: TableRef(schema: schema, name: table)) }
            .map { TableTrigger(name: $0.name, timing: $0.timing, event: $0.event) }
    }

    func triggerText(table: String, schema: String?, name: String) async throws -> String {
        try await translating { try await link.triggerDefinition(table: TableRef(schema: schema, name: table), name: name) }
    }

    func previewTrigger(table: String, schema: String?, oldName: String?, text: String) throws -> [String] {
        do {
            return try link.previewTrigger(table: TableRef(schema: schema, name: table), oldName: oldName, text: text)
        } catch {
            throw failure(error)
        }
    }

    func saveTrigger(table: String, schema: String?, oldName: String?, text: String) async throws {
        try await translating { try await link.saveTrigger(table: TableRef(schema: schema, name: table), oldName: oldName, text: text) }
    }

    func previewTriggerDrop(table: String, schema: String?, name: String) -> String {
        link.previewTriggerDrop(table: TableRef(schema: schema, name: table), name: name)
    }

    func dropTrigger(table: String, schema: String?, name: String) async throws {
        try await translating { try await link.dropTrigger(table: TableRef(schema: schema, name: table), name: name) }
    }

    func triggerTemplate(table: String) -> String {
        switch link.engine() {
        case .postgres:
            let quoted = "\"" + table.replacingOccurrences(of: "\"", with: "\"\"") + "\""
            return "CREATE TRIGGER new_trigger\nBEFORE INSERT ON \(quoted)\nFOR EACH ROW\nEXECUTE FUNCTION function_name();"
        case .sqlite:
            let quoted = "\"" + table.replacingOccurrences(of: "\"", with: "\"\"") + "\""
            return "CREATE TRIGGER new_trigger\nAFTER INSERT ON \(quoted)\nBEGIN\n  SELECT 1;\nEND;"
        default:
            let quoted = "`" + table.replacingOccurrences(of: "`", with: "``") + "`"
            return "CREATE TRIGGER new_trigger\nBEFORE INSERT ON \(quoted)\nFOR EACH ROW\nBEGIN\n  SET NEW.column_name = NEW.column_name;\nEND;"
        }
    }
}

/// PostgreSQL's own short names of its types, which the structure view shows as the reference app does:
/// "integer" is "int4", "timestamp(3) with time zone" is "timestamptz(3)", "character varying(255)" is "varchar(255)".
/// A size is kept where the reference app drops it ("bit(8)"), so that a copied column has the same width.
/// The server reads both spellings.
enum PostgresTypeName {
    private static let names: [(long: String, short: String)] = [
        ("timestamp with time zone", "timestamptz"), ("timestamp without time zone", "timestamp"),
        ("time with time zone", "timetz"), ("time without time zone", "time"),
        ("character varying", "varchar"), ("character", "bpchar"), ("double precision", "float8"),
        ("bit varying", "varbit"), ("integer", "int4"), ("bigint", "int8"), ("smallint", "int2"),
        ("boolean", "bool"), ("real", "float4"),
    ]

    static func short(_ type: String) -> String {
        // An array is its item's name after an underscore: "integer[]" is "_int4".
        var base = type
        var isArray = false
        while base.hasSuffix("[]") {
            base.removeLast(2)
            isArray = true
        }
        if isArray { return "_" + short(base) }
        // "timestamp(3) with time zone": the precision sits in the middle of the long name.
        var size = ""
        if let open = base.firstIndex(of: "("), let close = base.firstIndex(of: ")"), open < close {
            size = String(base[open...close])
            base.removeSubrange(open...close)
            base = base.replacingOccurrences(of: "  ", with: " ").trimmingCharacters(in: .whitespaces)
        }
        guard let name = names.first(where: { $0.long == base }) else { return type }
        return name.short + size
    }
}

extension SQLBackend: TableScripting {
    func tableScript(table: String, schema: String?) async throws -> String {
        try await translating { try await link.objectDefinition(object: TableRef(schema: schema, name: table), kind: .table) }
    }

    func tableSummary(table: String, schema: String?) async throws -> TableSummary {
        let facts = try await translating { try await link.tableFacts(table: TableRef(schema: schema, name: table)) }
        return TableSummary(rows: facts.rows, rowsAreEstimated: facts.rowsEstimated, bytes: facts.sizeBytes, created: facts.created)
    }
}

extension SQLBackend: TableDetailing {
    func tableDetails(table: String, schema: String?) async throws -> [TableDetail] {
        try await translating { try await link.tableDetails(table: TableRef(schema: schema, name: table)) }.map { TableDetail(key: $0.key, value: $0.value) }
    }
}

extension SQLBackend: StructureEditing {
    func definition(table: String, schema: String?) async throws -> TableDefinition {
        let structure = try await translating { try await link.tableStructure(table: TableRef(schema: schema, name: table)) }
        var references: [String: String] = [:]
        for key in structure.foreignKeys where key.columns.count == 1 && key.referencedColumns.count == 1 {
            references[key.columns[0]] = "\(key.referencedTable)(\(key.referencedColumns[0]))"
        }
        return TableDefinition(
            columns: structure.columns.map {
                StructureColumn(
                    name: $0.name, dataType: link.engine() == .postgres ? PostgresTypeName.short($0.dataType) : $0.dataType, isNullable: $0.nullable, defaultValue: $0.defaultValue, comment: $0.comment,
                    isPrimaryKey: $0.isPrimaryKey, isAutoIncrement: $0.isAutoIncrement, extra: $0.extra, reference: references[$0.name]
                )
            },
            indexes: structure.indexes.map {
                StructureIndex(name: $0.name, columns: $0.columns, isUnique: $0.isUnique, isPrimary: $0.isPrimary, method: $0.method)
            },
            foreignKeys: structure.foreignKeys.map {
                StructureForeignKey(
                    name: $0.name, columns: $0.columns, referencedSchema: $0.referencedSchema, referencedTable: $0.referencedTable,
                    referencedColumns: $0.referencedColumns, onUpdate: $0.onUpdate, onDelete: $0.onDelete
                )
            },
            checks: structure.checks.map { StructureCheck(name: $0.name, expression: $0.expression, options: $0.options) }
        )
    }

    func previewStructure(table: String, schema: String?, edits: [StructureEdit]) throws -> [String] {
        do {
            return try link.previewStructure(table: TableRef(schema: schema, name: table), changes: edits.map(StructureChange.init))
        } catch {
            throw failure(error)
        }
    }

    func applyStructure(table: String, schema: String?, edits: [StructureEdit]) async throws {
        let changes = edits.map(StructureChange.init)
        try await translating { try await link.applyStructure(table: TableRef(schema: schema, name: table), changes: changes) }
    }

    var changesChecks: Bool { link.engine() != .sqlite }
    var hasSequences: Bool { link.engine() == .postgres }
    var defaultChoices: [String] {
        switch link.engine() {
        case .postgres: ["now()", "CURRENT_DATE", "gen_random_uuid()", "true", "false", "0"]
        case .sqlite: ["CURRENT_TIMESTAMP", "CURRENT_DATE", "CURRENT_TIME", "0"]
        default: ["CURRENT_TIMESTAMP", "(uuid())", "0"]
        }
    }
    var hasColumnComments: Bool { link.engine() != .sqlite }
    var hasAutoIncrement: Bool { link.engine() == .mysql || link.engine() == .mariadb }
    var movesColumns: Bool { hasAutoIncrement }
    var renamesViews: Bool { link.engine() != .sqlite }
    var changesForeignKeys: Bool { link.engine() != .sqlite }
    var foreignKeyActions: [String] {
        // InnoDB has no SET DEFAULT.
        hasAutoIncrement ? ["NO ACTION", "RESTRICT", "CASCADE", "SET NULL"] : ["NO ACTION", "RESTRICT", "CASCADE", "SET NULL", "SET DEFAULT"]
    }

    var dataTypes: [String] {
        switch link.engine() {
        case .postgres:
            ["integer", "bigint", "smallint", "serial", "bigserial", "numeric(10,2)", "real", "double precision", "boolean", "text", "varchar(255)", "char(1)", "date", "time", "timestamp", "timestamptz", "interval", "uuid", "json", "jsonb", "bytea", "inet"]
        case .sqlite:
            ["INTEGER", "REAL", "TEXT", "BLOB", "NUMERIC"]
        default:
            ["int", "bigint", "smallint", "tinyint", "tinyint(1)", "decimal(10,2)", "float", "double", "varchar(255)", "char(1)", "text", "mediumtext", "longtext", "date", "time", "datetime", "timestamp", "year", "json", "blob", "longblob", "varbinary(255)"]
        }
    }
}

struct SQLBackend: WorkspaceBackend, TableBrowsing, PageQueryPreviewing, QueryRunning {
    let link: SqlConnection
    let statementLog: StatementLog?

    init(link: SqlConnection) {
        self.link = link
        let log = StatementLog()
        link.watchStatements(watcher: log)
        statementLog = log
    }

    var browser: TableBrowsing? { self }
    var runner: QueryRunning? { self }

    var likeMindsCase: Bool { link.engine() == .postgres }
    var usesBackslashEscapes: Bool { link.engine() == .mysql || link.engine() == .mariadb }
    var explainPrefix: String? { link.engine() == .sqlite ? "EXPLAIN QUERY PLAN " : "EXPLAIN " }

    func run(sql: String, maxRows: Int?) async -> QueryOutcome {
        // Sent as it is, this would leave the connection waiting for rows that never come.
        if SQLDump.isClientCopy(sql) {
            return QueryOutcome(failure: "COPY ... FROM STDIN and COPY ... TO STDOUT pass their rows through the psql command line tool and cannot be run here. Use a file on the server (COPY ... FROM '/path'), or INSERT statements.")
        }
        let limit = maxRows.map { UInt64(clamping: $0) }
        let run = StatementLog.isTyped ? await link.runTyped(sql: sql, maxRows: limit) : await link.runQuery(sql: sql, maxRows: limit)
        return QueryOutcome(
            results: run.results.map { result in
                QueryResult(
                    columns: result.columns.map { GridColumn(name: $0.name, typeName: $0.typeName) },
                    rows: result.rows.map { $0.map(GridValue.init) },
                    rowsAffected: result.rowsAffected.map { Int(clamping: $0) },
                    truncated: result.truncated, elapsedMs: result.elapsedMs
                )
            },
            failure: run.failure?.message, cancelled: run.failure?.cancelled ?? false
        )
    }

    func cancelQuery() async {
        try? await link.cancel()
    }

    func fetchPage(table: String, schema: String?, filters: [GridFilter], sorts: [GridSort], limit: Int, offset: Int) async throws -> GridPage {
        let request = PageRequest(
            table: TableRef(schema: schema, name: table), filters: filters.map(Filter.init),
            sorts: sorts.map { Sort(column: $0.column, descending: $0.descending) },
            limit: UInt32(clamping: limit), offset: UInt64(clamping: offset)
        )
        let page = try await translating { try await link.fetchPage(request: request) }
        return GridPage(
            columns: page.columns.map { GridColumn(name: $0.name, typeName: $0.typeName) },
            rows: page.rows.map { $0.map(GridValue.init) }
        )
    }

    func columnInfo(table: String, schema: String?) async throws -> [GridColumnInfo] {
        let structure = try await translating { try await link.tableStructure(table: TableRef(schema: schema, name: table)) }
        // A key of several columns cannot be followed from one cell, so only one-column keys count.
        var references: [String: GridReference] = [:]
        for key in structure.foreignKeys where key.columns.count == 1 && key.referencedColumns.count == 1 {
            references[key.columns[0]] = GridReference(table: key.referencedTable, schema: key.referencedSchema, column: key.referencedColumns[0])
        }
        return structure.columns.map {
            GridColumnInfo(name: $0.name, isPrimaryKey: $0.isPrimaryKey, isNullable: $0.nullable, reference: references[$0.name], choices: $0.enumValues)
        }
    }

    func previewPage(table: String, schema: String?, filters: [GridFilter], sorts: [GridSort], limit: Int, offset: Int) throws -> [String] {
        let request = PageRequest(
            table: TableRef(schema: schema, name: table), filters: filters.map(Filter.init),
            sorts: sorts.map { Sort(column: $0.column, descending: $0.descending) },
            limit: UInt32(clamping: limit), offset: UInt64(clamping: offset)
        )
        do {
            return try link.previewPage(request: request)
        } catch {
            throw failure(error)
        }
    }

    func previewEdits(table: String, schema: String?, edits: GridEditSet) throws -> [String] {
        do {
            return try link.previewEdits(edits: EditSet(TableRef(schema: schema, name: table), edits))
        } catch {
            throw failure(error)
        }
    }

    func applyEdits(table: String, schema: String?, edits: GridEditSet) async throws {
        let set = EditSet(TableRef(schema: schema, name: table), edits)
        _ = try await translating { StatementLog.isTyped ? try await link.applyEditsTyped(edits: set) : try await link.applyEdits(edits: set) }
    }

    func countRows(table: String, schema: String?, filters: [GridFilter]) async throws -> Int {
        let count = try await translating { try await link.countRows(table: TableRef(schema: schema, name: table), filters: filters.map(Filter.init)) }
        return Int(clamping: count)
    }

    func serverVersion() async throws -> String {
        try await translating { try await link.serverVersion() }
    }

    func loadItems() async throws -> [SidebarSection] {
        try await loadItems(schema: nil)
    }

    private func loadItems(schema: String?) async throws -> [SidebarSection] {
        let objects = try await translating { try await link.listObjects(schema: schema) }
        return SidebarLayout.sections(objects.map { object in
            switch object.kind {
            case .function: SidebarItem(name: object.name, kind: .function, group: "Functions", schema: object.schema, arguments: object.arguments)
            case .procedure: SidebarItem(name: object.name, kind: .function, group: "Procedures", schema: object.schema, arguments: object.arguments)
            case .view: SidebarItem(name: object.name, kind: .view, group: "Views", schema: object.schema)
            case .materializedView: SidebarItem(name: object.name, kind: .view, group: "Materialized Views", schema: object.schema)
            case .sequence: SidebarItem(name: object.name, kind: .sequence, group: "Sequences", schema: object.schema)
            case .type: SidebarItem(name: object.name, kind: .type, group: "Types", schema: object.schema)
            default: SidebarItem(name: object.name, kind: .table, group: "Tables", schema: object.schema)
            }
        })
    }

    func disconnect() async {
        await link.disconnect()
    }

    func ping() async throws { try await translating { try await link.ping() } }
    func cipher() async -> String { (try? await link.tlsCipher()) ?? "" }
}

extension SQLBackend: TableResolving {
    var foldsNames: Bool { link.engine() == .postgres }

    func home(of table: String, schema: String?) async throws -> String? {
        let sql: String
        switch link.engine() {
        case .postgres:
            let name = (schema.map { quoted($0) + "." } ?? "") + quoted(table)
            sql = "SELECT n.nspname FROM pg_catalog.pg_class c JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace WHERE c.oid = to_regclass(\(literal(name)))"
        case .sqlite:
            if let schema { return schema }
            sql = "SELECT 'temp' FROM temp.sqlite_master WHERE name = \(literal(table)) COLLATE NOCASE UNION ALL SELECT 'main' FROM main.sqlite_master WHERE name = \(literal(table)) COLLATE NOCASE LIMIT 1"
        default:
            if let schema { return schema }
            sql = "SELECT DATABASE()"
        }
        return try await texts(sql).first?.first.flatMap { $0.isEmpty ? nil : $0 }
    }
}

extension SQLBackend: RowEstimating {
    func estimateRows(table: String, schema: String?) async throws -> Int? {
        try await translating { try await link.estimateRows(table: TableRef(schema: schema, name: table)) }.map { Int(clamping: $0) }
    }
}

/// The core's Redis and Valkey connection, as the key browser and the editor ask it.
struct CoreRedis: RedisCommanding {
    let link: KeyValueConnection
    let log: StatementLog

    static func value(_ reply: RedisReply) -> RedisValue {
        switch reply {
        case .nil: .null
        case .int(let value): .int(value)
        case .double(let value): .double(value)
        case .bool(let value): .bool(value)
        case .status(let value): .status(value)
        case .text(let value): .text(value)
        case .bytes(let value): .bytes(value)
        case .array(let items): .array(items.map(value))
        }
    }

    func send(_ words: [String]) async throws -> RedisValue {
        try await log.timing(RedisText.line(words)) { try await translating { Self.value(try await link.runCommand(arguments: words.map { Data($0.utf8) }).reply) } }
    }

    func scan(cursor: UInt64, pattern: String?, type: String?) async throws -> (keys: [RedisKey], next: UInt64) {
        let words = ["SCAN", String(cursor)] + (pattern.map { ["MATCH", $0] } ?? []) + ["COUNT", "1000"] + (type.map { ["TYPE", $0] } ?? [])
        // The type and the time to live of each key are asked for with it.
        let page = try await log.timing(RedisText.line(words) + "  # and TYPE, PTTL of each key") {
            try await translating { try await link.scanKeys(cursor: cursor, pattern: pattern, count: 1000, keyType: type) }
        }
        let keys = page.keys.map { RedisKey(name: $0.name, type: $0.keyType, ttl: $0.ttlMs.map { Int(($0 + 999) / 1000) }) }
        return (keys, page.nextCursor)
    }

    func transact(_ commands: [[String]]) async throws -> [RedisValue] {
        try await log.timing((["MULTI"] + commands.map(RedisText.line) + ["EXEC"]).joined(separator: "; ")) {
            try await translating { try await link.runTransaction(commands: commands.map { $0.map { Data($0.utf8) } }).map(Self.value) }
        }
    }

    func cancel() {
        link.cancel()
    }
}

struct KeyValueBackend: WorkspaceBackend {
    let link: KeyValueConnection
    let rows: RedisBrowser
    let commands: RedisRunner
    let statementLog: StatementLog?

    init(link: KeyValueConnection) {
        self.link = link
        let log = StatementLog()
        statementLog = log
        let redis = CoreRedis(link: link, log: log)
        rows = RedisBrowser(link: redis)
        commands = RedisRunner(link: redis) { line in
            // The core splits the line the way redis-cli does.
            try await log.timing(line) { try await translating { CoreRedis.value(try await link.runCommandLine(line: line).reply) } }
        }
    }

    var browser: TableBrowsing? { rows }
    var runner: QueryRunning? { commands }

    func serverVersion() async throws -> String {
        try await translating { try await link.serverVersion() }
    }

    /// "All keys", then one entry per prefix that several keys share.
    func loadItems() async throws -> [SidebarSection] {
        let names = try await rows.allNames()
        return [SidebarSection(title: "Keys", items: RedisText.groups(of: names).map { SidebarItem(name: $0, kind: .key, group: "Keys") })]
    }

    func disconnect() async {
        await link.disconnect()
    }

    func ping() async throws { try await translating { try await link.ping() } }
}

extension KeyValueBackend: DatabaseSwitching {
    func listDatabases() async throws -> [DatabaseEntry] {
        try await translating { try await link.listDatabases() }.map {
            DatabaseEntry(name: String($0.index), isCurrent: $0.isCurrent, detail: $0.keyCount == 1 ? "1 key" : "\($0.keyCount.formatted()) keys")
        }
    }

    // The numbered databases of a server are fixed.
    var managesDatabases: Bool { false }
    func createDatabase(named name: String) async throws {}
    func dropDatabase(named name: String) async throws {}
}

/// The core's MongoDB connection, as the document grid and the editor ask it.
struct CoreMongo: MongoCommanding {
    let link: DocumentConnection
    let databaseName: String
    let log: StatementLog

    func find(collection: String, filter: String?, projection: String?, sort: String?, skip: Int, limit: Int) async throws -> [String] {
        let request = FindRequest(
            database: databaseName, collection: collection, filter: filter, projection: projection, sort: sort,
            skip: UInt64(max(skip, 0)), limit: UInt32(clamping: max(limit, 0)), canonical: false
        )
        let shown = "db.\(collection).find(\(filter ?? "{}")\(projection.map { ", " + $0 } ?? ""))\(sort.map { ".sort(\($0))" } ?? "")\(skip > 0 ? ".skip(\(skip))" : "")\(limit > 0 ? ".limit(\(limit))" : "")"
        return try await log.timing(shown) { try await translating { try await link.find(request: request).documents } }
    }

    func count(collection: String, filter: String?) async throws -> Int {
        try await log.timing("db.\(collection).countDocuments(\(filter ?? "{}"))") {
            Int(try await translating { try await link.count(database: databaseName, collection: collection, filter: filter) })
        }
    }

    func command(_ json: String, admin: Bool) async throws -> String {
        try await log.timing("db.\(admin ? "adminCommand" : "runCommand")(\(json))") {
            try await translating { try await link.runCommand(database: admin ? "admin" : databaseName, command: json, canonical: false) }
        }
    }

    func collectionNames() async throws -> [String] {
        try await log.timing("db.getCollectionNames()") { try await translating { try await link.listCollections(database: databaseName) }.map(\.name) }
    }

    func databaseNames() async throws -> [String] {
        try await log.timing("show dbs") { try await translating { try await link.listDatabases() }.map(\.name) }
    }

    func cancel() {
        link.cancel()
    }
}

struct DocumentBackend: WorkspaceBackend {
    let link: DocumentConnection
    let database: String
    let rows: MongoBrowser
    let statements: MongoRunner
    let structure: MongoStructure
    let log: StatementLog
    var statementLog: StatementLog? { log }

    init(link: DocumentConnection, database: String) {
        self.link = link
        self.database = database
        let log = StatementLog()
        self.log = log
        let mongo = CoreMongo(link: link, databaseName: database, log: log)
        let rows = MongoBrowser(link: mongo)
        self.rows = rows
        structure = MongoStructure(link: mongo) { rows.forget($0) }
        statements = MongoRunner(link: mongo)
    }

    // With no database chosen there is nothing to read rows or run statements on.
    var browser: TableBrowsing? { database.isEmpty ? nil : rows }
    var runner: QueryRunning? { database.isEmpty ? nil : statements }

    func serverVersion() async throws -> String {
        try await translating { try await link.serverVersion() }
    }

    func loadItems() async throws -> [SidebarSection] {
        guard !database.isEmpty else {
            let databases = try await log.timing("show dbs") { try await translating { try await link.listDatabases() } }
            let items = databases.map { SidebarItem(name: $0.name, kind: .database, group: "Databases") }
            return items.isEmpty ? [] : [SidebarSection(title: "Databases", items: items)]
        }
        let collections = try await log.timing("db.getCollectionInfos()") { try await translating { try await link.listCollections(database: database) } }
        // One list with no heading, collections and views together by name, as the reference app shows them.
        let items = collections.map { SidebarItem(name: $0.name, kind: $0.kind == .view ? .view : .table, group: $0.kind == .view ? "Views" : "Collections") }
        return items.isEmpty ? [] : [SidebarSection(title: "", items: SidebarLayout.sorted(items))]
    }

    func disconnect() async {
        await link.disconnect()
    }

    func ping() async throws { try await translating { try await link.ping() } }
}

extension GridValue {
    /// A value from the database core, as the grid shows it.
    init(_ value: Value) {
        switch value {
        case .null: self = .null
        case .bool(let value): self = .bool(value)
        case .int(let value): self = .number(String(value))
        case .uInt(let value): self = .number(String(value))
        case .float(let value): self = .number(Self.plain(value))
        case .decimal(let value): self = .number(value)
        case .text(let value), .uuid(let value): self = .text(value)
        case .bytes(let value): self = .binary(value)
        case .date(let value), .time(let value), .dateTime(let value), .dateTimeTz(let value): self = .moment(value)
        case .json(let value): self = .json(value)
        case .array(let values): self = .text(Self.arrayText(values))
        }
    }

    /// An array as PostgreSQL writes it, which is also what it reads back: `{one,"two words","with \"quote\"",NULL,""}`.
    /// An item is quoted when it is empty, is the word NULL, or has a space, a comma, a brace, a quote or a backslash.
    static func arrayText(_ values: [Value]) -> String {
        "{" + values.map { item -> String in
            switch item {
            case .null: return "NULL"
            case .array(let inner): return arrayText(inner)
            case .text(let text), .uuid(let text), .json(let text):
                let plain = !text.isEmpty && text.lowercased() != "null"
                    && !text.contains { $0.isWhitespace || ",{}\"\\".contains($0) }
                if plain { return text }
                return "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
            default: return GridValue(item).copyText
            }
        }.joined(separator: ",") + "}"
    }

    /// 3.0 as "3", 0.1 as "0.1": no trailing ".0", no exponent for everyday sizes.
    /// Not a number and the infinities as PostgreSQL writes them.
    static func plain(_ value: Double) -> String {
        if value.isNaN { return "NaN" }
        if value.isInfinite { return value < 0 ? "-Infinity" : "Infinity" }
        if value.isFinite, value == value.rounded(), abs(value) < 1e15 {
            return String(Int64(value))
        }
        let text = String(value)
        guard value.isFinite, text.contains("e"), abs(value) >= 1e-12, abs(value) < 1e21 else { return text }
        // 1e-06 as 0.000001: everyday sizes are written out.
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = false
        formatter.maximumFractionDigits = 20
        formatter.maximumSignificantDigits = 17
        formatter.usesSignificantDigits = true
        return formatter.string(from: NSNumber(value: value)) ?? text
    }
}

extension Filter {
    /// A filter line of the grid, as the database core takes it. Values travel as
    /// text; the server compares them with the column in the column's own type.
    init(_ filter: GridFilter) {
        switch filter.condition {
        case .rawSQL(let sql):
            self.init(column: "", operator: .rawSql, values: [], rawSql: sql, anyOf: [], orPrevious: filter.orPrevious)
        case .anyColumn(let columns, let op, let values):
            self.init(column: "", operator: Self.core(op), values: values.map { Value.text(value: $0) }, rawSql: nil, anyOf: columns, orPrevious: filter.orPrevious)
        case .compare(let column, let op, let values):
            self.init(column: column, operator: Self.core(op), values: values.map { Value.text(value: $0) }, rawSql: nil, anyOf: [], orPrevious: filter.orPrevious)
        }
    }

    private static func core(_ op: GridFilterOperator) -> FilterOperator {
        do {
            let core: FilterOperator = switch op {
            case .equal: .equal
            case .notEqual: .notEqual
            case .less: .less
            case .greater: .greater
            case .lessOrEqual: .lessOrEqual
            case .greaterOrEqual: .greaterOrEqual
            case .inList: .in
            case .notInList: .notIn
            case .isNull: .isNull
            case .isNotNull: .isNotNull
            case .between: .between
            case .notBetween: .notBetween
            case .like: .like
            case .notLike: .notLike
            case .contains: .contains
            case .notContains: .notContains
            case .hasPrefix: .hasPrefix
            case .hasSuffix: .hasSuffix
            case .iLike: .iLike
            case .notILike: .notILike
            case .iContains: .iContains
            case .notIContains: .notIContains
            case .hasIPrefix: .hasIPrefix
            case .hasISuffix: .hasISuffix
            }
            return core
        }
    }
}

extension EditSet {
    init(_ table: TableRef, _ set: GridEditSet) {
        func cells(_ cells: [GridCell]) -> [CellValue] {
            cells.map { CellValue(column: $0.column, value: Value($0.value)) }
        }
        self.init(table: table, keyIsPrimary: set.keyIsPrimary, edits: set.edits.map { edit in
            switch edit {
            case .update(let key, let changes): .update(key: cells(key), changes: cells(changes))
            case .insert(let values): .insert(values: cells(values))
            case .delete(let key): .delete(key: cells(key))
            }
        })
    }
}

extension Value {
    /// A grid value on its way back to the database.
    init(_ value: GridValue) {
        switch value {
        case .null: self = .null
        case .text(let text): self = .text(value: text)
        case .number(let text):
            if let whole = Int64(text) {
                self = .int(value: whole)
            } else if Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")) != nil, text.allSatisfy({ "0123456789.-+eE".contains($0) }) {
                self = .decimal(value: text)
            } else {
                // Not a number after all (nan, a typing slip): the server says what is wrong with it.
                self = .text(value: text)
            }
        case .bool(let flag): self = .bool(value: flag)
        case .binary(let data): self = .bytes(value: data)
        case .json(let text): self = .json(value: text)
        case .moment(let text): self = .text(value: text)
        case .absent: self = .null
        }
    }
}
