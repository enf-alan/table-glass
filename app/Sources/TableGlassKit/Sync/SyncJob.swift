import Foundation

/// One end of a sync: a server, or a folder with dump files.
public enum SyncPlace: Equatable, Sendable {
    case connection(SavedConnection)
    case folder(URL)

    var connection: SavedConnection? { if case .connection(let connection) = self { connection } else { nil } }
    var title: String {
        switch self {
        case .connection(let connection): connection.title
        case .folder(let url): url.lastPathComponent
        }
    }
}

/// How the dump is made ("Options..."); remembered for each family.
public struct SyncOptions: Codable, Equatable, Sendable {
    /// PostgreSQL: pack the dump file.
    public var compresses = true
    /// MySQL: lock the tables instead of reading one consistent snapshot.
    public var locksTables = false
    public var routines = true
    public var events = false
    public var hexBinary = false
    public var flags: [String] = []

    public init() {}

    /// Flags that say where the dump comes from, goes to or how it is written: the app sets these itself.
    static func isRefused(_ flag: String, _ family: DumpFamily) -> Bool {
        let name = String(flag.split(separator: "=", maxSplits: 1).first ?? "")
        let common: Set<String> = ["--host", "--port", "--user", "--username", "--password", "--socket", "--protocol", "--result-file", "--file", "--format", "--dbname", "--databases", "--all-databases", "--tab"]
        if common.contains(name) { return true }
        // Short forms, also with their value attached: -hserver, -Fc.
        let short: [Character] = family == .postgres ? ["h", "p", "U", "W", "w", "f", "F", "d"] : ["h", "P", "u", "p", "S", "r", "B", "A", "T"]
        let letters = Array(flag)
        return letters.count >= 2 && letters[0] == "-" && letters[1] != "-" && short.contains(letters[1])
    }

    func arguments(_ family: DumpFamily, tool: DumpTool, source: DatabaseFacts) -> [String] {
        let own = flags.filter { !Self.isRefused($0, family) }
        if family == .postgres { return ["--format=custom"] + (compresses ? [] : ["--compress=0"]) + own }
        var out = [locksTables ? "--lock-tables" : "--single-transaction", "--no-tablespaces", "--default-character-set=utf8mb4"]
        if locksTables { out.append("--skip-single-transaction") }
        if routines { out.append("--routines") } else { out.append("--skip-triggers") }
        if events { out.append("--events") }
        if hexBinary { out.append("--hex-blob") }
        let mariaTool = tool.version.localizedCaseInsensitiveContains("mariadb") || (tool.dump as NSString).lastPathComponent == "mariadb-dump"
        if !mariaTool {
            out.append("--set-gtid-purged=OFF")
            // MySQL 8's tool asks for a table that older servers and MariaDB do not have.
            if source.isMariaDB || (source.major ?? 8) < 8 { out.append("--column-statistics=0") }
        }
        return out + own
    }
}

/// One database to copy.
public struct SyncUnit: Equatable, Sendable {
    /// The name in the source, for the log.
    public var source: String
    /// Only these tables; `nil` for the whole database.
    public var tables: [DatabaseFacts.Table]?
    /// The dump file, when the source is a folder.
    public var file: URL?
    /// The database, or the file name, to write.
    public var target: String
    /// The target database is not there yet.
    public var creates = false
}

/// Copies databases with the dump tools. The window and the scheduled tasks both use it.
public struct SyncJob: Sendable {
    public struct Failure: LocalizedError, Equatable {
        public var text: String
        /// What the target held before, when it was changed and could be put back.
        public var backup: URL?
        public var backupDatabase: String?
        public var errorDescription: String? { text }
    }

    public enum Stage: String, CaseIterable, Sendable { case prepare = "Prepare", dump = "Dump", transfer = "Transfer", restore = "Restore", save = "Save", done = "Done" }

    public var from: SyncPlace
    public var to: SyncPlace
    public var family: DumpFamily
    public var units: [SyncUnit]
    public var options = SyncOptions()
    /// Options of one database, where they differ.
    public var ownOptions: [String: SyncOptions] = [:]
    public var gzip = false
    /// MySQL has no transaction around a restore, so what is there is saved first.
    public var backsUpTarget = true
    public var services: BackupServices
    /// Where a backup of the target stays when the restore failed.
    public var backupFolder: URL

    /// Reads the versions, then copies one database after the other; the first problem ends it.
    /// Returns the files it wrote.
    @discardableResult
    public func run(stage: @escaping @Sendable (Stage) -> Void, log: @escaping @Sendable (String) -> Void) async throws -> [URL] {
        stage(.prepare)
        // The Mac stays awake, and the app is not slowed down behind other windows.
        let awake = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Copying a database")
        defer { ProcessInfo.processInfo.endActivity(awake) }
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("tg-sync-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: work) }
        let tools = services.tools(family)
        guard !tools.isEmpty else { throw Failure(text: "No \(family.dumpName) was found on this Mac. Install it with: \(family.installHint)") }
        var saved: [URL] = []
        for unit in units {
            try Task.checkCancellation()
            log("-- \(unit.source)\(unit.tables.map { " (\($0.count) table\($0.count == 1 ? "" : "s"))" } ?? "") to \(unit.target)\n")
            var dump: URL
            var sourceFacts = DatabaseFacts()
            if let file = unit.file {
                dump = file
            } else {
                guard let source = from.connection else { throw Failure(text: "Pick what to copy from.") }
                sourceFacts = try await services.facts(source, unit.source)
                let tool = try Self.tool(tools, for: sourceFacts, family)
                let access = try await services.access(source)
                defer { access.tunnel?.close() }
                if case .folder(let folder) = to {
                    dump = Self.free(unit.target, in: folder)
                } else {
                    dump = work.appendingPathComponent(family == .postgres ? "copy.dump" : "copy.sql")
                }
                stage(.dump)
                var arguments = (ownOptions[unit.source] ?? options).arguments(family, tool: tool, source: sourceFacts)
                var invocation: DumpInvocation
                if family == .postgres {
                    arguments += (unit.tables ?? []).map { "--table=\(Self.pattern($0))" }
                    invocation = DumpPlan.backup(access, database: unit.source, tool: tool, options: arguments, gzip: false, output: dump.path)
                } else {
                    invocation = DumpPlan.backup(access, database: unit.source, tool: tool, options: arguments, gzip: gzip && to.connection == nil, output: dump.path)
                    // The tables come after the database.
                    invocation.arguments += (unit.tables ?? []).map(\.name)
                }
                do { try await run(invocation, "The dump of \(unit.source)", log) } catch {
                    try? FileManager.default.removeItem(at: dump)
                    throw error
                }
            }
            if case .folder = to {
                stage(.save)
                saved.append(dump)
                log("Saved \(dump.lastPathComponent)\n")
                continue
            }
            guard let target = to.connection else { continue }
            try await restore(dump, unit: unit, into: target, source: sourceFacts, tools: tools, work: work, stage: stage, log: log)
        }
        stage(.done)
        return saved
    }

    private func restore(
        _ dump: URL, unit: SyncUnit, into target: SavedConnection, source: DatabaseFacts, tools: [DumpTool], work: URL,
        stage: @Sendable (Stage) -> Void, log: @escaping @Sendable (String) -> Void
    ) async throws {
        stage(.transfer)
        let isNew = unit.creates ? !(try await services.databases(target)).contains(unit.target) : false
        if isNew {
            log("Creating the database \(unit.target)\n")
            try await services.createDatabase(target, unit.target)
        }
        let facts = try await services.facts(target, unit.target)
        if family == .postgres, let new = source.major, let old = facts.major, old < new {
            throw Failure(text: "\(target.title) runs \(facts.version), older than \(source.version). A newer database cannot be copied to an older server.")
        }
        // The tool that wrote the dump also reads it.
        let tool = try Self.tool(tools, for: source.version.isEmpty ? facts : source, family)
        let access = try await services.access(target)
        defer { access.tunnel?.close() }
        var backup: URL?
        if family == .mysql, backsUpTarget, !isNew, !facts.tables.isEmpty {
            try FileManager.default.createDirectory(at: backupFolder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let file = Self.free("\(unit.target) before sync.sql", in: backupFolder)
            log("Backing up \(unit.target) first\n")
            let own = try Self.tool(tools, for: facts, family)
            try await run(DumpPlan.backup(access, database: unit.target, tool: own, options: SyncOptions().arguments(family, tool: own, source: facts), gzip: false, output: file.path), "The backup of \(unit.target)", log)
            backup = file
        }
        stage(.restore)
        do {
            let format = DumpFileFormat.of(file: dump)
            if family == .postgres {
                try await restorePostgres(dump, format: format, access: access, database: unit.target, tool: tool, facts: facts, work: work, log: log)
            } else {
                let script = try await mysqlScript(dump, format: format, source: source, target: facts, work: work, log: log)
                let sql = script == dump ? format : .sql
                try await run(DumpPlan.restore(access, database: unit.target, tool: tool, options: ["--default-character-set=utf8mb4"], input: script.path, format: sql), "The restore into \(unit.target)", log)
            }
        } catch {
            let text = error is CancellationError ? "The sync was stopped." : error.localizedDescription
            throw Failure(text: text + (family == .mysql ? "" : isNew ? " The new database \(unit.target) is empty." : " \(unit.target) is as it was before."), backup: backup, backupDatabase: backup == nil ? nil : unit.target)
        }
        if let backup { try? FileManager.default.removeItem(at: backup) }
    }

    /// Puts back what a target held before a sync that failed.
    func putBack(_ backup: URL, into database: String, log: @escaping @Sendable (String) -> Void) async throws {
        guard let target = to.connection else { return }
        let facts = try await services.facts(target, database)
        let tool = try Self.tool(services.tools(family), for: facts, family)
        let access = try await services.access(target)
        defer { access.tunnel?.close() }
        try await run(DumpPlan.restore(access, database: database, tool: tool, options: ["--default-character-set=utf8mb4"], input: backup.path, format: .sql), "The restore of the backup", log)
        try? FileManager.default.removeItem(at: backup)
    }

    /// The dump becomes a script that runs in one transaction: everything arrives, or nothing changes.
    private func restorePostgres(
        _ dump: URL, format: DumpFileFormat, access: DumpAccess, database: String, tool: DumpTool, facts: DatabaseFacts, work: URL,
        log: @escaping @Sendable (String) -> Void
    ) async throws {
        guard format == .postgresCustom || dump.pathExtension == "tar" else {
            throw Failure(text: "\(dump.lastPathComponent) is a plain SQL file. Run it with File > Import > From SQL Dump...")
        }
        guard let restore = tool.restore, tool.client != nil else { throw Failure(text: "pg_restore and psql were not found beside \(tool.dump).") }
        let raw = work.appendingPathComponent("restore-raw.sql"), script = work.appendingPathComponent("restore.sql")
        defer { for file in [raw, script] { try? FileManager.default.removeItem(at: file) } }
        try await run(
            DumpInvocation(executable: restore, arguments: ["--clean", "--if-exists", "--no-owner", "--no-privileges", "--file=\(raw.path)", dump.path], environment: [:]),
            "Reading \(dump.lastPathComponent)", log
        )
        // Tools from 17 on write a setting that older servers do not know.
        let old = (facts.major ?? 99) < 17
        try DumpText.rewrite(raw, to: script) { line, number in
            old && number < 60 && line == "SET transaction_timeout = 0;" ? nil : line
        }
        do {
            try await run(try DumpPlan.restore(access, database: database, tool: tool, options: ["--single-transaction"], input: script.path, format: .sql), "The restore into \(database)", log)
        } catch let failure as Failure where failure.text.contains("depend") {
            throw Failure(text: failure.text + " Something else in \(database) needs a table that would be replaced. Tick that table too, or copy the whole database.")
        }
    }

    /// MySQL and MariaDB differ in a few names; everything outside the rows is put in the words of the target.
    private func mysqlScript(_ dump: URL, format: DumpFileFormat, source: DatabaseFacts, target: DatabaseFacts, work: URL, log: @escaping @Sendable (String) -> Void) async throws -> URL {
        // From a file the other side is not known: what the target cannot read is replaced anyway.
        guard source.version.isEmpty || source.isMariaDB != target.isMariaDB else { return dump }
        var plain = dump
        if format == .gzip {
            plain = work.appendingPathComponent("unpacked.sql")
            let result = try await LocalCommand.run("/bin/bash", ["-c", "/usr/bin/gzip -dc \"$1\" > \"$2\"", "tableglass", dump.path, plain.path], timeout: 3600)
            guard result.status == 0 else { throw Failure(text: "\(dump.lastPathComponent) could not be unpacked. \(result.errors)") }
        }
        let script = work.appendingPathComponent("restore.sql")
        let toMaria = target.isMariaDB
        try DumpText.rewrite(plain, to: script) { line, number in DumpText.translate(line, number: number, toMariaDB: toMaria) }
        return script
    }

    private func run(_ invocation: DumpInvocation, _ what: String, _ log: @escaping @Sendable (String) -> Void) async throws {
        try Task.checkCancellation()
        // The folder of this run says nothing to the reader.
        log("$ " + invocation.display.replacingOccurrences(of: #"[^\s='"]*/tg-sync-[0-9A-F-]+/"#, with: "", options: .regularExpression) + "\n")
        let heard = Heard()
        let result = await withTaskCancellationHandler {
            await services.runner.run(invocation) { text in
                heard.add(text)
                log(text)
            }
        } onCancel: { services.runner.cancel() }
        try Task.checkCancellation()
        guard !result.succeeded else { return }
        let lines = heard.text.split(whereSeparator: \.isNewline).map(String.init).filter { !$0.contains("hint:") }
        let reason = result.failure ?? lines.first { $0.localizedCaseInsensitiveContains("error") } ?? lines.last ?? "The tool ended with status \(result.status)"
        throw Failure(text: "\(what) failed. \(reason)" + (reason.hasSuffix(".") ? "" : "."))
    }

    private final class Heard: @unchecked Sendable {
        private let lock = NSLock()
        private var kept = ""
        func add(_ text: String) { lock.withLock { if kept.count < 20_000 { kept += text } } }
        var text: String { lock.withLock { kept } }
    }

    // MARK: Small rules

    /// pg_dump reads servers up to its own version, so the oldest one that is new enough is taken.
    static func tool(_ tools: [DumpTool], for facts: DatabaseFacts, _ family: DumpFamily) throws -> DumpTool {
        func major(_ tool: DumpTool) -> Int { Int(tool.version.prefix { $0.isNumber }) ?? 0 }
        guard family == .postgres, let server = facts.major else {
            // A server's own kind of tool knows it best.
            let same = tools.first { ($0.version.localizedCaseInsensitiveContains("mariadb") || $0.dump.hasSuffix("mariadb-dump")) == facts.isMariaDB }
            guard let tool = same ?? tools.first else { throw Failure(text: "No dump tool was found.") }
            return tool
        }
        let fitting = tools.filter { major($0) >= server }.min { major($0) < major($1) }
        guard let fitting else {
            let newest = tools.map(major).max() ?? 0
            throw Failure(text: "The server is \(facts.version), but the newest pg_dump on this Mac is \(newest). Update it with: \(family.installHint)")
        }
        return fitting
    }

    /// The table as pg_dump's --table wants it: exactly this name, also with capitals and signs.
    static func pattern(_ table: DatabaseFacts.Table) -> String {
        func quoted(_ name: String) -> String { "\"\(name.replacingOccurrences(of: "\"", with: "\"\""))\"" }
        return "\(quoted(table.schema)).\(quoted(table.name))"
    }

    /// The name, or with _2, _3... when it is taken: a file is never written over.
    static func free(_ name: String, in folder: URL) -> URL {
        let first = folder.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: first.path) else { return first }
        let ending = name.hasSuffix(".sql.gz") ? "sql.gz" : (name as NSString).pathExtension
        let stem = ending.isEmpty ? name : String(name.dropLast(ending.count + 1))
        for number in 2... {
            let url = folder.appendingPathComponent("\(stem)_\(number)\(ending.isEmpty ? "" : ".\(ending)")")
            if !FileManager.default.fileExists(atPath: url.path) { return url }
        }
        return first
    }

    static func fileName(_ stem: String, _ family: DumpFamily, gzip: Bool) -> String {
        "\(stem).\(family == .postgres ? "dump" : gzip ? "sql.gz" : "sql")"
    }

    /// The dump files of a folder that can be copied to a server, the newest first.
    static func files(in folder: URL) -> [URL] {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .isRegularFileKey]
        let all = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])) ?? []
        return all.filter { family(of: $0) != nil }
            .map { ($0, (try? $0.resourceValues(forKeys: keys))?.contentModificationDate ?? .distantPast) }
            .sorted { $0.1 > $1.1 }.map(\.0)
    }

    static func family(of file: URL) -> DumpFamily? {
        let name = file.lastPathComponent.lowercased()
        if name.hasSuffix(".dump") || name.hasSuffix(".tar") { return .postgres }
        return name.hasSuffix(".sql") || name.hasSuffix(".sql.gz") ? .mysql : nil
    }
}

enum DumpText {
    /// Copies a script line by line, whatever its size; `change` gives the new line, or `nil` to leave it out.
    static func rewrite(_ source: URL, to target: URL, change: (String, Int) -> String?) throws {
        FileManager.default.createFile(atPath: target.path, contents: nil, attributes: [.posixPermissions: 0o600])
        let input = try FileHandle(forReadingFrom: source), output = try FileHandle(forWritingTo: target)
        defer { try? input.close(); try? output.close() }
        var rest = Data(), number = 0
        func pass(_ line: Data, ends: Bool) throws {
            number += 1
            // Rows, and text that is not UTF-8, go through untouched.
            guard line.count < 100_000, let text = String(data: line, encoding: .utf8) else {
                return try output.write(contentsOf: ends ? line + [10] : line)
            }
            if let new = change(text, number) { try output.write(contentsOf: Data((ends ? new + "\n" : new).utf8)) }
        }
        while let chunk = try input.read(upToCount: 1 << 20), !chunk.isEmpty {
            rest.append(chunk)
            var start = rest.startIndex
            while let end = rest[start...].firstIndex(of: 10) {
                try pass(rest[start..<end], ends: true)
                start = rest.index(after: end)
            }
            rest = Data(rest[start...])
        }
        if !rest.isEmpty { try pass(rest, ends: false) }
    }

    /// A line of a mysqldump script for the other of MySQL and MariaDB.
    static func translate(_ line: String, number: Int, toMariaDB: Bool) -> String? {
        if line.hasPrefix("INSERT ") || line.hasPrefix("REPLACE ") { return line }
        if toMariaDB { return line.replacingOccurrences(of: #"utf8mb4_0900_\w+"#, with: "utf8mb4_unicode_ci", options: .regularExpression) }
        // MariaDB's first line, which only its own client understands.
        if number == 1, line.hasPrefix("/*M!") { return nil }
        return line.replacingOccurrences(of: #"\b(utf8mb4_)?uca1400_\w+"#, with: "utf8mb4_0900_ai_ci", options: .regularExpression)
    }
}
