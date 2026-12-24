import Foundation
import Observation

/// The statements of a SQL file, and what in it cannot be run from here.
public enum SQLDump {
    /// The statements in the order of the file. On MySQL a comment of the kind `/*!40101 ... */` standing alone is
    /// a statement too: the server runs what is in it.
    public static func statements(in text: String, mysql: Bool) -> [String] {
        // pg_dump brackets its output with \restrict and \unrestrict, which only tell psql to refuse
        // other backslash commands: leaving them out changes nothing.
        let text = text.replacingOccurrences(of: #"(?m)^\\(un)?restrict\b.*$"#, with: "", options: .regularExpression)
        let whole = text as NSString
        var ranges = SQLScanner.statements(in: text, backslashEscapes: mysql)
        if mysql, let pattern = try? NSRegularExpression(pattern: "/\\*!.*?\\*/", options: [.dotMatchesLineSeparators]) {
            var gaps: [NSRange] = []
            var cursor = 0
            for range in ranges {
                if range.location > cursor { gaps.append(NSRange(location: cursor, length: range.location - cursor)) }
                cursor = range.location + range.length
            }
            if cursor < whole.length { gaps.append(NSRange(location: cursor, length: whole.length - cursor)) }
            for gap in gaps {
                ranges.append(contentsOf: pattern.matches(in: text, range: gap).map(\.range))
            }
            ranges.sort { $0.location < $1.location }
        }
        return ranges.map { whole.substring(with: $0) }
    }

    /// A statement without the comments and space in front of it.
    public static func body(of statement: String) -> Substring {
        var rest = Substring(statement)
        while true {
            rest = rest.drop(while: { $0.isWhitespace })
            if rest.hasPrefix("--") || rest.hasPrefix("#") {
                rest = rest.drop(while: { $0 != "\n" })
            } else if rest.hasPrefix("/*") {
                guard let end = rest.range(of: "*/") else { return "" }
                rest = rest[end.upperBound...]
            } else {
                return rest
            }
        }
    }

    /// COPY with the rows on the connection itself, which only a command line tool can feed or take.
    public static func isClientCopy(_ statement: String) -> Bool {
        let start = String(body(of: statement).prefix(4000))
        return start.range(of: #"^COPY\b[\s\S]*\b(FROM\s+STDIN|TO\s+STDOUT)\b"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Why the file cannot be run as it is, or `nil`: commands of the command line tools are not SQL.
    public static func refusal(of statements: [String]) -> String? {
        for statement in statements {
            let start = String(body(of: statement).prefix(200))
            if start.hasPrefix("\\") {
                return "This file has commands of the psql command line tool (such as \(start.prefix(while: { !$0.isWhitespace }))), which are not SQL and cannot be run here. Restore it with psql, or make the dump again with plain INSERT statements (pg_dump --inserts)."
            }
            if isClientCopy(statement) {
                return "This file loads its rows with COPY ... FROM stdin, which only the psql command line tool can run. Restore it with psql, or make the dump again with plain INSERT statements (pg_dump --inserts)."
            }
            if start.range(of: #"^DELIMITER\s"#, options: [.regularExpression, .caseInsensitive]) != nil {
                return "This file changes the statement delimiter (DELIMITER), a command of the mysql command line tool that cannot be run here. Restore it with mysql."
            }
        }
        return nil
    }
}

/// The window that runs a SQL file, statement by statement.
@MainActor
@Observable
public final class SQLDumpImportModel {
    public static let previewLimit = 100_000

    public let file: URL
    public var encoding = FileImportModel.Encoding.utf8 { didSet { reread() } }
    public var ignoreErrors = false
    /// The start of the file, as the chosen encoding reads it.
    public private(set) var preview = ""
    public private(set) var previewIsWhole = true
    public private(set) var problem: String?
    public private(set) var isRunning = false
    public private(set) var done = 0
    public private(set) var total = 0
    /// The statements that failed while errors were ignored: their number in the file and what the server said.
    public private(set) var errors: [String] = []
    public private(set) var errorCount = 0
    public private(set) var result: String?
    /// Set when the run ended with errors that were ignored.
    public private(set) var finishedWithErrors = false

    @ObservationIgnored private let runner: QueryRunning
    @ObservationIgnored private var data = Data()
    @ObservationIgnored private var cancelled = false
    @ObservationIgnored var confirm: ([String]) async -> Bool = { _ in true }
    @ObservationIgnored var onImported: () async -> Void = {}
    /// A setting of the session that a dump changes and that is put back afterwards: the statement that reads
    /// it, and the one that sets it to what was read. pg_dump empties the search path.
    @ObservationIgnored var kept: (read: String, restore: (String) -> String)?

    init(file: URL, runner: QueryRunning) {
        self.file = file
        self.runner = runner
        do {
            data = try Data(contentsOf: file, options: .mappedIfSafe)
        } catch {
            problem = "The file cannot be read: \(error.localizedDescription)"
        }
        reread()
    }

    public var title: String {
        "Import \(file.lastPathComponent) (\(ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file)))"
    }

    private func text() -> String? {
        if data.isEmpty {
            if problem == nil { problem = "The file is empty." }
            return nil
        }
        if data.starts(with: Array("PGDMP".utf8)) {
            problem = "This is a dump in pg_dump's own format, not SQL text. Restore it with Tools > Restore database (Legacy)..."
            return nil
        }
        var data = data
        if data.starts(with: [0x1F, 0x8B]) {
            guard let plain = GzipFile.unpacked(data) else {
                problem = "The file is packed with gzip, but it is damaged or not whole."
                return nil
            }
            data = plain
        }
        guard let text = String(data: data, encoding: encoding.value) else {
            problem = "The file cannot be read as \(encoding.rawValue). Choose another encoding. A dump in a tool's own format is not SQL text: restore it with Tools > Restore database (Legacy)..."
            return nil
        }
        return text
    }

    private func reread() {
        problem = nil
        result = nil
        guard let text = text() else {
            preview = ""
            return
        }
        previewIsWhole = text.count <= Self.previewLimit
        preview = previewIsWhole ? text : String(text.prefix(Self.previewLimit))
    }

    public func cancel() {
        cancelled = true
        if isRunning { Task { await runner.cancelQuery() } }
    }

    /// Runs the file. Nothing is undone when it stops: the statements before the stop have run.
    public func run() async {
        guard !isRunning else { return }
        problem = nil
        result = nil
        guard let text = text() else { return }
        let statements = SQLDump.statements(in: text, mysql: runner.usesBackslashEscapes)
        if statements.isEmpty {
            problem = "No statement found in the file."
            return
        }
        if let refusal = SQLDump.refusal(of: statements) {
            problem = refusal
            return
        }
        isRunning = true
        cancelled = false
        done = 0
        total = statements.count
        errors = []
        errorCount = 0
        finishedWithErrors = false
        defer { isRunning = false }
        let task = BackgroundTasks.shared.begin(
            .import, "Import \(file.lastPathComponent)",
            progress: { [weak self] in self.map { "\($0.done.formatted()) of \($0.total.formatted()) statements" } ?? "" }, stop: { [weak self] in self?.cancel() }
        )
        defer { BackgroundTasks.shared.end(task, result: result, problem: problem, stopped: cancelled && problem == nil) }
        // Safe mode is asked with the first statements of the file.
        var sample = Array(statements.prefix(20))
        if statements.count > sample.count { sample.append("-- and \((statements.count - sample.count).formatted()) more statements of \(file.lastPathComponent)") }
        guard await confirm(sample) else {
            problem = "Nothing was run: the import was not confirmed."
            return
        }
        var before: String?
        if let kept {
            if case .text(let value)? = await runner.run(sql: kept.read, maxRows: 1).results.first?.rows.first?.first { before = value }
        }
        func restoreSession() async {
            if let kept, let before { _ = await runner.run(sql: kept.restore(before), maxRows: 1) }
        }
        for (index, statement) in statements.enumerated() {
            if cancelled { break }
            let outcome = await runner.run(sql: statement, maxRows: 1)
            // A statement that was under way when Stop was pressed may still have finished: then it counts.
            if outcome.cancelled || (cancelled && outcome.failure != nil) { break }
            if let failure = outcome.failure {
                let begins = statement.prefix(120).replacingOccurrences(of: "\n", with: " ")
                if !ignoreErrors {
                    let before = done == 0 ? "No statement ran before it." : "The \(done.formatted()) statement\(done == 1 ? "" : "s") before it ran and \(done == 1 ? "is" : "are") not undone."
                    problem = "The import stopped at statement \((index + 1).formatted()) of \(total.formatted()): \(failure)\nIt begins: \(begins)\n\(before)"
                    await restoreSession()
                    if done > 0 { await onImported() }
                    return
                }
                errorCount += 1
                if errors.count < 5 { errors.append("Statement \((index + 1).formatted()): \(failure) It begins: \(begins)") }
            } else {
                done += 1
            }
            if index % 50 == 49 { await Task.yield() }
        }
        await restoreSession()
        await onImported()
        let ran = "\(done.formatted()) of \(total.formatted()) statement\(total == 1 ? "" : "s") ran"
        if cancelled {
            result = "Stopped. \(ran) and \(done == 1 ? "is" : "are") not undone."
        } else if errorCount > 0 {
            finishedWithErrors = true
            result = "The import finished with \(errorCount.formatted()) error\(errorCount == 1 ? "" : "s"): \(ran)."
        } else {
            result = "Imported \(file.lastPathComponent): \(total.formatted()) statement\(total == 1 ? "" : "s") ran."
        }
    }
}
