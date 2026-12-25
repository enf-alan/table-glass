import Foundation
import Observation
import TableGlassCore

public enum BackupMode: Equatable, Sendable {
    case backup, restore
}

/// What the backup and restore windows need from the rest of the app.
public struct BackupServices: Sendable {
    public var databases: @Sendable (SavedConnection) async throws -> [String]
    public var createDatabase: @Sendable (SavedConnection, String) async throws -> Void
    /// How a tool reaches the server: the password, and a tunnel when the connection goes through SSH.
    public var access: @Sendable (SavedConnection) async throws -> DumpAccess
    /// The version and the tables of a database.
    public var facts: @Sendable (SavedConnection, String) async throws -> DatabaseFacts
    public var tools: @Sendable (DumpFamily) -> [DumpTool]
    public var runner: DumpRunning

    public init(
        databases: @escaping @Sendable (SavedConnection) async throws -> [String],
        createDatabase: @escaping @Sendable (SavedConnection, String) async throws -> Void,
        access: @escaping @Sendable (SavedConnection) async throws -> DumpAccess,
        facts: @escaping @Sendable (SavedConnection, String) async throws -> DatabaseFacts = { _, _ in DatabaseFacts() },
        tools: @escaping @Sendable (DumpFamily) -> [DumpTool],
        runner: DumpRunning
    ) {
        self.databases = databases
        self.createDatabase = createDatabase
        self.access = access
        self.facts = facts
        self.tools = tools
        self.runner = runner
    }
}

/// The window "Backup" or "Restore": pick a connection and a database, then run the dump tool.
@MainActor
@Observable
public final class BackupModel {
    public enum Phase: Equatable, Sendable {
        case idle, running
        case done(String)
        case failed(String)
    }

    public let mode: BackupMode
    @ObservationIgnored private let services: BackupServices
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored public var now: () -> Date = { Date() }

    public private(set) var connections: [SavedConnection]
    public var connectionSearch = ""
    public private(set) var connectionID: UUID?

    public private(set) var databases: [String] = []
    public var databaseSearch = ""
    public private(set) var database: String?
    public private(set) var isLoadingDatabases = false
    public private(set) var databaseProblem: String?
    /// The name typed for "New database"; `nil` while the field is hidden.
    public var newDatabaseName: String?

    public private(set) var tools: [DumpTool] = []
    public var toolID: String?
    public var options = "" { didSet { remember() } }
    public var gzip = false { didSet { remember() } }
    public var pattern = DumpPlan.defaultPattern { didSet { remember() } }

    /// The window "Customize file name", while it is open.
    public var nameEditor: FileNameEditor?

    /// The dump file picked for a restore that waits for its "are you sure".
    public var pendingRestore: URL?
    public private(set) var phase: Phase = .idle
    public private(set) var log = ""
    /// The file of the last backup that worked.
    public private(set) var lastFile: URL?
    @ObservationIgnored private var cancelled = false
    @ObservationIgnored private var isRestoringSettings = false

    public init(mode: BackupMode, connections: [SavedConnection], services: BackupServices, defaults: UserDefaults = .standard) {
        self.mode = mode
        self.services = services
        self.defaults = defaults
        self.connections = connections.filter { DumpFamily($0.driver) != nil }
    }

    // MARK: What is shown

    public var title: String { mode == .backup ? "Backup" : "Restore" }

    public var visibleConnections: [SavedConnection] {
        let query = connectionSearch.trimmingCharacters(in: .whitespaces)
        return query.isEmpty ? connections : connections.filter {
            $0.title.localizedCaseInsensitiveContains(query) || $0.subtitle.localizedCaseInsensitiveContains(query)
        }
    }

    public var visibleDatabases: [String] {
        let query = databaseSearch.trimmingCharacters(in: .whitespaces)
        return query.isEmpty ? databases : databases.filter { $0.localizedCaseInsensitiveContains(query) }
    }

    public var connection: SavedConnection? { connections.first { $0.id == connectionID } }
    public var family: DumpFamily? { connection.flatMap { DumpFamily($0.driver) } }
    public var tool: DumpTool? { tools.first { $0.id == toolID } }
    public var isRunning: Bool { phase == .running }

    public var optionWords: [String] { DumpPlan.splitOptions(options) }

    public var offeredOptions: [(option: String, about: String)] {
        guard let family else { return [] }
        let all = mode == .backup ? DumpPlan.backupOptions(family) : DumpPlan.restoreOptions(family)
        let used = Set(optionWords)
        return all.filter { !used.contains($0.option) }
    }

    /// The custom format packs the file itself; gzip on top of it is advised against.
    public var gzipAdvice: String? {
        guard mode == .backup, family == .postgres else { return nil }
        if let format = DumpPlan.postgresFormat(in: optionWords) {
            return "The \(format) format is not packed again with gzip."
        }
        return gzip ? "pg_dump has its own packed format: the option --format=custom makes a smaller file that pg_restore can read in parts." : nil
    }

    private var place: FileNamePattern.Place {
        FileNamePattern.Place(connection: connection?.title ?? "connection", database: database ?? "database", tag: connection?.tag ?? "")
    }

    public func customizeName() {
        nameEditor = FileNameEditor(pattern: pattern, standard: DumpPlan.defaultPattern, place: place, hasTable: false, folders: false)
    }

    public func finishName(_ new: String?) {
        nameEditor = nil
        if let new { pattern = new }
    }

    /// The name the backup file gets.
    public var fileName: String {
        DumpPlan.fileName(
            pattern: pattern, place: place, date: now(),
            family: family ?? .postgres, options: optionWords, gzip: gzip
        )
    }

    /// Why the start button is off; `nil` when it can be pressed.
    public var startProblem: String? {
        guard let connection else { return "Pick a connection" }
        if let wrong = DumpPlan.problem(with: connection) { return wrong }
        guard let family else { return "Pick a connection" }
        if tools.isEmpty { return "No \(family.dumpName) was found on this Mac. Install it with: \(family.installHint)" }
        if tool == nil { return "Choose a version" }
        if database == nil { return isLoadingDatabases ? "Reading the databases..." : "Pick a database" }
        return nil
    }

    public var canStart: Bool { startProblem == nil && !isRunning }

    // MARK: Picking

    public func pickConnection(_ id: UUID?) async {
        guard !isRunning, connectionID != id || databases.isEmpty else { return }
        connectionID = id
        database = nil
        databases = []
        databaseSearch = ""
        databaseProblem = nil
        newDatabaseName = nil
        phase = .idle
        log = ""
        guard let connection, let family else {
            tools = []
            toolID = nil
            return
        }
        restoreSettings(family)
        tools = services.tools(family)
        toolID = tools.first?.id
        await loadDatabases(preferring: connection.database)
    }

    public func loadDatabases(preferring name: String? = nil) async {
        guard let connection, DumpPlan.problem(with: connection) == nil else { return }
        isLoadingDatabases = true
        defer { isLoadingDatabases = false }
        do {
            let names = try await services.databases(connection)
            guard connection.id == connectionID else { return }
            databases = names
            databaseProblem = nil
            let wanted = name ?? database
            database = names.first { $0 == wanted } ?? (names.count == 1 ? names.first : nil)
        } catch {
            guard connection.id == connectionID else { return }
            databases = []
            database = nil
            databaseProblem = "The databases could not be read. \(error.localizedDescription)"
        }
    }

    public func pickDatabase(_ name: String) {
        guard !isRunning else { return }
        database = name
        if phase != .running { phase = .idle }
    }

    /// "Add option...": the option goes to the end of the field.
    public func addOption(_ option: String) {
        guard !optionWords.contains(option) else { return }
        options = (optionWords + [option]).joined(separator: " ")
    }

    // MARK: Settings that are remembered for each family

    private func key(_ name: String, _ family: DumpFamily) -> String { "backup.\(mode == .backup ? "backup" : "restore").\(name).\(family.rawValue)" }

    private func restoreSettings(_ family: DumpFamily) {
        isRestoringSettings = true
        defer { isRestoringSettings = false }
        options = defaults.string(forKey: key("options", family)) ?? (mode == .backup ? DumpPlan.defaultBackupOptions(family) : "")
        gzip = defaults.bool(forKey: key("gzip", family))
        pattern = defaults.string(forKey: key("pattern", family)) ?? DumpPlan.defaultPattern
    }

    private func remember() {
        guard !isRestoringSettings, let family else { return }
        defaults.set(options, forKey: key("options", family))
        defaults.set(gzip, forKey: key("gzip", family))
        defaults.set(pattern, forKey: key("pattern", family))
    }

    // MARK: New database (restore)

    public func createDatabase() async {
        guard let connection, let typed = newDatabaseName else { return }
        let name = typed.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else {
            databaseProblem = "The new database needs a name."
            return
        }
        guard !databases.contains(name) else {
            databaseProblem = "There is already a database named \(name)."
            return
        }
        do {
            try await services.createDatabase(connection, name)
            newDatabaseName = nil
            await loadDatabases(preferring: name)
        } catch {
            databaseProblem = "\(name) could not be created. \(error.localizedDescription)"
        }
    }

    // MARK: Running

    private func append(_ text: String) {
        log += text
        // The log is for reading the end of a run, not all of a long one.
        if log.count > 200_000 { log = String(log.suffix(150_000)) }
    }

    /// The line that says what went wrong: the last one that names an error, else the last one.
    private func lastLine() -> String {
        let lines = log.split(whereSeparator: \.isNewline).map(String.init).filter { !$0.hasPrefix("$ ") && !$0.contains("hint:") }
        return lines.last { $0.localizedCaseInsensitiveContains("error") } ?? lines.last ?? ""
    }

    /// "Start backup...": writes the dump to `url`.
    public func backup(to url: URL) async {
        guard canStart, let connection, let database, let tool else { return }
        phase = .running
        log = ""
        cancelled = false
        lastFile = nil
        let invocation: DumpInvocation
        // A tunnel stays open until the tool has ended.
        var tunnel: LocalTunnel?
        defer { tunnel?.close() }
        do {
            let access = try await services.access(connection)
            tunnel = access.tunnel
            invocation = DumpPlan.backup(access, database: database, tool: tool, options: optionWords, gzip: gzip, output: url.path)
        } catch {
            phase = .failed("The server could not be reached. \(error.localizedDescription)")
            return
        }
        append("$ \(invocation.display)\n")
        let started = now()
        let result = await services.runner.run(invocation) { [weak self] text in
            Task { @MainActor in self?.append(text) }
        }
        // What the tool wrote last reaches the log before the result is judged.
        await Task.yield()
        if result.succeeded {
            lastFile = url
            let size = ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value
            let sizeText = size.map { " (\(ByteCountFormatter.string(fromByteCount: $0, countStyle: .file)))" } ?? ""
            let seconds = max(0, now().timeIntervalSince(started))
            phase = .done("\(database) was saved to \(url.lastPathComponent)\(sizeText) in \(String(format: "%.1f", seconds)) s.")
        } else {
            // Half a backup is not left behind as if it were one.
            try? FileManager.default.removeItem(at: url)
            phase = .failed(cancelled ? "The backup was stopped. No file was kept." : failureText(result, what: "The backup"))
        }
    }

    /// "Start restore...": runs the dump at `url` against the picked database.
    public func restore(from url: URL) async {
        guard canStart, let connection, let database, let tool else { return }
        phase = .running
        log = ""
        cancelled = false
        let invocation: DumpInvocation
        // A tunnel stays open until the tool has ended.
        var tunnel: LocalTunnel?
        defer { tunnel?.close() }
        do {
            let access = try await services.access(connection)
            tunnel = access.tunnel
            invocation = try DumpPlan.restore(
                access, database: database, tool: tool, options: optionWords, input: url.path, format: DumpFileFormat.of(file: url)
            )
        } catch let refusal as DumpPlan.Refusal {
            phase = .failed(refusal.text)
            return
        } catch {
            phase = .failed("The server could not be reached. \(error.localizedDescription)")
            return
        }
        append("$ \(invocation.display)\n")
        let started = now()
        let result = await services.runner.run(invocation) { [weak self] text in
            Task { @MainActor in self?.append(text) }
        }
        await Task.yield()
        if result.succeeded {
            let seconds = max(0, now().timeIntervalSince(started))
            phase = .done("\(url.lastPathComponent) was restored into \(database) in \(String(format: "%.1f", seconds)) s.")
        } else {
            phase = .failed(cancelled
                ? "The restore was stopped. What ran before the stop stays in \(database)."
                : failureText(result, what: "The restore") + " What ran before the error stays in \(database).")
        }
    }

    private func failureText(_ result: DumpResult, what: String) -> String {
        if let failure = result.failure { return "\(what) could not start. \(failure)" }
        let line = lastLine()
        let reason = line.isEmpty ? "The tool ended with status \(result.status)." : line
        return "\(what) failed. \(reason)" + (reason.hasSuffix(".") ? "" : ".")
    }

    public func cancel() {
        guard isRunning else { return }
        cancelled = true
        services.runner.cancel()
    }
}
