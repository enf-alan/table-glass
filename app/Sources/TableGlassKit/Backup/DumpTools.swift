import Foundation
import TableGlassCore

/// The two families of dump tools: pg_dump and friends, mysqldump and friends.
public enum DumpFamily: String, Equatable, Codable, Sendable {
    case postgres, mysql

    public init?(_ driver: Driver) {
        switch driver {
        case .postgres: self = .postgres
        case .mysql, .mariadb: self = .mysql
        default: return nil
        }
    }

    /// The command to get the tools with Homebrew.
    public var installHint: String { self == .postgres ? "brew install libpq" : "brew install mysql-client" }
    public var dumpName: String { self == .postgres ? "pg_dump" : "mysqldump" }
}

/// One installed set of dump tools: a folder with the dump tool and what restores its files.
public struct DumpTool: Equatable, Identifiable, Sendable {
    public var family: DumpFamily
    /// Path of pg_dump, mysqldump or mariadb-dump.
    public var dump: String
    /// Path of pg_restore; `nil` for MySQL.
    public var restore: String?
    /// Path of psql, mysql or mariadb: what reads a plain SQL file.
    public var client: String?
    public var version: String
    public var id: String { dump }

    public init(family: DumpFamily, dump: String, restore: String? = nil, client: String? = nil, version: String) {
        self.family = family
        self.dump = dump
        self.restore = restore
        self.client = client
        self.version = version
    }

    public var folder: String { (dump as NSString).deletingLastPathComponent }
    /// "pg_dump 19.0".
    public var name: String { "\((dump as NSString).lastPathComponent) \(version)" }
    /// What restores: "pg_restore and psql 19.0".
    public var restoreName: String {
        let names = [restore, client].compactMap { $0 }.map { ($0 as NSString).lastPathComponent }
        return names.isEmpty ? "nothing that restores, beside \(name)" : "\(names.joined(separator: " and ")) \(version)"
    }

    /// "pg_dump 19.0 (/opt/homebrew/opt/libpq/bin)".
    public var title: String { "\(name) (\(folder))" }
}

public enum DumpToolFinder {
    /// The key of the setting for one more folder to look in.
    public static let folderKey = "backup.toolFolder"

    /// "pg_dump (PostgreSQL) 19.0" gives "19.0"; "mysqldump  Ver 8.4.13 for Linux" gives "8.4.13".
    public static func parseVersion(_ output: String) -> String {
        let line = output.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let words = line.split(whereSeparator: { $0 == " " || $0 == "," }).map(String.init)
        func looksLikeVersion(_ word: String) -> Bool { word.first?.isNumber == true && word.contains(".") }
        // "mysqldump  Ver 10.19 Distrib 10.11.6-MariaDB": the second number is the server's version.
        if let index = words.firstIndex(of: "Distrib"), index + 1 < words.count { return words[index + 1] }
        if let index = words.firstIndex(of: "from"), index + 1 < words.count { return words[index + 1] }
        return words.first(where: looksLikeVersion) ?? "?"
    }

    /// The folders that may hold the tools, the user's own one first.
    public static func folders(custom: String?, fileManager: FileManager = .default) -> [String] {
        var out: [String] = []
        if let custom = custom?.trimmingCharacters(in: .whitespaces), !custom.isEmpty {
            out.append((custom as NSString).expandingTildeInPath)
        }
        out += ["/opt/homebrew/bin", "/usr/local/bin"]
        for root in ["/opt/homebrew/opt", "/usr/local/opt"] {
            let names = ((try? fileManager.contentsOfDirectory(atPath: root)) ?? []).sorted().reversed()
            for name in names where ["libpq", "postgresql", "mysql", "mariadb"].contains(where: name.hasPrefix) {
                out.append("\(root)/\(name)/bin")
            }
        }
        let postgresApp = "/Applications/Postgres.app/Contents/Versions"
        for name in ((try? fileManager.contentsOfDirectory(atPath: postgresApp)) ?? []).sorted().reversed() {
            out.append("\(postgresApp)/\(name)/bin")
        }
        out += ["/usr/bin"]
        return out
    }

    /// The tools of a family found in `folders`. `version` runs "<tool> --version"; a folder that is the same as one seen before is skipped.
    public static func find(
        _ family: DumpFamily, in folders: [String], fileManager: FileManager = .default, version: (String) -> String?
    ) -> [DumpTool] {
        let dumps = family == .postgres ? ["pg_dump"] : ["mysqldump", "mariadb-dump"]
        let clients = family == .postgres ? ["psql"] : ["mysql", "mariadb"]
        var seen: Set<String> = []
        var out: [DumpTool] = []
        for folder in folders {
            for dump in dumps {
                let path = "\(folder)/\(dump)"
                guard fileManager.isExecutableFile(atPath: path) else { continue }
                let real = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
                guard seen.insert(real).inserted, let text = version(path) else { continue }
                func beside(_ names: [String]) -> String? {
                    names.map { "\(folder)/\($0)" }.first { fileManager.isExecutableFile(atPath: $0) }
                }
                out.append(DumpTool(
                    family: family, dump: path, restore: family == .postgres ? beside(["pg_restore"]) : nil, client: beside(clients),
                    version: parseVersion(text)
                ))
            }
        }
        return out
    }

    /// Runs "<path> --version" and gives what it prints.
    public static func askVersion(_ path: String) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = ["--version"]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = Pipe()
        guard (try? process.run()) != nil else { return nil }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil
    }

    public static func installed(_ family: DumpFamily, defaults: UserDefaults = .standard) -> [DumpTool] {
        find(family, in: folders(custom: defaults.string(forKey: folderKey)), version: askVersion)
    }
}

/// What a dump file is, told from its first bytes.
public enum DumpFileFormat: Equatable, Sendable {
    /// Plain SQL text.
    case sql
    /// SQL text packed with gzip.
    case gzip
    /// pg_dump's custom format, read by pg_restore.
    case postgresCustom

    public static func of(_ start: Data) -> DumpFileFormat {
        if start.starts(with: [0x1f, 0x8b]) { return .gzip }
        if start.starts(with: Array("PGDMP".utf8)) { return .postgresCustom }
        return .sql
    }

    public static func of(file url: URL) -> DumpFileFormat {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return .sql }
        defer { try? handle.close() }
        return of((try? handle.read(upToCount: 8)) ?? Data())
    }
}

/// One run of a dump or restore tool.
public struct DumpInvocation: Equatable, Sendable {
    public var executable: String
    public var arguments: [String]
    /// Added to the app's own environment; the password travels here, never in the arguments.
    public var environment: [String: String]
    /// The tool's output goes through gzip into this file.
    public var gzipTo: String?
    /// This file is the tool's input, unpacked with gzip first when `unzips` is set.
    public var inputFile: String?
    public var unzips = false
    /// The file the run writes, to remove when the run fails.
    public var outputFile: String?

    /// The command as text for the log, without the environment.
    public var display: String {
        var words = ([(executable as NSString).lastPathComponent] + arguments).map { word in
            word.contains(where: { $0 == " " || $0 == "'" || $0 == "\"" }) ? "'\(word.replacingOccurrences(of: "'", with: "'\\''"))'" : word
        }
        if let gzipTo { words += ["|", "gzip", ">", gzipTo] }
        if let inputFile { words = unzips ? ["gzip", "-dc", inputFile, "|"] + words : words + ["<", inputFile] }
        return words.joined(separator: " ")
    }
}

/// How a dump tool reaches a server.
public struct DumpAccess: Sendable {
    /// With a tunnel, its port stands for the server's.
    public var connection: SavedConnection
    public var password: String
    /// Held open for as long as the tool runs.
    public var tunnel: LocalTunnel?

    public init(connection: SavedConnection, password: String) {
        self.connection = connection
        self.password = password
    }

    /// The same connection through a tunnel on this Mac.
    public init(connection: SavedConnection, password: String, tunnel: LocalTunnel) {
        self.init(connection: connection, password: password)
        self.tunnel = tunnel
        self.connection.ssh.isEnabled = false
        self.connection.port = String(tunnel.port())
        // PostgreSQL's tools take the address apart from the name (see DumpPlan.environment).
        if DumpFamily(connection.driver) != .postgres || connection.host.isEmpty { self.connection.host = "127.0.0.1" }
    }
}

public enum DumpPlan {
    // MARK: Options

    /// The options offered by "Add option...", with what each does.
    public static func backupOptions(_ family: DumpFamily) -> [(option: String, about: String)] {
        family == .postgres
            ? [
                ("--format=custom", "Custom format: compressed, restored with pg_restore"),
                ("--schema-only", "Structure only, no rows"),
                ("--data-only", "Rows only, no structure"),
                ("--clean", "Add DROP statements before each CREATE"),
                ("--if-exists", "Use IF EXISTS in the DROP statements"),
                ("--create", "Add the statement that creates the database"),
                ("--no-owner", "Leave out who owns each item"),
                ("--no-privileges", "Leave out GRANT and REVOKE"),
                ("--inserts", "Rows as INSERT statements instead of COPY"),
                ("--verbose", "Say what is being dumped"),
            ]
            : [
                ("--single-transaction", "One consistent snapshot without locking the tables"),
                ("--no-tablespaces", "Leave out tablespace statements (they need the PROCESS privilege)"),
                ("--routines", "Include functions and procedures"),
                ("--events", "Include scheduled events"),
                ("--no-data", "Structure only, no rows"),
                ("--no-create-info", "Rows only, no structure"),
                ("--add-drop-table", "Add DROP TABLE before each CREATE TABLE"),
                ("--skip-triggers", "Leave out triggers"),
                ("--hex-blob", "Write binary columns as hex"),
                ("--set-gtid-purged=OFF", "Leave out the GTID statements (MySQL)"),
                ("--verbose", "Say what is being dumped"),
            ]
    }

    public static func restoreOptions(_ family: DumpFamily) -> [(option: String, about: String)] {
        family == .postgres
            ? [
                ("--clean", "Drop each item before it is created (custom format)"),
                ("--if-exists", "Use IF EXISTS when dropping (custom format)"),
                ("--no-owner", "Do not set who owns each item (custom format)"),
                ("--no-privileges", "Do not run GRANT and REVOKE (custom format)"),
                ("--single-transaction", "All or nothing: one transaction"),
                ("--verbose", "Say what is being restored (custom format)"),
            ]
            : [
                ("--force", "Go on after an error"),
                ("--verbose", "Say what is being run"),
                ("--default-character-set=utf8mb4", "Read the file as utf8mb4"),
            ]
    }

    public static func defaultBackupOptions(_ family: DumpFamily) -> String {
        family == .postgres ? "" : "--single-transaction --no-tablespaces"
    }

    /// Splits the options field into words; quotes keep spaces together.
    public static func splitOptions(_ text: String) -> [String] {
        var out: [String] = []
        var word = ""
        var quote: Character?
        var hasWord = false
        for character in text {
            if let open = quote {
                if character == open { quote = nil } else { word.append(character) }
            } else if character == "\"" || character == "'" {
                quote = character
                hasWord = true
            } else if character.isWhitespace {
                if hasWord || !word.isEmpty { out.append(word) }
                word = ""
                hasWord = false
            } else {
                word.append(character)
            }
        }
        if hasWord || !word.isEmpty { out.append(word) }
        return out
    }

    /// Whether the options ask pg_dump for a format other than plain SQL.
    public static func postgresFormat(in options: [String]) -> String? {
        for (index, option) in options.enumerated() {
            var value: String?
            if option.hasPrefix("--format=") { value = String(option.dropFirst(9)) }
            else if option == "--format" || option == "-F", index + 1 < options.count { value = options[index + 1] }
            else if option.hasPrefix("-F"), option.count > 2 { value = String(option.dropFirst(2)) }
            guard let value, let first = value.lowercased().first else { continue }
            switch first {
            case "c": return "custom"
            case "t": return "tar"
            case "d": return "directory"
            default: return nil
            }
        }
        return nil
    }

    // MARK: File name

    public static let defaultPattern = "{database}_{date}_{time}"

    /// The file name for a backup: the pattern with its parts filled in, and the ending that fits the format.
    public static func fileName(
        pattern: String, place: FileNamePattern.Place, date: Date, family: DumpFamily, options: [String], gzip: Bool,
        timeZone: TimeZone = .current
    ) -> String {
        let filled = FileNamePattern.fill(pattern, place, date: date, timeZone: timeZone)
        let name = filled.isEmpty ? FileNamePattern.fill(defaultPattern, place, date: date, timeZone: timeZone) : filled
        let format = family == .postgres ? postgresFormat(in: options) : nil
        let ending = format == "custom" ? "dump" : format == "tar" ? "tar" : format == "directory" ? "" : gzip ? "sql.gz" : "sql"
        return ending.isEmpty ? name : "\(name).\(ending)"
    }

    // MARK: Commands

    /// Why this connection cannot be backed up or restored from here; `nil` when it can.
    public static func problem(with connection: SavedConnection) -> String? {
        guard DumpFamily(connection.driver) != nil else { return "\(connection.driver.displayName) has no backup tool here." }
        return nil
    }

    private static func address(_ connection: SavedConnection, _ family: DumpFamily) -> [String] {
        var out: [String] = []
        let host = connection.host.trimmingCharacters(in: .whitespaces)
        let port = connection.port.trimmingCharacters(in: .whitespaces)
        if family == .postgres {
            if !host.isEmpty { out.append("--host=\(host)") }
            if !port.isEmpty { out.append("--port=\(port)") }
            if !connection.user.isEmpty { out.append("--username=\(connection.user)") }
            // Never stop to ask for a password on a terminal that is not there.
            out.append("--no-password")
        } else {
            if connection.usesSocket {
                if !host.isEmpty { out.append("--socket=\(host)") }
            } else {
                out.append("--host=\(host.isEmpty ? "127.0.0.1" : host)")
                out.append("--port=\(port.isEmpty ? "3306" : port)")
                out.append("--protocol=TCP")
            }
            if !connection.user.isEmpty { out.append("--user=\(connection.user)") }
            if !connection.sslCAPath.isEmpty { out.append("--ssl-ca=\(connection.sslCAPath)") }
            if !connection.sslCertPath.isEmpty { out.append("--ssl-cert=\(connection.sslCertPath)") }
            if !connection.sslKeyPath.isEmpty { out.append("--ssl-key=\(connection.sslKeyPath)") }
        }
        return out
    }

    private static func environment(_ access: DumpAccess, _ family: DumpFamily) -> [String: String] {
        let connection = access.connection, password = access.password
        var out: [String: String] = [:]
        if family == .postgres {
            if !password.isEmpty { out["PGPASSWORD"] = password }
            let mode = connection.sslMode.lowercased()
            if ["disable", "allow", "prefer", "require", "verify-ca", "verify-full"].contains(mode) { out["PGSSLMODE"] = mode }
            if !connection.sslCAPath.isEmpty { out["PGSSLROOTCERT"] = connection.sslCAPath }
            if !connection.sslCertPath.isEmpty { out["PGSSLCERT"] = connection.sslCertPath }
            if !connection.sslKeyPath.isEmpty { out["PGSSLKEY"] = connection.sslKeyPath }
            // The name stays the server's own, so that its certificate can be checked.
            if access.tunnel != nil { out["PGHOSTADDR"] = "127.0.0.1" }
        } else if !password.isEmpty {
            out["MYSQL_PWD"] = password
        }
        return out
    }

    public static func backup(
        _ access: DumpAccess, database: String, tool: DumpTool, options: [String], gzip: Bool, output: String
    ) -> DumpInvocation {
        let connection = access.connection
        let family = tool.family
        var arguments = address(connection, family) + options
        // A custom or tar file is already packed, and a directory is not one file.
        let packs = gzip && (family == .mysql || postgresFormat(in: options) == nil)
        if family == .postgres {
            if !packs { arguments.append("--file=\(output)") }
            arguments.append("--dbname=\(database)")
        } else {
            if !packs { arguments.append("--result-file=\(output)") }
            arguments.append(database)
        }
        return DumpInvocation(
            executable: tool.dump, arguments: arguments, environment: environment(access, family),
            gzipTo: packs ? output : nil, outputFile: output
        )
    }

    public struct Refusal: Error, Equatable, LocalizedError {
        public var text: String
        public var errorDescription: String? { text }
    }

    public static func restore(
        _ access: DumpAccess, database: String, tool: DumpTool, options: [String], input: String, format: DumpFileFormat
    ) throws -> DumpInvocation {
        let connection = access.connection
        let family = tool.family
        let environment = environment(access, family)
        if format == .postgresCustom {
            guard family == .postgres else { throw Refusal(text: "This file is a PostgreSQL custom format dump. It cannot be restored into MySQL.") }
            guard let restore = tool.restore else { throw Refusal(text: "pg_restore was not found beside \(tool.dump).") }
            return DumpInvocation(
                executable: restore, arguments: address(connection, family) + ["--dbname=\(database)"] + options + [input], environment: environment
            )
        }
        guard let client = tool.client else {
            throw Refusal(text: "\(family == .postgres ? "psql" : "mysql") was not found beside \(tool.dump). It is needed to run a SQL file.")
        }
        // pg_restore's own options mean nothing to psql.
        let onlyRestore: Set<String> = ["--clean", "--if-exists", "--no-owner", "--no-privileges", "--verbose"]
        if family == .postgres {
            let arguments = address(connection, family) + ["--dbname=\(database)", "--set=ON_ERROR_STOP=1", "--quiet"]
                + options.filter { !onlyRestore.contains($0) }
            return DumpInvocation(executable: client, arguments: arguments, environment: environment, inputFile: input, unzips: format == .gzip)
        }
        return DumpInvocation(
            executable: client, arguments: address(connection, family) + options + [database], environment: environment, inputFile: input,
            unzips: format == .gzip
        )
    }
}

public struct DumpResult: Equatable, Sendable {
    public var status: Int32
    /// Why the run could not start at all.
    public var failure: String?

    public init(status: Int32, failure: String? = nil) {
        self.status = status
        self.failure = failure
    }

    public var succeeded: Bool { status == 0 && failure == nil }
}

/// Runs a dump or restore tool.
public protocol DumpRunning: Sendable {
    /// `onLog` gets what the tool writes to its error output, piece by piece.
    func run(_ invocation: DumpInvocation, onLog: @escaping @Sendable (String) -> Void) async -> DumpResult
    /// Stops the run in progress.
    func cancel()
}

/// Runs the tools as processes of this Mac.
public final class ProcessDumpRunner: DumpRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var current: Process?
    private var readingDone: CheckedContinuation<Void, Never>?
    private var readFinished = false

    public init() {}

    public func run(_ invocation: DumpInvocation, onLog: @escaping @Sendable (String) -> Void) async -> DumpResult {
        let process = Process()
        var environment = ProcessInfo.processInfo.environment
        environment.merge(invocation.environment) { _, new in new }
        var input: FileHandle?
        if invocation.gzipTo != nil || invocation.unzips {
            // A pipe needs a shell. The tool and its arguments are passed as words, never as text the shell reads.
            environment["TG_DUMP_FILE"] = invocation.gzipTo ?? invocation.inputFile ?? ""
            let pipeline = invocation.gzipTo != nil
                ? "\"$@\" | /usr/bin/gzip -c > \"$TG_DUMP_FILE\""
                : "/usr/bin/gzip -dc \"$TG_DUMP_FILE\" | \"$@\""
            // The pipeline runs in its own shell so that its status is the first failure in it, and so that Cancel can stop every part.
            let script = "( set -o pipefail; \(pipeline) ) & child=$!; "
                + "trap '/usr/bin/pkill -TERM -P $child; kill $child 2>/dev/null' TERM; wait $child"
            process.executableURL = URL(fileURLWithPath: "/bin/bash")
            process.arguments = ["-c", script, "tableglass", invocation.executable] + invocation.arguments
        } else {
            process.executableURL = URL(fileURLWithPath: invocation.executable)
            process.arguments = invocation.arguments
            if let path = invocation.inputFile {
                guard let handle = FileHandle(forReadingAtPath: path) else { return DumpResult(status: -1, failure: "\(path) could not be opened.") }
                input = handle
                process.standardInput = handle
            }
        }
        if input == nil { process.standardInput = FileHandle.nullDevice }
        process.environment = environment
        process.standardOutput = FileHandle.nullDevice
        let errors = Pipe()
        process.standardError = errors
        let status: Int32 = await withCheckedContinuation { continuation in
            process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
            do {
                try process.run()
                lock.withLock { current = process }
            } catch {
                process.terminationHandler = nil
                onLog("\(invocation.executable) could not be started: \(error.localizedDescription)\n")
                continuation.resume(returning: -1)
            }
            // This side's copy of the writing end is closed, so reading ends when the tool ends.
            try? errors.fileHandleForWriting.close()
            let reading = errors.fileHandleForReading
            Thread.detachNewThread {
                while true {
                    let data = reading.availableData
                    if data.isEmpty { break }
                    onLog(String(decoding: data, as: UTF8.self))
                }
                self.lock.withLock { self.readingDone?.resume(); self.readingDone = nil; self.readFinished = true }
            }
        }
        // Everything the tool said is passed on before the result is given.
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lock.withLock {
                if readFinished { continuation.resume() } else { readingDone = continuation }
            }
        }
        lock.withLock { current = nil; readFinished = false }
        try? input?.close()
        return DumpResult(status: status)
    }

    public func cancel() {
        lock.withLock { current }?.terminate()
    }
}
