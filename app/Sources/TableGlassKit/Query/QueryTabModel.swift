import Foundation
import Observation

/// One SQL editor tab: its text, what ran, and what came back.
@MainActor
@Observable
public final class QueryTabModel {
    public enum Scope: String, CaseIterable, Sendable {
        case current = "Run Current"
        case all = "Run All"

        public var keys: String { self == .current ? "⌘↵" : "⇧⌘↵" }
    }

    /// What one statement did.
    @MainActor
    public struct Entry: Identifiable {
        public enum Outcome {
            case rows(TableGridModel)
            case done(String)
            case failed(String)
        }

        public let id = UUID()
        /// Counted from 1 over the statements of this run.
        public let number: Int
        public let sql: String
        public let outcome: Outcome
        public let elapsedMs: Double

        public var grid: TableGridModel? {
            if case .rows(let grid) = outcome { return grid }
            return nil
        }

        public var isFailure: Bool {
            if case .failed = outcome { return true }
            return false
        }

        /// One line for the message list.
        public var summary: String {
            switch outcome {
            case .rows(let grid):
                let count = grid.resultRowCount
                return "\(count.formatted()) \(count == 1 ? "row" : "rows")\(grid.resultWasCut ? " (the limit; more were left out)" : "")"
            case .done(let text): return text
            case .failed(let text): return text
            }
        }
    }

    public static let rowLimits: [Int?] = [nil, 100, 500, 1000, 5000, 10000, 50000, 100_000, 500_000]

    public var text = "" {
        didSet { if text != oldValue { noteFileState() } }
    }
    /// The file the text was opened from or saved to.
    public private(set) var fileURL: URL?
    /// The text as it is in the file.
    @ObservationIgnored private var savedText = ""
    @ObservationIgnored private var toldUnsaved = false
    /// Told when the file, or whether it has unsaved changes, changes.
    @ObservationIgnored public var onFileStateChanged: (() -> Void)?
    /// Counts up when the text was set from outside the editor, so the editor takes over the selection too.
    public private(set) var textRevision = 0
    /// The selection of the editor, in UTF-16 units; set by the text view.
    public var selection = NSRange(location: 0, length: 0)
    /// Keep at most this many rows of a statement; `nil` keeps all.
    public var rowLimit: Int? = 1000
    public var defaultScope = Scope.current
    /// Stop at the first statement that fails; off: go on with the next ones.
    public var returnOnError = true

    public private(set) var isRunning = false
    public private(set) var entries: [Entry] = []
    /// The result set shown; `nil` shows the messages.
    public var shownEntry: UUID?
    /// One line under the editor about the last run.
    public private(set) var status = ""
    public private(set) var statusIsError = false

    @ObservationIgnored public var runner: QueryRunning?
    /// The names of the database, for suggestions; asked each time, so it is always the current list.
    @ObservationIgnored public var catalog: () -> CompletionCatalog = { CompletionCatalog() }
    /// Told every statement that runs, for the console log and the history.
    @ObservationIgnored public var onStatement: ((String, String) -> Void)?
    @ObservationIgnored private var cancelRequested = false

    public init(runner: QueryRunning?) {
        self.runner = runner
    }

    // MARK: Text from outside, and files

    public var hasUnsavedChanges: Bool { fileURL != nil && text != savedText }

    private func noteFileState() {
        if hasUnsavedChanges != toldUnsaved {
            toldUnsaved = hasUnsavedChanges
            onFileStateChanged?()
        }
    }

    /// Puts text at the caret, in place of the selection.
    public func insert(_ addition: String) {
        let whole = text as NSString
        let location = min(selection.location, whole.length)
        let range = NSRange(location: location, length: min(selection.length, whole.length - location))
        selection = NSRange(location: location + (addition as NSString).length, length: 0)
        text = whole.replacingCharacters(in: range, with: addition)
        textRevision += 1
    }

    /// Shows the text of a file; saving writes back to it.
    public func attach(_ url: URL, text contents: String) {
        fileURL = url
        savedText = contents
        if text != contents {
            text = contents
            selection = NSRange(location: 0, length: 0)
            textRevision += 1
        }
        toldUnsaved = false
        onFileStateChanged?()
    }

    /// The file was renamed; the text stays as it is.
    public func fileMoved(to url: URL) {
        fileURL = url
        onFileStateChanged?()
    }

    public func save(to url: URL? = nil) throws {
        guard let target = url ?? fileURL else { return }
        do {
            try Data(text.utf8).write(to: target, options: .atomic)
        } catch {
            throw ConnectionFailure("\(target.lastPathComponent) could not be saved: \(error.localizedDescription)")
        }
        fileURL = target
        savedText = text
        toldUnsaved = false
        onFileStateChanged?()
    }

    public static func label(for limit: Int?) -> String {
        limit.map { "Limit \($0.formatted()) rows" } ?? "No limit"
    }

    /// The result in front, `nil` while the messages are.
    public var shownGrid: TableGridModel? { entries.first { $0.id == shownEntry }?.grid }

    /// The names of the result tabs: the comment written before the statement ("-- Orders of May"), else "Query 1" and so on.
    public static func resultTitle(_ sql: String, position: Int) -> String {
        let first = sql.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "\n").first.map(String.init) ?? ""
        guard first.hasPrefix("--") else { return "Query \(position)" }
        let name = first.drop { $0 == "-" }.trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? "Query \(position)" : name.count > 40 ? name.prefix(39) + "…" : name
    }

    public var resultEntries: [Entry] { entries.filter { $0.grid != nil } }

    /// The statements a run would take: the selected text if any, else the statement at the caret or all of them.
    public func statements(for scope: Scope) -> [String] {
        let whole = text as NSString
        let escapes = runner?.usesBackslashEscapes ?? false
        if runner?.splitsByLine == true {
            if selection.length > 0, selection.location + selection.length <= whole.length {
                return RedisText.commandLines(in: whole.substring(with: selection))
            }
            switch scope {
            case .all: return RedisText.commandLines(in: text)
            case .current: return RedisText.commandLine(at: selection.location, in: text).map { [$0] } ?? []
            }
        }
        if let runner, runner.statementRanges(in: "") != nil {
            if selection.length > 0, selection.location + selection.length <= whole.length {
                let part = whole.substring(with: selection)
                return (runner.statementRanges(in: part) ?? []).map { (part as NSString).substring(with: $0) }
            }
            let ranges = runner.statementRanges(in: text) ?? []
            switch scope {
            case .all: return ranges.map { whole.substring(with: $0) }
            case .current:
                // The statement the caret is in or right after, else the next one on its line.
                let caret = min(selection.location, whole.length)
                let line = whole.lineRange(for: NSRange(location: caret, length: 0))
                let found = ranges.last { $0.location <= caret && caret <= $0.location + $0.length }
                    ?? ranges.last { $0.location + $0.length <= caret && $0.location + $0.length >= line.location }
                    ?? ranges.first { $0.location >= caret && $0.location < line.location + line.length }
                return found.map { [whole.substring(with: $0)] } ?? []
            }
        }
        if selection.length > 0, selection.location + selection.length <= whole.length {
            let part = whole.substring(with: selection)
            return SQLScanner.statements(in: part, backslashEscapes: escapes).map { (part as NSString).substring(with: $0) }
        }
        switch scope {
        case .all:
            return SQLScanner.statements(in: text, backslashEscapes: escapes).map { whole.substring(with: $0) }
        case .current:
            return SQLScanner.statement(at: min(selection.location, whole.length), in: text, backslashEscapes: escapes).map { [whole.substring(with: $0)] } ?? []
        }
    }

    /// A change the editor's text view is asked to make, so that it can be undone there.
    public private(set) var editRequest: TextEdit?
    public private(set) var editRevision = 0

    /// Beautify, Uglify and the comment toggles.
    /// Whether the text is SQL: only then can it be laid out (Beautify), explained and completed.
    public var isSQL: Bool { (runner?.language ?? .sql) == .sql }

    /// What an empty editor says.
    public var placeholder: String {
        switch runner?.language ?? .sql {
        case .sql: "Type SQL here. ⌘↩ runs the statement at the caret, ⇧⌘↩ runs all."
        case .redis: "Type commands here, one per line: GET user:1. ⌘↩ runs the line at the caret, ⇧⌘↩ runs all."
        case .mongo: "Type statements here: db.orders.find({status: \"paid\"}).limit(10). ⌘↩ runs the one at the caret, ⇧⌘↩ runs all."
        }
    }

    /// The pane under the editor with the bar and the results; "Toggle Query Results Pane" hides it.
    public var showsResults = true

    public func perform(_ action: EditorAction) {
        if action == .beautify || action == .uglify, !isSQL { return }
        do {
            guard let edit = try SQLEditing.edit(action, text: text, selection: selection, backslashEscapes: runner?.usesBackslashEscapes ?? false) else { return }
            editRequest = edit
            editRevision += 1
            if statusIsError { status = "" }
        } catch {
            fail(error.localizedDescription)
        }
    }

    public var caretText: String { SQLEditing.position(in: text, selection: selection) }

    public var canExplain: Bool { runner?.explainPrefix != nil }

    /// Asked before statements are sent; `false` keeps them here (the connection's safe mode).
    @ObservationIgnored public var confirm: (([String]) async -> Bool)?

    public func run(_ scope: Scope, explain: Bool = false) async {
        guard !isRunning else { return }
        guard let runner else {
            fail("Not connected. Press ⇧⌘R to connect again.")
            return
        }
        var statements = statements(for: scope)
        if explain {
            guard let prefix = runner.explainPrefix else {
                fail("This kind of database has no EXPLAIN.")
                return
            }
            statements = statements.map { $0.lowercased().hasPrefix("explain") ? $0 : prefix + $0 }
        }
        guard !statements.isEmpty else {
            fail(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Type a query first." : "There is no statement to run here.")
            return
        }
        // Alert Mode and Safe Mode ask first.
        if let confirm {
            isRunning = true
            let goOn = await confirm(statements)
            isRunning = false
            guard goOn else {
                status = "Not sent."
                statusIsError = false
                return
            }
        }
        isRunning = true
        cancelRequested = false
        entries = []
        shownEntry = nil
        status = statements.count == 1 ? "Running..." : "Running \(statements.count) statements..."
        statusIsError = false
        let began = Date()
        var failures = 0
        var stopped = false
        for (position, sql) in statements.enumerated() {
            if cancelRequested { stopped = true; break }
            let outcome = await runner.run(sql: sql, maxRows: rowLimit)
            for result in outcome.results {
                entries.append(entry(position + 1, sql, result))
            }
            if let failure = outcome.failure {
                failures += 1
                let text = outcome.cancelled ? "Cancelled." : failure
                entries.append(Entry(number: position + 1, sql: sql, outcome: .failed(text), elapsedMs: 0))
                onStatement?(sql, text)
                if outcome.cancelled || returnOnError { stopped = position < statements.count - 1 || outcome.cancelled; break }
            } else {
                onStatement?(sql, outcome.results.last.map { summary(of: $0) } ?? "Done")
            }
        }
        isRunning = false
        let elapsed = Date().timeIntervalSince(began) * 1000
        let sets = resultEntries
        shownEntry = failures > 0 ? nil : sets.last?.id
        if let failed = entries.last(where: \.isFailure) {
            statusIsError = true
            status = failed.summary + (stopped && statements.count > 1 ? " · Stopped at statement \(failed.number) of \(statements.count)." : "")
        } else if statements.count == 1, let only = entries.last {
            status = "\(only.summary) · \(Self.time(elapsed))"
        } else {
            status = "\(statements.count) statements · \(Self.time(elapsed))"
        }
    }

    /// Stops the running statement; the statements after it are not run.
    public func cancel() async {
        guard isRunning else { return }
        cancelRequested = true
        await runner?.cancelQuery()
    }

    private func fail(_ message: String) {
        status = message
        statusIsError = true
    }

    private func summary(of result: QueryResult) -> String {
        if !result.columns.isEmpty {
            return "\(result.rows.count.formatted()) \(result.rows.count == 1 ? "row" : "rows")"
        }
        if let changed = result.rowsAffected {
            return "\(changed.formatted()) \(changed == 1 ? "row" : "rows") affected"
        }
        return "Done"
    }

    private func entry(_ number: Int, _ sql: String, _ result: QueryResult) -> Entry {
        guard !result.columns.isEmpty else {
            return Entry(number: number, sql: sql, outcome: .done(summary(of: result)), elapsedMs: result.elapsedMs)
        }
        let grid = TableGridModel(
            table: "Result \(number)", schema: nil, browser: ResultRows(columns: result.columns, rows: result.rows),
            readOnlyReason: ResultRows.readOnlyReason, isQueryResult: true, limit: max(result.rows.count, 1)
        )
        grid.resultRowCount = result.rows.count
        grid.resultWasCut = result.truncated
        return Entry(number: number, sql: sql, outcome: .rows(grid), elapsedMs: result.elapsedMs)
    }

    static func time(_ ms: Double) -> String {
        ms < 1000 ? "\(Int(ms.rounded())) ms" : String(format: "%.2f s", ms / 1000)
    }
}
