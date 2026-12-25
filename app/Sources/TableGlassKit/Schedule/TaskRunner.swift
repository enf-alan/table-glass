import Foundation

/// Does what a task says, once. Knows nothing about windows or the clock.
struct TaskRunner: Sendable {
    var task: ScheduledTask
    var from: SavedConnection?
    var to: SavedConnection?
    var services: BackupServices
    var backupFolder: URL
    var now = Date()

    /// Not run, and why; the user has to do something first.
    struct Skip: LocalizedError, Equatable {
        var text: String
        var errorDescription: String? { text }
    }
    struct Result: Equatable, Sendable {
        var text: String
        var files: [URL] = []
        /// Files "Keep the last" took away.
        var removed: [String] = []
        var restored: [String: Date] = [:]
        /// The tables it wrote: the next run may replace what this one made.
        var wrote: Set<String> = []
    }

    /// Why this task cannot be run by the clock; `nil` when it can.
    static func problem(_ task: ScheduledTask, from: SavedConnection?, to: SavedConnection?) -> String? {
        if task.fromConnection == nil, task.fromFolder == nil { return "Choose what to copy from." }
        if task.toConnection == nil, task.toFolder == nil { return "Choose where to copy to." }
        if task.fromConnection != nil, from == nil { return "The connection it copies from is no longer saved." }
        if task.toConnection != nil, to == nil { return "The connection it copies to is no longer saved." }
        if task.fromFolder != nil, task.toConnection == nil { return "Dump files are copied to a connection, not to a folder." }
        if task.fromConnection != nil, task.databases.isEmpty { return "Tick a database." }
        if let from, let to, DumpFamily(from.driver) != DumpFamily(to.driver) { return "\(from.title) and \(to.title) are not of the same kind." }
        for connection in [from, to].compactMap({ $0 }) where connection.passwordMode == .askEveryTime {
            return "\(connection.title) asks for its password each time, so nobody can type it here."
        }
        if task.rhythm.kind == .weekly, task.rhythm.weekdays.isEmpty { return "Tick a day of the week." }
        return nil
    }

    /// A sync writes to a database, and a connection in a safe mode asks before it is used.
    static func needsApproval(_ task: ScheduledTask, from: SavedConnection?, to: SavedConnection?) -> Bool {
        guard task.isSync || from.map({ $0.safeMode == .safe1 || $0.safeMode == .safe2 }) == true else { return false }
        return task.approval?.subject != task.subject
    }

    /// The dump files of the folder this task has not restored yet: the newest of each name.
    func newestFiles() -> [URL] {
        guard let folder = task.fromFolder else { return [] }
        var seen: Set<String> = []
        return SyncJob.files(in: URL(fileURLWithPath: folder)).filter { file in
            guard SyncJob.family(of: file) == task.family, seen.insert(SyncModel.stem(file.lastPathComponent)).inserted else { return false }
            return task.restored[file.path] != Self.changed(file)
        }
    }
    static func changed(_ file: URL) -> Date? {
        // From JSON a date comes back in whole seconds or a little off; whole seconds are enough here.
        (try? FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date).map { Date(timeIntervalSince1970: $0.timeIntervalSince1970.rounded(.down)) }
    }

    func job() -> SyncJob {
        let place: SyncPlace = from.map { .connection($0) } ?? .folder(URL(fileURLWithPath: task.fromFolder ?? ""))
        let goal: SyncPlace = to.map { .connection($0) } ?? .folder(URL(fileURLWithPath: task.toFolder ?? ""))
        var units: [SyncUnit]
        if from != nil {
            units = task.databases.map { name in
                let target: String
                if to != nil {
                    target = task.databases.count == 1 && !task.targetDatabase.isEmpty ? task.targetDatabase : name
                } else {
                    let filled = FileNamePattern.fill(task.pattern, .init(connection: from?.title ?? "", database: name, tag: from?.tag ?? ""), date: now)
                    target = SyncJob.fileName(filled.isEmpty ? name : filled, task.family, gzip: task.gzip)
                }
                return SyncUnit(source: name, tables: task.tables[name], target: target, creates: to != nil && task.createsMissing)
            }
        } else {
            let files = newestFiles()
            units = files.map { file in
                let own = SyncModel.stem(file.lastPathComponent)
                return SyncUnit(source: file.lastPathComponent, file: file, target: files.count == 1 && !task.targetDatabase.isEmpty ? task.targetDatabase : own, creates: task.createsMissing)
            }
        }
        var job = SyncJob(from: place, to: goal, family: task.family, units: units, services: services, backupFolder: backupFolder)
        job.options = task.options
        job.gzip = task.gzip
        return job
    }

    func run(log: @escaping @Sendable (String) -> Void) async throws -> Result {
        if let problem = Self.problem(task, from: from, to: to) { throw Skip(text: problem) }
        if Self.needsApproval(task, from: from, to: to) { throw Skip(text: "It waits for your approval. Press Approve... in the task.") }
        var job = job()
        if job.units.isEmpty { return Result(text: "There is no new dump file in the folder.") }
        if let folder = task.toFolder {
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: folder, isDirectory: &isFolder), isFolder.boolValue else {
                throw SyncJob.Failure(text: "The folder \(folder) is not there. Is its disk connected?")
            }
        }
        var wrote: Set<String> = []
        if task.isSync {
            let plan = try await SyncPlan.make(job)
            if let problem = plan.items.compactMap(\.problem).first { throw SyncJob.Failure(text: problem) }
            job.units = plan.items.map(\.unit)
            wrote = Set(plan.items.flatMap { item in item.lines.filter { $0.action != .kept }.map { "\(item.unit.target).\($0.table.title)" } })
            let more = plan.replaced.subtracting(task.approval?.replaced ?? [])
            if !more.isEmpty {
                let names = more.sorted().prefix(5).joined(separator: ", ") + (more.count > 5 ? " and \(more.count - 5) more" : "")
                throw Skip(text: "It would now also replace \(names). Approve it again to let it.")
            }
        }
        if !task.isSync, !task.before.isEmpty { try await script(task.before, "The script before the backup", status: "", files: [], log) }
        var result: Result
        do {
            let files = try await job.run(stage: { _ in }, log: log)
            result = Result(text: "", files: files)
        } catch {
            // The script after a backup may have something to clean up.
            if !task.isSync, !task.after.isEmpty, !task.afterOnlyWhenWorked, !(error is CancellationError) {
                do { try await script(task.after, "The script after the backup", status: "failed", files: [], log) } catch { log("\(error.localizedDescription)\n") }
            }
            throw error
        }
        if task.isSync {
            for unit in job.units { if let file = unit.file { result.restored[file.path] = Self.changed(file) } }
            result.text = "\(job.units.map(\.target).joined(separator: ", ")) on \(job.to.title) \(job.units.count == 1 ? "is" : "are") up to date."
            result.wrote = wrote
            return result
        }
        let size = result.files.reduce(Int64(0)) { $0 + (((try? FileManager.default.attributesOfItem(atPath: $1.path))?[.size] as? NSNumber)?.int64Value ?? 0) }
        result.text = "Saved \(result.files.map(\.lastPathComponent).joined(separator: ", ")) (\(ByteCountFormatter.string(fromByteCount: size, countStyle: .file)))"
        if !task.after.isEmpty { try await script(task.after, "The script after the backup", status: "worked", files: result.files, log) }
        result.removed = prune(adding: result.files.map(\.path), log)
        return result
    }

    /// Removes the oldest files of this task beyond the number that is kept, for each database.
    private func prune(adding new: [String], _ log: (String) -> Void) -> [String] {
        guard task.keepLast > 0 else { return [] }
        let most = task.keepLast * max(task.databases.count, 1)
        let there = (task.made + new).filter { FileManager.default.fileExists(atPath: $0) }
        let old = Array(there.dropLast(most))
        for path in old {
            do {
                try FileManager.default.removeItem(atPath: path)
                log("Removed the old backup \((path as NSString).lastPathComponent)\n")
            } catch { log("The old backup \(path) could not be removed. \(error.localizedDescription)\n") }
        }
        return old
    }

    /// The names a script can read, with what they hold.
    static let variables: [(name: String, about: String)] = [
        ("TABLEGLASS_TASK", "Name of the task"), ("TABLEGLASS_DATABASES", "The databases, one on each line"),
        ("TABLEGLASS_FOLDER", "The folder of the backups"), ("TABLEGLASS_FILES", "The files that were made, one on each line"),
        ("TABLEGLASS_STATUS", "After the backup: worked or failed"),
    ]

    func script(_ text: String, _ what: String, status: String, files: [URL], _ log: @escaping @Sendable (String) -> Void) async throws {
        log("-- \(what)\n")
        let values = [task.name, task.databases.joined(separator: "\n"), task.toFolder ?? "", files.map(\.path).joined(separator: "\n"), status]
        let environment = Dictionary(uniqueKeysWithValues: zip(Self.variables.map(\.name), values))
        // `exec` keeps one process, so that the time-out stops the script itself.
        let settings = environment.map { "\($0.key)=\($0.value)" }
        let result: LocalCommand.Result
        do {
            result = try await LocalCommand.run("/usr/bin/env", settings + ["/bin/zsh", "-l", "-c", text], timeout: TimeInterval(max(1, task.timeout)))
        } catch let error as ConnectionFailure {
            throw SyncJob.Failure(text: "\(what) failed. \(error.localizedDescription)")
        }
        for part in [result.output, result.errors] where !part.isEmpty { log(part.hasSuffix("\n") ? part : part + "\n") }
        guard result.status == 0 else { throw SyncJob.Failure(text: "\(what) ended with status \(result.status).") }
    }
}
