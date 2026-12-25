import Foundation

/// When a task runs.
public struct TaskRepeat: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case once = "Once", hourly = "Hourly", daily = "Daily", weekly = "Weekly", monthly = "Monthly", manually = "Manually"
    }
    public var kind = Kind.daily
    public var hour = 2
    public var minute = 0
    /// 1 is Sunday, as in Calendar.
    public var weekdays: Set<Int> = [2]
    /// A month that is shorter runs on its last day.
    public var day = 1
    /// The day of "Once".
    public var date = Date()

    public init() {}

    /// The next time after `after`; `nil` when there is none.
    public func next(after: Date, calendar: Calendar = .current) -> Date? {
        let time = DateComponents(hour: hour, minute: minute, second: 0)
        switch kind {
        case .manually: return nil
        case .once:
            var parts = calendar.dateComponents([.year, .month, .day], from: date)
            parts.hour = hour; parts.minute = minute
            return calendar.date(from: parts).flatMap { $0 > after ? $0 : nil }
        case .hourly: return calendar.nextDate(after: after, matching: DateComponents(minute: minute, second: 0), matchingPolicy: .nextTime)
        case .daily: return calendar.nextDate(after: after, matching: time, matchingPolicy: .nextTime)
        case .weekly:
            return weekdays.compactMap { day in
                calendar.nextDate(after: after, matching: DateComponents(hour: hour, minute: minute, second: 0, weekday: day), matchingPolicy: .nextTime)
            }.min()
        case .monthly:
            for ahead in 0...2 {
                guard let start = calendar.dateInterval(of: .month, for: after)?.start, let month = calendar.date(byAdding: .month, value: ahead, to: start),
                      let days = calendar.range(of: .day, in: .month, for: month) else { return nil }
                var parts = calendar.dateComponents([.year, .month], from: month)
                parts.day = min(day, days.count); parts.hour = hour; parts.minute = minute
                if let found = calendar.date(from: parts), found > after { return found }
            }
            return nil
        }
    }

    /// "2:00 AM · Daily".
    public func summary(calendar: Calendar = .current) -> String {
        let clock = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: Date())?.formatted(date: .omitted, time: .shortened) ?? ""
        switch kind {
        case .manually: return "Manually"
        case .once: return "\(clock) · Once, \(date.formatted(date: .abbreviated, time: .omitted))"
        case .hourly: return "Minute \(minute) · Hourly"
        case .daily: return "\(clock) · Daily"
        case .weekly:
            let names = calendar.shortWeekdaySymbols
            return "\(clock) · \(weekdays.sorted().filter { (1...7).contains($0) }.map { names[$0 - 1] }.joined(separator: ", "))"
        case .monthly: return "\(clock) · Monthly, day \(day)"
        }
    }
}

/// A backup or a sync that repeats.
public struct ScheduledTask: Codable, Equatable, Identifiable, Sendable {
    public var id = UUID()
    public var name = ""
    public var isOn = true
    public var rhythm = TaskRepeat()
    public var family = DumpFamily.postgres

    // From: a connection and its databases, or a folder of dump files.
    public var fromConnection: UUID?
    public var databases: [String] = []
    public var tables: [String: [DatabaseFacts.Table]] = [:]
    public var fromFolder: String?
    public var options = SyncOptions()

    // To: a folder, or a connection.
    public var toFolder: String?
    public var pattern = DumpPlan.defaultPattern
    /// 0 keeps every file.
    public var keepLast = 0
    public var gzip = false
    public var toConnection: UUID?
    /// Empty: the name it has in the source.
    public var targetDatabase = ""
    public var createsMissing = true

    // Around a backup.
    public var before = ""
    public var after = ""
    public var afterOnlyWhenWorked = false
    public var timeout = 600

    public var notifies = false
    /// What the user agreed to; `nil` when nobody did yet.
    public var approval: Approval?
    public struct Approval: Codable, Equatable, Sendable {
        /// What was asked, so that a changed task asks again.
        public var subject: String
        /// The tables that may be replaced, "database.table".
        public var replaced: Set<String>
    }

    // What happened.
    public var created = Date()
    /// Up to when the clock was looked at: a time missed after it runs once.
    public var checked = Date()
    /// Files this task made, the oldest first: only these are removed by "Keep the last".
    public var made: [String] = []
    /// Dump files that were restored, with their date.
    public var restored: [String: Date] = [:]

    public init() {}

    public var isSync: Bool { toConnection != nil }

    /// Everything that decides what is written.
    var subject: String {
        var parts = [fromConnection?.uuidString ?? "", fromFolder ?? "", toConnection?.uuidString ?? "", toFolder ?? "", targetDatabase, "\(createsMissing)", before, after]
        parts += databases + tables.sorted { $0.key < $1.key }.flatMap { [$0.key] + $0.value.map(\.title) } + options.flags
        return parts.joined(separator: "\u{1f}")
    }
}

/// One run in the history.
public struct TaskRun: Codable, Equatable, Identifiable, Sendable {
    public enum Outcome: String, Codable, Sendable { case running = "Running", worked = "Worked", failed = "Failed", skipped = "Skipped", stopped = "Stopped" }
    public var id = UUID()
    public var task: UUID
    public var name: String
    public var started = Date()
    public var ended: Date?
    public var outcome = Outcome.running
    /// One line: what was made, or what went wrong.
    public var text = ""
    public var files: [String] = []
    /// The user pressed the button; else it was the clock.
    public var byHand = false
}

/// The tasks and their runs, on disk.
struct TaskFile {
    struct Content: Codable { var tasks: [ScheduledTask] = []; var runs: [TaskRun] = [] }
    static let kept = 20
    let folder: URL
    private var file: URL { folder.appendingPathComponent("tasks.json") }
    private var logs: URL { folder.appendingPathComponent("logs", isDirectory: true) }

    func read() throws -> Content {
        guard FileManager.default.fileExists(atPath: file.path) else { return Content() }
        return try JSONDecoder().decode(Content.self, from: Data(contentsOf: file))
    }
    func write(_ content: Content) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(content).write(to: file, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
    func logFile(_ run: UUID) -> URL { logs.appendingPathComponent("\(run.uuidString).log") }
    func log(_ run: UUID) -> String { (try? String(contentsOf: logFile(run), encoding: .utf8)) ?? "" }
    func write(_ log: String, of run: UUID) {
        try? FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? Data(log.utf8).write(to: logFile(run), options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: logFile(run).path)
    }
    func removeLog(_ run: UUID) { try? FileManager.default.removeItem(at: logFile(run)) }
}
