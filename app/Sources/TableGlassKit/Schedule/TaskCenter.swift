import AppKit
import Observation

/// The scheduled tasks of the app: the list, the clock and the history.
@MainActor
@Observable
public final class TaskCenter {
    public private(set) var tasks: [ScheduledTask] = []
    /// The newest first.
    public private(set) var runs: [TaskRun] = []
    public private(set) var problem: String?
    /// The tasks that run now, with their log so far.
    public private(set) var live: [UUID: String] = [:]
    /// The red dot of the clock button: something failed since the list was looked at.
    public private(set) var hasNews = false
    /// The task whose button "Approve..." is waited on.
    public var approving: Approving?
    /// The list is on screen: what fails is seen there.
    @ObservationIgnored var isWatched = false { didSet { if isWatched { seen() } } }
    @ObservationIgnored private let file: TaskFile
    @ObservationIgnored private let connection: (UUID) -> SavedConnection?
    @ObservationIgnored private let services: () -> BackupServices
    @ObservationIgnored private let password: (SavedConnection) -> String?
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var works: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var isReadable = true
    @ObservationIgnored var notify: (_ title: String, _ text: String, _ run: UUID) -> Void = { _, _, _ in }
    /// The times changed: the launch agent follows.
    @ObservationIgnored var onChange: () -> Void = {}

    @MainActor @Observable
    public final class Approving: Identifiable {
        public nonisolated let id: UUID
        let task: ScheduledTask
        var plan: SyncPlan?
        var problem: String?
        var isReading = true
        var guarded: SavedConnection?
        var password = ""
        init(_ task: ScheduledTask) { id = task.id; self.task = task }
    }

    public init(
        folder: URL, connection: @escaping (UUID) -> SavedConnection?, services: @escaping () -> BackupServices,
        password: @escaping (SavedConnection) -> String? = { _ in nil }, now: @escaping () -> Date = Date.init
    ) {
        file = TaskFile(folder: folder)
        self.connection = connection
        self.services = services
        self.password = password
        self.now = now
        do {
            let content = try file.read()
            tasks = content.tasks
            runs = content.runs
            // What ran when the app ended did not end well.
            for index in runs.indices where runs[index].outcome == .running {
                runs[index].outcome = .stopped
                runs[index].text = "TableGlass was closed while it ran."
                runs[index].ended = runs[index].started
            }
        } catch {
            // The file is left alone, so nothing in it is lost.
            isReadable = false
            problem = "The scheduled tasks could not be read. \(error.localizedDescription)"
        }
    }

    // MARK: The list

    public func task(_ id: UUID) -> ScheduledTask? { tasks.first { $0.id == id } }
    public func connection(of task: ScheduledTask) -> (from: SavedConnection?, to: SavedConnection?) {
        (task.fromConnection.flatMap(connection), task.toConnection.flatMap(connection))
    }
    public func isRunning(_ id: UUID) -> Bool { live[id] != nil }
    public func lastRun(_ id: UUID) -> TaskRun? { runs.first { $0.task == id && $0.outcome != .running } }

    /// Why the task needs a look; `nil` when all is well.
    public func attention(_ task: ScheduledTask) -> String? {
        let ends = connection(of: task)
        if let problem = TaskRunner.problem(task, from: ends.from, to: ends.to) { return problem }
        if TaskRunner.needsApproval(task, from: ends.from, to: ends.to) { return "It waits for your approval." }
        if let last = lastRun(task.id), last.outcome == .failed || last.outcome == .skipped { return "\(last.outcome.rawValue): \(last.text)" }
        return nil
    }
    public func needsApproval(_ task: ScheduledTask) -> Bool {
        let ends = connection(of: task)
        return TaskRunner.needsApproval(task, from: ends.from, to: ends.to)
    }

    public func next(_ task: ScheduledTask) -> Date? { task.isOn ? task.rhythm.next(after: max(task.checked, now())) : nil }

    public func save(_ task: ScheduledTask) {
        var task = task
        if let index = tasks.firstIndex(where: { $0.id == task.id }) {
            // A new time does not make up for one that was not set before.
            if tasks[index].rhythm != task.rhythm { task.checked = now() }
            // A run may have ended while the form was open.
            task.made = tasks[index].made
            task.restored = tasks[index].restored
            tasks[index] = task
        } else {
            task.checked = now()
            tasks.append(task)
        }
        keep()
        onChange()
    }

    public func turn(_ id: UUID, on: Bool) {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return }
        tasks[index].isOn = on
        tasks[index].checked = now()
        keep()
        onChange()
    }

    public func duplicate(_ id: UUID) {
        guard var copy = task(id) else { return }
        copy.id = UUID()
        copy.name += " copy"
        copy.isOn = false
        copy.made = []; copy.restored = [:]; copy.approval = nil
        copy.created = now()
        save(copy)
    }

    /// The backups it made stay.
    public func delete(_ id: UUID) {
        stop(id)
        for run in runs where run.task == id { file.removeLog(run.id) }
        runs.removeAll { $0.task == id }
        tasks.removeAll { $0.id == id }
        keep()
        onChange()
    }

    private func keep() {
        guard isReadable else { return }
        do { try file.write(.init(tasks: tasks, runs: runs)); problem = nil } catch { problem = "The scheduled tasks could not be saved. \(error.localizedDescription)" }
    }

    public func log(_ run: UUID) -> String {
        if let running = runs.first(where: { $0.id == run && $0.outcome == .running }) { return live[running.task] ?? "" }
        return file.log(run)
    }
    public func seen() { if hasNews { hasNews = false } }

    // MARK: Approval

    public func approve(_ id: UUID) async {
        guard let task = task(id) else { return }
        let asked = Approving(task)
        approving = asked
        let ends = connection(of: task)
        asked.guarded = [ends.to, ends.from].compactMap { $0 }.first { ($0.safeMode == .safe1 || $0.safeMode == .safe2) && !(password($0) ?? "").isEmpty }
        if let problem = TaskRunner.problem(task, from: ends.from, to: ends.to) {
            asked.problem = problem
        } else if task.isSync {
            do {
                let plan = try await SyncPlan.make(TaskRunner(task: task, from: ends.from, to: ends.to, services: services(), backupFolder: backups).job())
                asked.plan = plan
                asked.problem = plan.items.compactMap(\.problem).first
            } catch { asked.problem = error.localizedDescription }
        }
        asked.isReading = false
    }

    public func finishApproval() {
        guard let asked = approving, !asked.isReading, asked.problem == nil || asked.guarded != nil, let index = tasks.firstIndex(where: { $0.id == asked.id }) else { return }
        if let guarded = asked.guarded, asked.password != password(guarded) {
            asked.problem = asked.password.isEmpty ? "Type the password of \(guarded.title)." : "That is not the password of \(guarded.title)."
            return
        }
        // All tables that are copied: those made by the first run are replaced by the second.
        let all = Set(asked.plan?.items.flatMap { item in item.lines.filter { $0.action != .kept }.map { "\(item.unit.target).\($0.table.title)" } } ?? [])
        tasks[index].approval = .init(subject: tasks[index].subject, replaced: all)
        approving = nil
        keep()
    }

    // MARK: Running

    private var backups: URL { file.folder.appendingPathComponent("saved targets", isDirectory: true) }

    /// Looks at the clock now and every half minute.
    public func start() {
        checkClock()
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in Task { @MainActor in self?.checkClock() } }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.checkClock() }
        }
    }

    /// Runs what is due. A task that missed several times runs once.
    public func checkClock() {
        let time = now()
        var changed = false
        for index in tasks.indices where tasks[index].isOn && !isRunning(tasks[index].id) {
            guard let due = tasks[index].rhythm.next(after: tasks[index].checked), due <= time else { continue }
            tasks[index].checked = time
            if tasks[index].rhythm.kind == .once { tasks[index].isOn = false }
            changed = true
            run(tasks[index].id, byHand: false)
        }
        if changed { keep() }
    }

    public var isBusy: Bool { !works.isEmpty }
    public func waitForAll() async { while let work = works.values.first { await work.value } }

    @discardableResult
    public func run(_ id: UUID, byHand: Bool = true) -> Task<Void, Never>? {
        guard !isRunning(id), let task = task(id) else { return nil }
        let run = TaskRun(task: id, name: task.name, started: now(), byHand: byHand)
        runs.insert(run, at: 0)
        live[id] = ""
        keep()
        let ends = connection(of: task)
        let runner = TaskRunner(task: task, from: ends.from, to: ends.to, services: services(), backupFolder: backups, now: now())
        let work = Task { [weak self] in
            let (stream, writer) = AsyncStream<String>.makeStream()
            let end = Task { () -> Result<TaskRunner.Result, Error> in
                defer { writer.finish() }
                do { return .success(try await runner.run { writer.yield($0) }) } catch { return .failure(error) }
            }
            var log = ""
            await withTaskCancellationHandler {
                for await text in stream {
                    log += text
                    if log.count > 1_000_000 { log = String(log.suffix(800_000)) }
                    self?.live[id] = log
                }
            } onCancel: { end.cancel() }
            self?.finish(run.id, task, await end.value, log)
        }
        works[id] = work
        return work
    }

    public func stop(_ id: UUID) { works[id]?.cancel() }

    private func finish(_ run: UUID, _ task: ScheduledTask, _ result: Result<TaskRunner.Result, Error>, _ log: String) {
        live[task.id] = nil
        works[task.id] = nil
        guard let index = runs.firstIndex(where: { $0.id == run }) else { return }
        runs[index].ended = now()
        switch result {
        case .success(let result):
            runs[index].outcome = .worked
            runs[index].text = result.text
            runs[index].files = result.files.map(\.path)
            if let place = tasks.firstIndex(where: { $0.id == task.id }) {
                tasks[place].made = (tasks[place].made + result.files.map(\.path)).filter { !result.removed.contains($0) }
                tasks[place].restored.merge(result.restored) { _, new in new }
                tasks[place].approval?.replaced.formUnion(result.wrote)
            }
            if task.notifies { notify(task.name, result.text, run) }
        case .failure(let error):
            runs[index].outcome = error is TaskRunner.Skip ? .skipped : error is CancellationError ? .stopped : .failed
            runs[index].text = error is CancellationError ? "It was stopped." : error.localizedDescription
            if let failure = error as? SyncJob.Failure, let backup = failure.backup {
                runs[index].text += " What \(failure.backupDatabase ?? "the target") held before is in \(backup.path)."
            }
            if runs[index].outcome != .stopped {
                if !isWatched { hasNews = true }
                notify("\(task.name): \(runs[index].outcome.rawValue.lowercased())", runs[index].text, run)
            }
        }
        file.write(log + runs[index].text + "\n", of: run)
        let old = runs.filter { $0.task == task.id }.dropFirst(TaskFile.kept).map(\.id)
        for id in old { file.removeLog(id) }
        runs.removeAll { old.contains($0.id) }
        keep()
    }
}
