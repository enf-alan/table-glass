import Foundation
import Observation

/// The window "Sync Database".
@MainActor
@Observable
public final class SyncModel {
    public enum Phase: Equatable, Sendable {
        case idle, planning, running
        case done(String)
        case failed(String)
    }
    public enum SideName: String, Sendable { case from, to }

    /// One of the two sides, with what is on it.
    public struct Side {
        public var place: SyncPlace?
        public var databases: [String] = []
        public var files: [URL] = []
        public var isLoading = false
        public var problem: String?
        public var search = ""
        public var isPicking = false
        public var pickerSearch = ""
        /// Counts the choices, so that a slow answer of an earlier one is not shown.
        var turn = 0
    }

    public private(set) var connections: [SavedConnection]
    @ObservationIgnored private let services: BackupServices
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let password: (SavedConnection) -> String?
    @ObservationIgnored private let backupFolder: URL
    @ObservationIgnored var makeTask: ((ScheduledTask) -> Void)?
    /// Called at the end of a run, for the notification.
    @ObservationIgnored var onEnd: (_ title: String, _ text: String) -> Void = { _, _ in }

    public var from = Side()
    public var to = Side()
    public private(set) var ticked: [String] = []
    /// Only some tables of a database are copied.
    public private(set) var someTables: [String: Set<DatabaseFacts.Table>] = [:]
    public private(set) var open: Set<String> = []
    public private(set) var tables: [String: [DatabaseFacts.Table]] = [:]
    /// The database to write when one is ticked.
    public var target: String?
    public private(set) var newDatabases: [String] = []
    public var newName: String?
    /// Names of the files, or of the databases with "Keep Both", that differ from the usual ones.
    public private(set) var renames: [String: String] = [:]
    public var renaming: String?
    public var renameText = ""

    public var options: [DumpFamily: SyncOptions] = [:]
    public private(set) var ownOptions: [String: SyncOptions] = [:]
    public var optionsFor: String?
    public var optionsAll = true
    public var flagText = ""
    public private(set) var flagProblem: String?
    public var gzip = false
    public var backsUpTarget = true

    /// Whether the dump tools are on this Mac; asked once, since the tools are run for it.
    public private(set) var hasTools: [DumpFamily: Bool] = [:]
    public private(set) var phase = Phase.idle
    public private(set) var stage = SyncJob.Stage.prepare
    public private(set) var log = ""
    public private(set) var plan: SyncPlan?
    public var showsPlan = false
    public var showsProgress = false
    public private(set) var duplicates: [String] = []
    public var askedPassword = ""
    public private(set) var passwordProblem: String?
    public private(set) var rescue: SyncJob.Failure?
    public var asksToStop = false
    public private(set) var savedFiles: [URL] = []
    @ObservationIgnored private var job: SyncJob?
    @ObservationIgnored private var running: Task<Void, Never>?

    public init(
        connections: [SavedConnection], services: BackupServices, backupFolder: URL, defaults: UserDefaults = .standard,
        password: @escaping (SavedConnection) -> String? = { _ in nil }
    ) {
        self.connections = connections.filter { DumpFamily($0.driver) != nil }
        self.services = services
        self.backupFolder = backupFolder
        self.defaults = defaults
        self.password = password
        for family in [DumpFamily.postgres, .mysql] {
            let kept = defaults.data(forKey: Self.key(family)).flatMap { try? JSONDecoder().decode(SyncOptions.self, from: $0) }
            options[family] = kept ?? SyncOptions()
        }
    }

    private static func key(_ family: DumpFamily) -> String { "sync.options.\(family.rawValue)" }

    // MARK: The two sides

    public var family: DumpFamily? {
        if let connection = from.place?.connection ?? to.place?.connection { return DumpFamily(connection.driver) }
        return ticked.lazy.compactMap { name in self.from.files.first { $0.lastPathComponent == name }.flatMap(SyncJob.family) }.first
    }
    public var isRunning: Bool { phase == .running }
    public var isBusy: Bool { phase == .running || phase == .planning }

    /// The connections a side offers: of the same family as the other side.
    public func choices(_ side: SideName) -> [SavedConnection] {
        let other = side == .from ? to.place?.connection : from.place?.connection
        let search = (side == .from ? from : to).pickerSearch
        return connections.filter {
            (other == nil || DumpFamily($0.driver) == DumpFamily(other!.driver))
                && (search.isEmpty || $0.title.localizedCaseInsensitiveContains(search))
        }
    }

    public func pick(_ connection: SavedConnection, _ side: SideName) async {
        await set(.connection(connection), side)
    }

    /// A folder, or files of one folder, which are ticked.
    public func pick(folder: URL, files: [URL] = [], _ side: SideName) async {
        let other = side == .from ? to.place : from.place
        if case .folder = other {
            if side == .from { from.problem = "Only one side can be a folder." } else { to.problem = "Only one side can be a folder." }
            return
        }
        await set(.folder(folder), side)
        if side == .from { ticked = files.isEmpty ? Array(shownSources.prefix(1)) : files.map(\.lastPathComponent).filter(shownSources.contains) }
    }

    private func lookForTools() async {
        guard let family, hasTools[family] == nil else { return }
        let find = services.tools
        hasTools[family] = await Task.detached { !find(family).isEmpty }.value
    }

    private func set(_ place: SyncPlace, _ side: SideName) async {
        settle()
        defer { Task { await lookForTools() } }
        if side == .from {
            let turn = from.turn + 1
            from = Side(place: place, isLoading: place.connection != nil, turn: turn)
            ticked = []; someTables = [:]; open = []; tables = [:]; renames = [:]; ownOptions = [:]
        } else {
            let turn = to.turn + 1
            to = Side(place: place, isLoading: place.connection != nil, turn: turn)
            target = nil; newDatabases = []; newName = nil; renames = [:]
        }
        let turn = (side == .from ? from : to).turn
        switch place {
        case .folder(let folder):
            if side == .from { from.files = SyncJob.files(in: folder) }
        case .connection(let connection):
            var names: [String] = [], problem: String?
            do { names = try await services.databases(connection) } catch { problem = error.localizedDescription }
            if DumpFamily(connection.driver) == .mysql { names.removeAll { ["information_schema", "performance_schema", "mysql", "sys"].contains($0.lowercased()) } }
            guard (side == .from ? from : to).turn == turn else { return }
            if side == .from {
                from.databases = names; from.problem = problem; from.isLoading = false
                if names.contains(connection.database) { ticked = [connection.database] }
            } else {
                to.databases = names; to.problem = problem; to.isLoading = false
            }
        }
    }

    /// The names on the left: databases, or files the other side can read.
    public var allSources: [String] {
        guard case .folder = from.place else { return from.databases }
        let wanted = to.place?.connection.flatMap { DumpFamily($0.driver) }
        return from.files.filter { wanted == nil || SyncJob.family(of: $0) == wanted }.map(\.lastPathComponent)
    }
    public var shownSources: [String] { allSources.filter { from.search.isEmpty || $0.localizedCaseInsensitiveContains(from.search) } }
    public var shownTargets: [String] { (to.databases + newDatabases).filter { to.search.isEmpty || $0.localizedCaseInsensitiveContains(to.search) } }

    public func toggle(_ name: String) {
        settle()
        someTables[name] = nil
        if let index = ticked.firstIndex(of: name) { ticked.remove(at: index) } else { ticked = allSources.filter { ticked.contains($0) || $0 == name } }
    }

    /// Shows the tables of a database, to tick only some.
    public func expand(_ name: String) async {
        guard let connection = from.place?.connection else { return }
        if open.remove(name) != nil { return }
        open.insert(name)
        guard tables[name] == nil else { return }
        let turn = from.turn
        do {
            let found = try await services.facts(connection, name).tables
            if from.turn == turn { tables[name] = found }
        } catch {
            if from.turn == turn { from.problem = "The tables of \(name) could not be read. \(error.localizedDescription)"; open.remove(name) }
        }
    }

    public func isTicked(_ table: DatabaseFacts.Table, of name: String) -> Bool {
        ticked.contains(name) && (someTables[name]?.contains(table) ?? true)
    }

    public func toggle(_ table: DatabaseFacts.Table, of name: String) {
        settle()
        let all = Set(tables[name] ?? [])
        var chosen = ticked.contains(name) ? someTables[name] ?? all : []
        if chosen.remove(table) == nil { chosen.insert(table) }
        if ticked.contains(name) != !chosen.isEmpty { toggle(name) }
        someTables[name] = chosen == all || chosen.isEmpty ? nil : chosen
    }

    // MARK: Where it goes

    public func pickTarget(_ name: String) { settle(); target = name }

    public func addDatabase() {
        let name = (newName ?? "").trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { to.problem = "The new database needs a name."; return }
        guard !(to.databases + newDatabases).contains(name) else { to.problem = "There is already a database named \(name)."; return }
        to.problem = nil
        newDatabases.append(name)
        newName = nil
        target = name
    }

    /// The database or file one ticked source goes to.
    public func targetName(of source: String) -> String {
        if case .folder = to.place, let family { return renames[source] ?? SyncJob.fileName(Self.safe(source), family, gzip: gzip) }
        if ticked.count == 1, let target { return target }
        return renames[source] ?? (from.place?.connection == nil ? Self.stem(source) : source)
    }
    private static func safe(_ name: String) -> String { name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-") }

    /// "shop" of "shop_2026-12-23_042640.sql.gz" and "shop_2.dump".
    nonisolated static func stem(_ file: String) -> String {
        var name = file
        for ending in [".sql.gz", ".sql", ".dump", ".tar"] where name.lowercased().hasSuffix(ending) { name = String(name.dropLast(ending.count)); break }
        let short = name.replacingOccurrences(of: #"([-_ ]\d[\d\-_]*)+$"#, with: "", options: .regularExpression)
        return short.isEmpty ? name : short
    }

    public func startRenaming(_ source: String) { renaming = source; renameText = targetName(of: source) }

    /// The new name of a file; its ending stays.
    public func finishRenaming() {
        guard let source = renaming, let family else { return }
        let ending = SyncJob.fileName("", family, gzip: gzip)
        var name = Self.safe(renameText.trimmingCharacters(in: .whitespaces))
        while name.hasPrefix(".") { name.removeFirst() }
        if !name.isEmpty { renames[source] = name.lowercased().hasSuffix(ending) ? name : name + ending }
        renaming = nil
    }

    /// "Pattern...": the names of all files, from parts such as the date.
    public func applyPattern(_ pattern: String) {
        guard let family, let connection = from.place?.connection else { return }
        let date = Date()
        for name in ticked {
            let filled = FileNamePattern.fill(pattern, .init(connection: connection.title, database: name, tag: connection.tag), date: date)
            if !filled.isEmpty { renames[name] = SyncJob.fileName(filled, family, gzip: gzip) }
        }
    }
    var patternEditor: FileNameEditor?

    // MARK: Options

    public func options(of name: String) -> SyncOptions { ownOptions[name] ?? family.flatMap { options[$0] } ?? SyncOptions() }

    public var editedOptions: SyncOptions {
        get { optionsFor.map(options(of:)) ?? SyncOptions() }
        set {
            guard let name = optionsFor, let family else { return }
            if optionsAll {
                ownOptions = [:]
                options[family] = newValue
                if let data = try? JSONEncoder().encode(newValue) { defaults.set(data, forKey: Self.key(family)) }
            } else {
                ownOptions[name] = newValue
            }
        }
    }

    public func showOptions(_ name: String) {
        optionsAll = ownOptions[name] == nil
        flagText = ""; flagProblem = nil
        optionsFor = name
    }

    /// "All databases" or "This database".
    public func applyOptions(toAll: Bool) {
        guard toAll != optionsAll else { return }
        let now = editedOptions
        optionsAll = toAll
        editedOptions = now
    }

    public func addFlag(_ text: String) {
        guard let family else { return }
        let flag = text.trimmingCharacters(in: .whitespaces)
        guard flag.hasPrefix("-"), flag.count > 1, !flag.contains(where: \.isNewline) else { flagProblem = "A flag starts with a hyphen, such as --verbose."; return }
        guard !SyncOptions.isRefused(flag, family) else { flagProblem = "TableGlass sets \(flag.split(separator: "=").first ?? "") itself."; return }
        flagProblem = nil
        flagText = ""
        if !editedOptions.flags.contains(flag) { editedOptions.flags.append(flag) }
    }

    /// The flags offered in the menu.
    public var offeredFlags: [(option: String, about: String)] {
        guard let family else { return [] }
        return DumpPlan.backupOptions(family).filter { !SyncOptions.isRefused($0.option, family) && !editedOptions.flags.contains($0.option) }
    }

    // MARK: Sync

    /// Why "Sync Now" cannot be pressed.
    public var problem: String? {
        if from.place == nil { return "Choose what to copy from" }
        if to.place == nil { return "Choose where to copy to" }
        if from.isLoading || to.isLoading { return "Reading the databases" }
        if ticked.isEmpty { return from.place?.connection == nil ? "Tick a dump file" : "Tick a database" }
        if to.place?.connection != nil, ticked.count == 1, target == nil { return "Pick the database to copy to" }
        if let family, hasTools[family] == false { return "No \(family.dumpName) was found on this Mac. Install it with: \(family.installHint)" }
        return nil
    }
    public var canSync: Bool { problem == nil && !isBusy }

    private func units(_ names: [String]) -> [SyncUnit] {
        names.map { name in
            let goal = targetName(of: name)
            return SyncUnit(
                source: name, tables: someTables[name].map { $0.sorted() },
                file: from.files.first { from.place?.connection == nil && $0.lastPathComponent == name }, target: goal,
                creates: to.place?.connection != nil && !to.databases.contains(goal)
            )
        }
    }

    private func makeJob(_ names: [String]) -> SyncJob? {
        guard let from = from.place, let to = to.place, let family else { return nil }
        var job = SyncJob(from: from, to: to, family: family, units: units(names), services: services, backupFolder: backupFolder)
        job.options = options[family] ?? SyncOptions()
        job.ownOptions = ownOptions
        job.gzip = gzip
        job.backsUpTarget = backsUpTarget
        return job
    }

    public enum Duplicates: Sendable { case ask, skip, override, keepBoth }

    /// "Sync Now": asks about names that are taken, reads both sides and shows the plan.
    public func syncNow(_ choice: Duplicates = .ask) async {
        guard canSync else { return }
        var names = ticked
        let taken = choice == .ask || duplicates.isEmpty ? names.filter { to.databases.contains(targetName(of: $0)) } : duplicates
        if names.count > 1, to.place?.connection != nil, !taken.isEmpty {
            switch choice {
            case .ask: duplicates = taken; return
            case .skip:
                names.removeAll(where: taken.contains)
                if names.isEmpty { duplicates = []; phase = .done("Nothing to copy: every database is there already."); return }
            case .override: break
            case .keepBoth:
                for name in taken {
                    let base = targetName(of: name)
                    renames[name] = (2...).lazy.map { "\(base)_\($0)" }.first { new in !self.to.databases.contains(new) && !self.renames.values.contains(new) }
                }
            }
        }
        duplicates = []
        guard let job = makeJob(names) else { return }
        self.job = job
        await readPlan()
    }
    public func cancelDuplicates() { duplicates = [] }

    private func readPlan() async {
        guard var job else { return }
        phase = .planning
        askedPassword = ""; passwordProblem = nil
        do {
            let plan = try await SyncPlan.make(job)
            job.units = plan.items.map(\.unit)
            self.job = job
            self.plan = plan
            phase = .idle
            showsPlan = true
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    /// "Add Dependents": copies also what is built on the tables that are replaced.
    public func addDependents() async {
        guard var job, let plan else { return }
        for index in job.units.indices {
            let more = plan.items[index].dependents
            guard !more.isEmpty else { continue }
            let name = job.units[index].source
            job.units[index].tables = Set(job.units[index].tables ?? []).union(more).sorted()
            someTables[name] = Set(job.units[index].tables ?? [])
        }
        self.job = job
        await readPlan()
    }

    /// The connection that asks before it is written to or read.
    public var guarded: SavedConnection? {
        [to.place?.connection, from.place?.connection].compactMap { $0 }.first { needsPassword($0) }
    }
    private func needsPassword(_ connection: SavedConnection) -> Bool {
        guard connection.safeMode == .safe1 || (connection.safeMode == .safe2 && connection.id == to.place?.connection?.id) else { return false }
        return !(password(connection) ?? "").isEmpty
    }

    /// "Sync" in the plan.
    public func confirm() {
        guard let job, let plan, !plan.isBlocked, !isBusy else { return }
        if let guarded, askedPassword != password(guarded) {
            passwordProblem = askedPassword.isEmpty ? "Type the password of \(guarded.title)." : "That is not the password of \(guarded.title)."
            return
        }
        askedPassword = ""; passwordProblem = nil
        showsPlan = false
        log = ""; savedFiles = []; rescue = nil
        phase = .running; stage = .prepare
        showsProgress = true
        let started = Date()
        running = Task {
            await follow { log, stage in
                let files = try await job.run(stage: stage, log: log)
                let count = "\(job.units.count) \(job.from.connection == nil ? "file" : "database")\(job.units.count == 1 ? "" : "s")"
                let what = job.units.count == 1 ? job.units[0].source : count
                let place = job.to.connection != nil && job.units.count == 1 ? "\(job.units[0].target) of \(job.to.title)" : job.to.title
                return ("\(what) \(job.units.count == 1 ? "was" : "were") copied to \(place) in \(String(format: "%.1f", Date().timeIntervalSince(started))) s.", files)
            }
        }
    }

    private func follow(
        _ work: @escaping @Sendable (@escaping @Sendable (String) -> Void, @escaping @Sendable (SyncJob.Stage) -> Void) async throws -> (String, [URL])
    ) async {
        enum Piece: Sendable { case text(String), stage(SyncJob.Stage) }
        let (stream, writer) = AsyncStream<Piece>.makeStream()
        let end = Task { () -> Result<(String, [URL]), Error> in
            defer { writer.finish() }
            do { return .success(try await work({ writer.yield(.text($0)) }, { writer.yield(.stage($0)) })) } catch { return .failure(error) }
        }
        await withTaskCancellationHandler {
            for await piece in stream {
                switch piece {
                case .text(let text):
                    log += text
                    if log.count > 200_000 { log = String(log.suffix(150_000)) }
                case .stage(let new): stage = new
                }
            }
        } onCancel: { end.cancel() }
        // The stream of a cancelled task ends at once; what runs is waited for all the same.
        switch await end.value {
        case .success(let (text, files)):
            savedFiles = files
            phase = .done(text)
            onEnd("Sync finished", text)
        case .failure(let error):
            let failure = error as? SyncJob.Failure
            rescue = failure?.backup == nil ? nil : failure
            let text = error is CancellationError ? "The sync was stopped." : error.localizedDescription
            phase = .failed(text)
            onEnd("Sync failed", text)
        }
        running = nil
        // The databases that were made are on the server now.
        if let connection = to.place?.connection, let names = try? await services.databases(connection), to.place?.connection?.id == connection.id {
            to.databases = names.filter { !["information_schema", "performance_schema", "mysql", "sys"].contains($0) }
            newDatabases.removeAll(where: to.databases.contains)
        }
    }

    public func stop() { asksToStop = false; running?.cancel() }

    /// After a failed restore into MySQL: puts back what was there.
    public func restoreBackup() {
        guard let job, let rescue, let backup = rescue.backup, let name = rescue.backupDatabase, !isBusy else { return }
        self.rescue = nil
        phase = .running; stage = .restore
        running = Task {
            await follow { log, _ in
                try await job.putBack(backup, into: name, log: log)
                return ("\(name) is as it was before the sync.", [])
            }
        }
    }

    /// A result of an earlier run is not shown beside a new choice.
    private func settle() { if !isBusy { phase = .idle } }

    // MARK: Schedule

    /// "Schedule...": the same source and target as a task, turned off.
    public func schedule() {
        guard problem == nil, let family, let from = from.place, let to = to.place else { return }
        var task = ScheduledTask()
        task.isOn = false
        task.family = family
        switch from {
        case .connection(let connection):
            task.fromConnection = connection.id
            task.databases = ticked
            task.tables = someTables.mapValues { $0.sorted() }
        case .folder(let url): task.fromFolder = url.path
        }
        switch to {
        case .connection(let connection):
            task.toConnection = connection.id
            if ticked.count == 1, let target { task.targetDatabase = target == ticked[0] ? "" : target }
        case .folder(let url): task.toFolder = url.path
        }
        task.options = options[family] ?? SyncOptions()
        task.gzip = gzip
        task.name = "\(from.title) to \(to.title)"
        makeTask?(task)
    }
}
