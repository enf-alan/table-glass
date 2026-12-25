import Foundation
import Observation

/// The list "Backups" of the welcome window, with the form of one task.
@MainActor
@Observable
public final class TaskListModel {
    public let center: TaskCenter
    /// The list stands in the place of the connections.
    public var isShown = false { didSet { center.isWatched = isShown } }
    public var form: TaskFormModel?
    public var deleting: ScheduledTask?
    public var viewing: TaskRun?
    @ObservationIgnored let connections: () -> [SavedConnection]
    @ObservationIgnored let databases: (SavedConnection) async throws -> [String]
    @ObservationIgnored var showHistory: () -> Void = {}

    public init(center: TaskCenter, connections: @escaping () -> [SavedConnection], databases: @escaping (SavedConnection) async throws -> [String]) {
        self.center = center
        self.connections = connections
        self.databases = databases
    }

    public func edit(_ task: ScheduledTask?) {
        let form = TaskFormModel(task ?? ScheduledTask(), isNew: task == nil || center.task(task!.id) == nil, connections: connections(), databases: databases)
        form.onSave = { [weak self] in
            self?.center.save($0)
            self?.form = nil
        }
        self.form = form
        Task { await form.load() }
    }
}

@MainActor
@Observable
public final class TaskFormModel: Identifiable {
    public nonisolated let id = UUID()
    public var task: ScheduledTask
    public let isNew: Bool
    let connections: [SavedConnection]
    public private(set) var databases: [String] = []
    public private(set) var isLoading = false
    public private(set) var loadProblem: String?
    public private(set) var problem: String?
    public var showsOptions = false
    var nameEditor: FileNameEditor?
    public private(set) var test: String?
    @ObservationIgnored private let read: (SavedConnection) async throws -> [String]
    @ObservationIgnored var onSave: (ScheduledTask) -> Void = { _ in }

    init(_ task: ScheduledTask, isNew: Bool, connections: [SavedConnection], databases: @escaping (SavedConnection) async throws -> [String]) {
        self.task = task
        self.isNew = isNew
        self.connections = connections.filter { DumpFamily($0.driver) != nil }
        read = databases
    }

    public var from: SavedConnection? { connections.first { $0.id == task.fromConnection } }
    public var to: SavedConnection? { connections.first { $0.id == task.toConnection } }
    /// The connections of one side: of the same family as the other.
    func choices(_ other: SavedConnection?) -> [SavedConnection] { connections.filter { other == nil || DumpFamily($0.driver) == DumpFamily(other!.driver) } }

    public func load() async {
        guard let from else { databases = []; return }
        isLoading = true
        loadProblem = nil
        do {
            let hidden = DumpFamily(from.driver) == .mysql ? ["information_schema", "performance_schema", "mysql", "sys"] : []
            let found = try await read(from).filter { !hidden.contains($0) }
            guard from.id == task.fromConnection else { return }
            databases = found
            if task.databases.isEmpty, found.contains(from.database) { task.databases = [from.database] }
        } catch { loadProblem = error.localizedDescription }
        isLoading = false
    }

    public func pickFrom(_ id: UUID) async {
        guard let connection = connections.first(where: { $0.id == id }) else { return }
        if task.fromConnection != id { task.databases = []; task.tables = [:] }
        task.fromConnection = id
        task.fromFolder = nil
        setFamily(connection)
        await load()
    }
    public func pickFrom(folder: URL) { task.fromFolder = folder.path; task.fromConnection = nil; task.databases = []; task.tables = [:]; databases = []; if task.toConnection == nil { task.toFolder = nil } }
    public func pickTo(_ id: UUID) {
        guard let connection = connections.first(where: { $0.id == id }) else { return }
        task.toConnection = id
        task.toFolder = nil
        setFamily(connection)
    }
    public func pickTo(folder: URL) { task.toFolder = folder.path; task.toConnection = nil }

    private func setFamily(_ connection: SavedConnection) {
        guard let family = DumpFamily(connection.driver), family != task.family else { return }
        task.family = family
        task.options = SyncOptions()
    }

    public func toggle(_ database: String) {
        if let index = task.databases.firstIndex(of: database) { task.databases.remove(at: index); task.tables[database] = nil } else { task.databases.append(database); task.databases.sort() }
    }

    func editPattern() {
        nameEditor = FileNameEditor(pattern: task.pattern, standard: DumpPlan.defaultPattern, place: .init(connection: from?.title ?? "", database: task.databases.first ?? "", tag: from?.tag ?? ""), hasTable: false, folders: false)
    }

    /// "Test": runs the two scripts now, without a backup.
    public func testScripts() async {
        test = "Running..."
        let runner = TaskRunner(task: task, from: from, to: to, services: BackupServices(databases: { _ in [] }, createDatabase: { _, _ in }, access: { DumpAccess(connection: $0, password: "") }, tools: { _ in [] }, runner: ProcessDumpRunner()), backupFolder: FileManager.default.temporaryDirectory)
        let heard = Heard()
        var failed: String?
        do {
            if !task.before.isEmpty { try await runner.script(task.before, "The script before the backup", status: "", files: []) { heard.add($0) } }
            if !task.after.isEmpty { try await runner.script(task.after, "The script after the backup", status: "worked", files: []) { heard.add($0) } }
        } catch { failed = error.localizedDescription }
        test = heard.text + (failed ?? "The scripts work.")
    }
    private final class Heard: @unchecked Sendable {
        private let lock = NSLock()
        private var kept = ""
        func add(_ text: String) { lock.withLock { kept += text } }
        var text: String { lock.withLock { kept } }
    }

    public func save() {
        var done = task
        done.name = done.name.trimmingCharacters(in: .whitespaces)
        if done.name.isEmpty { done.name = "\(done.databases.isEmpty ? "Dump files" : done.databases.joined(separator: ", ")) to \(to?.title ?? done.toFolder.map { ($0 as NSString).lastPathComponent } ?? "")" }
        if let found = TaskRunner.problem(done, from: from, to: to) { problem = found; return }
        // A once that is over would never run.
        if done.isOn, done.rhythm.kind == .once, done.rhythm.next(after: Date()) == nil { problem = "This time has passed. Choose a later one."; return }
        onSave(done)
    }
}
