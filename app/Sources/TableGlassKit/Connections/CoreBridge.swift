import Foundation
import TableGlassCore

/// Turns a saved connection into what the database core needs, and opens it.
public struct CoreConnector: ConnectionTester, WorkspaceConnector {
    private let secrets: SecretStore

    public init(secrets: SecretStore) {
        self.secrets = secrets
    }

    // MARK: Test (the connection form, with the passwords typed in the form)

    public func test(_ connection: SavedConnection, password: String, sshPassword: String) async throws -> String {
        do {
            let passphrase = (try? secrets.secret(.sshKeyPassphrase, for: connection.id)) ?? nil
            let config = try await Self.config(
                for: connection, password: password, sshPassword: sshPassword, sshKeyPassphrase: passphrase
            )
            return try await testConnection(config: config)
        } catch let error as CoreError {
            throw ConnectionFailure(error.text)
        }
    }

    // MARK: Open (a workspace window, with the saved passwords)

    public func open(_ connection: SavedConnection) async throws -> WorkspaceBackend {
        do {
            let password = (try? secrets.secret(.password, for: connection.id)) ?? nil
            let sshPassword = (try? secrets.secret(.sshPassword, for: connection.id)) ?? nil
            let passphrase = (try? secrets.secret(.sshKeyPassphrase, for: connection.id)) ?? nil
            let config = try await Self.config(
                for: connection, password: password ?? "", sshPassword: sshPassword ?? "", sshKeyPassphrase: passphrase
            )
            switch connection.driver {
            case .postgres, .mysql, .mariadb, .sqlite:
                return SQLBackend(link: try await connectSql(config: config))
            case .redis, .valkey:
                return KeyValueBackend(link: try await connectKeyValue(config: config))
            case .mongodb:
                return DocumentBackend(link: try await connectDocument(config: config), database: config.database)
            }
        } catch let error as CoreError {
            throw ConnectionFailure(error.text)
        }
    }

    // MARK: What the dump tools need

    /// The password the connection signs in with, read the way the connection says.
    public func password(for connection: SavedConnection) async throws -> String {
        switch connection.passwordMode {
        case .noPassword: return ""
        case .commandLine: return try await Self.runPasswordCommand(connection.passwordCommand)
        case .keychain, .askEveryTime: return try secrets.secret(.password, for: connection.id) ?? ""
        }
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
        } else {
            config = defaultConnectionConfig(engine: engine(connection.driver))
            config.user = connection.user
            config.password = password.isEmpty ? nil : password
            config.database = connection.database
            if connection.driver == .sqlite {
                config.filePath = expand(connection.filePath)
                // Like the reference app: a path with no file yet makes a new database.
                config.createFile = true
            } else if connection.usesSocket {
                config.socketPath = expand(connection.host)
            } else {
                config.host = connection.host.trimmingCharacters(in: .whitespaces)
                guard let port = connection.effectivePort.flatMap(UInt16.init(exactly:)) else {
                    throw ConnectionFailure("Port must be a number from 1 to 65535.")
                }
                config.port = port
            }
            config.tls = tls(connection.effectiveSSLMode)
            let ca = connection.sslCAPath.trimmingCharacters(in: .whitespaces)
            config.tlsCaPath = ca.isEmpty ? nil : expand(ca)
        }

        if connection.driver.supportsSSH, connection.ssh.isEnabled {
            guard let port = UInt16(exactly: connection.ssh.effectivePort) else {
                throw ConnectionFailure("SSH port must be a number from 1 to 65535.")
            }
            let auth: SshAuth = connection.ssh.usesKey
                ? .privateKey(path: expand(connection.ssh.keyPath), passphrase: sshKeyPassphrase.flatMap { $0.isEmpty ? nil : $0 })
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

    public init(_ message: String) {
        self.message = message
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

extension StructureChange {
    init(_ edit: StructureEdit) {
        switch edit {
        case .addColumn(let column): self = .addColumn(column: ColumnSpec(column))
        case .changeColumn(let from, let to): self = .changeColumn(from: ColumnSpec(from), to: ColumnSpec(to))
        case .dropColumn(let name): self = .dropColumn(name: name)
        case .addIndex(let index): self = .addIndex(index: IndexSpec(index))
        case .changeIndex(let from, let to): self = .changeIndex(from: IndexSpec(from), to: IndexSpec(to))
        case .dropIndex(let name): self = .dropIndex(name: name)
        case .renameTable(let name): self = .renameTable(name: name)
        case .addForeignKey(let key): self = .addForeignKey(key: ForeignKeyInfo(key))
        case .dropForeignKey(let name): self = .dropForeignKey(name: name)
        case .createTable(let columns, let indexes, let foreignKeys):
            self = .createTable(
                columns: columns.map(ColumnSpec.init), primaryKey: columns.filter(\.isPrimaryKey).map(\.name),
                indexes: indexes.map(IndexSpec.init), foreignKeys: foreignKeys.map(ForeignKeyInfo.init)
            )
        }
    }
}

extension ItemOperation {
    init(_ request: ItemOperationRequest) {
        let change: ItemChange
        switch request.action {
        case .delete(let cascade, let ignoreForeignKeys):
            let type: ItemType = request.item.kind == .table ? .table : request.item.group == "Materialized Views" ? .materializedView : .view
            change = .drop(itemType: type, cascade: cascade, ignoreForeignKeys: ignoreForeignKeys)
        case .truncate(let cascade, let restartIdentity):
            change = .truncate(cascade: cascade, restartIdentity: restartIdentity)
        case .clone(let name, let withRows):
            change = .clone(name: name, withRows: withRows)
        }
        self.init(item: TableRef(schema: request.item.schema, name: request.item.name), change: change)
    }
}

extension SQLBackend: DefinitionReading {
    private func objectKind(_ item: SidebarItem) -> ObjectKind {
        switch item.group {
        case "Functions": .function
        case "Procedures": .procedure
        case "Views": .view
        case "Materialized Views": .materializedView
        default: .table
        }
    }

    func hasDefinition(_ item: SidebarItem) -> Bool {
        switch item.kind {
        case .function: link.engine() != .sqlite
        case .view: true
        // PostgreSQL does not write out a table's CREATE statement.
        case .table: link.engine() != .postgres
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

    func dropDatabase(named name: String) async throws {
        try await runAlone("DROP DATABASE \(quoted(name))")
    }
}

extension DocumentBackend: DatabaseSwitching {
    func listDatabases() async throws -> [DatabaseEntry] {
        try await translating { try await link.listDatabases() }.map { DatabaseEntry(name: $0.name, isCurrent: $0.name == database) }
    }

    // MongoDB makes a database when its first collection is made.
    var managesDatabases: Bool { false }
    func createDatabase(named name: String) async throws {}
    func dropDatabase(named name: String) async throws {}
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
            }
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

    var hasColumnComments: Bool { link.engine() != .sqlite }
    var hasAutoIncrement: Bool { link.engine() == .mysql || link.engine() == .mariadb }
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

    var browser: TableBrowsing? { self }
    var runner: QueryRunning? { self }

    var usesBackslashEscapes: Bool { link.engine() == .mysql || link.engine() == .mariadb }
    var explainPrefix: String? { link.engine() == .sqlite ? "EXPLAIN QUERY PLAN " : "EXPLAIN " }

    func run(sql: String, maxRows: Int?) async -> QueryOutcome {
        // Sent as it is, this would leave the connection waiting for rows that never come.
        if SQLDump.isClientCopy(sql) {
            return QueryOutcome(failure: "COPY ... FROM STDIN and COPY ... TO STDOUT pass their rows through the psql command line tool and cannot be run here. Use a file on the server (COPY ... FROM '/path'), or INSERT statements.")
        }
        let run = await link.runQuery(sql: sql, maxRows: maxRows.map { UInt64(clamping: $0) })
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
            GridColumnInfo(name: $0.name, isPrimaryKey: $0.isPrimaryKey, isNullable: $0.nullable, reference: references[$0.name])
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
        _ = try await translating { try await link.applyEdits(edits: set) }
    }

    func countRows(table: String, schema: String?, filters: [GridFilter]) async throws -> Int {
        let count = try await translating { try await link.countRows(table: TableRef(schema: schema, name: table), filters: filters.map(Filter.init)) }
        return Int(clamping: count)
    }

    func serverVersion() async throws -> String {
        try await translating { try await link.serverVersion() }
    }

    func loadItems() async throws -> [SidebarSection] {
        let objects = try await translating { try await link.listObjects(schema: nil) }
        return SidebarLayout.sections(objects.map { object in
            switch object.kind {
            case .function: SidebarItem(name: object.name, kind: .function, group: "Functions", schema: object.schema)
            case .procedure: SidebarItem(name: object.name, kind: .function, group: "Procedures", schema: object.schema)
            case .view: SidebarItem(name: object.name, kind: .view, group: "Views", schema: object.schema)
            case .materializedView: SidebarItem(name: object.name, kind: .view, group: "Materialized Views", schema: object.schema)
            default: SidebarItem(name: object.name, kind: .table, group: "Tables", schema: object.schema)
            }
        })
    }

    func disconnect() async {
        await link.disconnect()
    }
}

/// The core's Redis and Valkey connection, as the key browser and the editor ask it.
struct CoreRedis: RedisCommanding {
    let link: KeyValueConnection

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
        try await translating { Self.value(try await link.runCommand(arguments: words.map { Data($0.utf8) }).reply) }
    }

    func scan(cursor: UInt64, pattern: String?, type: String?) async throws -> (keys: [RedisKey], next: UInt64) {
        let page = try await translating { try await link.scanKeys(cursor: cursor, pattern: pattern, count: 1000, keyType: type) }
        let keys = page.keys.map { RedisKey(name: $0.name, type: $0.keyType, ttl: $0.ttlMs.map { Int(($0 + 999) / 1000) }) }
        return (keys, page.nextCursor)
    }

    func transact(_ commands: [[String]]) async throws -> [RedisValue] {
        try await translating { try await link.runTransaction(commands: commands.map { $0.map { Data($0.utf8) } }).map(Self.value) }
    }

    func cancel() {
        link.cancel()
    }
}

struct KeyValueBackend: WorkspaceBackend {
    let link: KeyValueConnection
    let rows: RedisBrowser
    let commands: RedisRunner

    init(link: KeyValueConnection) {
        self.link = link
        let redis = CoreRedis(link: link)
        rows = RedisBrowser(link: redis)
        commands = RedisRunner(link: redis) { line in
            // The core splits the line the way redis-cli does.
            try await translating { CoreRedis.value(try await link.runCommandLine(line: line).reply) }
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

    func find(collection: String, filter: String?, projection: String?, sort: String?, skip: Int, limit: Int) async throws -> [String] {
        let request = FindRequest(
            database: databaseName, collection: collection, filter: filter, projection: projection, sort: sort,
            skip: UInt64(max(skip, 0)), limit: UInt32(clamping: max(limit, 0)), canonical: false
        )
        return try await translating { try await link.find(request: request).documents }
    }

    func count(collection: String, filter: String?) async throws -> Int {
        Int(try await translating { try await link.count(database: databaseName, collection: collection, filter: filter) })
    }

    func command(_ json: String, admin: Bool) async throws -> String {
        try await translating { try await link.runCommand(database: admin ? "admin" : databaseName, command: json, canonical: false) }
    }

    func collectionNames() async throws -> [String] {
        try await translating { try await link.listCollections(database: databaseName) }.map(\.name)
    }

    func databaseNames() async throws -> [String] {
        try await translating { try await link.listDatabases() }.map(\.name)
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

    init(link: DocumentConnection, database: String) {
        self.link = link
        self.database = database
        let mongo = CoreMongo(link: link, databaseName: database)
        rows = MongoBrowser(link: mongo)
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
            let databases = try await translating { try await link.listDatabases() }
            let items = databases.map { SidebarItem(name: $0.name, kind: .database, group: "Databases") }
            return items.isEmpty ? [] : [SidebarSection(title: "Databases", items: items)]
        }
        let collections = try await translating { try await link.listCollections(database: database) }
        // One list with no heading, collections and views together by name, as the reference app shows them.
        let items = collections.map { SidebarItem(name: $0.name, kind: $0.kind == .view ? .view : .table, group: $0.kind == .view ? "Views" : "Collections") }
        return items.isEmpty ? [] : [SidebarSection(title: "", items: SidebarLayout.sorted(items))]
    }

    func disconnect() async {
        await link.disconnect()
    }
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
            self.init(column: "", operator: .rawSql, values: [], rawSql: sql, anyOf: [])
        case .anyColumn(let columns, let op, let values):
            self.init(column: "", operator: Self.core(op), values: values.map { Value.text(value: $0) }, rawSql: nil, anyOf: columns)
        case .compare(let column, let op, let values):
            self.init(column: column, operator: Self.core(op), values: values.map { Value.text(value: $0) }, rawSql: nil, anyOf: [])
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
        }
    }
}
