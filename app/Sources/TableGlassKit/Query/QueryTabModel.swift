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

        public fileprivate(set) var id = UUID()
        /// Counted from 1 over the statements of this run.
        public let number: Int
        public let sql: String
        public let outcome: Outcome
        public let elapsedMs: Double
        /// The row limit it ran with, when the statement can be run again for more rows.
        public fileprivate(set) var block: Int?
        /// The rows as they came, for its chart.
        fileprivate var rows: ResultRows?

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
        didSet {
            if text != oldValue {
                noteFileState()
                onTextChanged?()
                if savesNextChange {
                    savesNextChange = false
                    onAutoSave?()
                }
            }
        }
    }
    /// The file the text was opened from or saved to.
    public private(set) var fileURL: URL?
    /// The text as it is in the file.
    @ObservationIgnored private var savedText = ""
    @ObservationIgnored private var toldUnsaved = false
    /// The text is about to be laid out; the file is written after that, when files are saved by themselves.
    @ObservationIgnored private var savesNextChange = false
    @ObservationIgnored public var onAutoSave: (() -> Void)?
    /// Told when the file, or whether it has unsaved changes, changes.
    @ObservationIgnored public var onFileStateChanged: (() -> Void)?
    /// Counts up when the text was set from outside the editor, so the editor takes over the selection too.
    public private(set) var textRevision = 0
    /// The selection of the editor, in UTF-16 units; set by the text view.
    public var selection = NSRange(location: 0, length: 0)
    /// Keep at most this many rows of a statement; `nil` keeps all.
    public var rowLimit: Int? = 1000 {
        didSet { if rowLimit != oldValue { onRowLimit?(rowLimit) } }
    }
    @ObservationIgnored public var onRowLimit: ((Int?) -> Void)?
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
    /// Writes to the tables that results come from; `nil`: results are only read.
    @ObservationIgnored public var writer: () -> TableBrowsing? = { nil }
    /// Told the statements a commit of a result ran, and the values from before.
    @ObservationIgnored public var onCommitted: (([String], [String]) -> Void)?
    @ObservationIgnored private var opening: [Task<Void, Never>] = []

    /// Puts a chart and the query it draws on a Metrics Board: the given one, or a new one.
    @ObservationIgnored public var onAddToBoard: ((ChartSpec, String, UUID?) -> Void)?

    /// Puts the chart in front on a board.
    public func addChartToBoard(_ board: UUID?) {
        guard let entry = shown, let chart = shownChart else { return }
        onAddToBoard?(chart.spec, entry.sql, board)
    }

    /// Waits until it is known which results can be changed.
    func settle() async { for task in opening { await task.value } }

    // MARK: Charts

    private var charts: [UUID: ResultChart] = [:]
    /// The chart last drawn, for the next result with the same columns.
    @ObservationIgnored private var lastChart: (columns: [String], spec: ChartSpec, isShown: Bool)?

    /// The chart of the result in front, when it is shown in place of the rows.
    public var shownChart: ResultChart? { shownEntry.flatMap { charts[$0] }.flatMap { $0.isShown ? $0 : nil } }

    /// Between the rows and the chart of the result in front.
    public func showChart(_ shows: Bool) {
        guard let entry = shown, let rows = entry.rows else { return }
        let table = ChartTable(columns: rows.columns, rows: rows.rows)
        if let chart = charts[entry.id] {
            // The rows may have been changed since.
            if shows { chart.use(table) }
            chart.isShown = shows
        } else if shows {
            let chart = ResultChart(table: table, spec: .suggested(for: table))
            chart.isShown = true
            charts[entry.id] = chart
        }
    }

    /// A new result gets the chart its query asks for in a comment, else the one its predecessor had.
    private func drawChart(for entry: Entry) {
        guard let rows = entry.rows else { return }
        let table = ChartTable(columns: rows.columns, rows: rows.rows)
        if let asked = ChartSpec.find(in: entry.sql) {
            var spec = asked
            let suggested = ChartSpec.suggested(for: table)
            if spec.x.isEmpty { spec.x = suggested.x }
            if spec.ys.isEmpty { spec.ys = suggested.ys }
            // As the result writes its columns.
            spec.x = table.index(of: spec.x).map { table.columns[$0] } ?? spec.x
            spec.ys = spec.ys.map { name in table.index(of: name).map { table.columns[$0] } ?? name }
            let chart = ResultChart(table: table, spec: spec)
            chart.isShown = true
            charts[entry.id] = chart
        } else if let lastChart, lastChart.columns == table.columns {
            let chart = ResultChart(table: table, spec: lastChart.spec)
            chart.isShown = lastChart.isShown
            charts[entry.id] = chart
        }
    }

    private func rememberChart() {
        guard let entry = entries.last(where: { charts[$0.id] != nil }), let chart = charts[entry.id] else { return }
        lastChart = (chart.table.columns, chart.spec, chart.isShown)
    }

    /// The results with changes that wait for Commit.
    public var changedResults: [TableGridModel] {
        (pinned.map(\.entry) + entries.filter { entry in !pinned.contains { $0.id == entry.id } }).compactMap(\.grid).filter(\.hasChanges)
    }

    private static let holdText = "Commit or discard first."
    @ObservationIgnored private var statusBefore = ("", false)

    /// Nothing waits any more: the line under the editor goes back to what it said.
    private func changesMoved() {
        if status == Self.holdText, changedResults.isEmpty { (status, statusIsError) = statusBefore }
        onFileStateChanged?()
    }

    /// Says so when changes of a result that is about to go still wait.
    private func holdsChanges(_ going: [Entry]) -> Bool {
        guard let grid = going.lazy.compactMap(\.grid).first(where: \.hasChanges) else { return false }
        // The line under the editor is short: the grid says it in full.
        if status != Self.holdText { statusBefore = (status, statusIsError) }
        fail(Self.holdText)
        grid.editProblem = "The changes of this result are not saved. Commit them (⌘S) or discard them (⇧⌘⌫) first."
        return true
    }
    /// The names of the database, for suggestions; asked each time, so it is always the current list.
    @ObservationIgnored public var catalog: () -> CompletionCatalog = { CompletionCatalog() }
    /// Told every statement that runs, for the console log and the history.
    @ObservationIgnored public var onStatement: ((String, String) -> Void)?
    /// How long the statement took that `onStatement` tells of, and whether it failed.
    @ObservationIgnored public private(set) var statementMs: Double?
    @ObservationIgnored public private(set) var statementFailed = false
    @ObservationIgnored private var cancelRequested = false
    @ObservationIgnored public var settings = EditorSettings.shared
    /// Told every change of the text, to keep it for the next time.
    @ObservationIgnored public var onTextChanged: (() -> Void)?
    /// Its place among the editor tabs whose text is kept; `nil`: not kept.
    @ObservationIgnored public var keptPosition: Int?
    /// The Variables window, while it is open.
    public private(set) var variables: QueryVariables?
    /// "Export Results from All Tabs", while its window is open.
    public var resultsExport: ResultsExportModel?
    /// What the parts of an export's file name stand for.
    @ObservationIgnored var exportPlace: () -> FileNamePattern.Place = { .init() }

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

    public enum OnDisk: Equatable { case same, changed(String), missing }

    /// The file as it is now, against the text last read from or written to it.
    public var fileOnDisk: OnDisk {
        guard let fileURL else { return .same }
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return .missing }
        // A file that cannot be read now is not a changed one.
        guard let now = try? QueryLibrary.text(of: fileURL) else { return .same }
        return now == savedText ? .same : .changed(now)
    }

    /// Goes on without a file.
    public func detach() {
        fileURL = nil
        savedText = ""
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
    public var shownGrid: TableGridModel? { shown?.grid }

    private var shown: Entry? { resultTabs.first { $0.id == shownEntry }?.entry }

    // MARK: Result tabs

    /// The value of `shownEntry` for the tab that lists every result.
    public static let togetherID = UUID()
    /// More statements than this and their results share one tab.
    public static let mostResultTabs = 100

    public struct ResultTab: Identifiable {
        public let title: String
        public fileprivate(set) var entry: Entry
        public let isPinned: Bool
        public var id: UUID { entry.id }
    }

    private var pinned: [ResultTab] = []
    /// The results of the last run are listed in one tab, not in a tab each.
    public private(set) var showsTogether = false

    /// The results of the last run, titled; the pinned ones among them too.
    public var lastResults: [ResultTab] {
        resultEntries.enumerated().map { position, entry in
            ResultTab(title: Self.resultTitle(entry.sql, position: position + 1), entry: entry, isPinned: false)
        }
    }

    /// The tabs with one result: the pinned ones, then those of the last run.
    public var resultTabs: [ResultTab] {
        pinned + (showsTogether ? [] : lastResults.filter { tab in !pinned.contains { $0.id == tab.id } })
    }

    /// A pinned result stays when the next query runs.
    public func togglePin(_ id: UUID) {
        if let index = pinned.firstIndex(where: { $0.id == id }) {
            if !entries.contains(where: { $0.id == id }), holdsChanges([pinned[index].entry]) { return }
            pinned.remove(at: index)
            // One of an earlier run is gone now.
            if shownEntry == id, !resultTabs.contains(where: { $0.id == id }) {
                shownEntry = showsTogether ? Self.togetherID : resultTabs.last?.id
            }
        } else if let tab = resultTabs.first(where: { $0.id == id }) {
            pinned.append(ResultTab(title: tab.title, entry: tab.entry, isPinned: true))
        }
    }

    /// Whether the result in front was cut at the row limit and its statement only reads.
    public var canLoadMore: Bool { !isRunning && runner != nil && shown?.grid?.resultWasCut == true && shown?.block != nil }

    /// Runs the statement of the result in front again, for as many rows more as the limit was, and shows the first new one.
    public func loadMore() async {
        guard canLoadMore, let runner, let old = shown, let grid = old.grid, let block = old.block, !holdsChanges([old]) else { return }
        isRunning = true
        cancelRequested = false
        defer { isRunning = false }
        let before = grid.resultRowCount
        let began = Date()
        let outcome = await StatementLog.$isTyped.withValue(true) { await runner.run(sql: old.sql, maxRows: before + block) }
        statementMs = Date().timeIntervalSince(began) * 1000
        statementFailed = outcome.failure != nil
        guard outcome.failure == nil, let result = outcome.results.first else {
            fail(outcome.cancelled ? "Cancelled." : outcome.failure ?? "The server sent no rows.")
            onStatement?(old.sql, status)
            return
        }
        onStatement?(old.sql, summary(of: result))
        var new = entry(old.number, old.sql, result, limit: before + block)
        new.id = old.id
        new.block = block
        guard let shownNow = new.grid else { return }
        await shownNow.load()
        if let index = entries.firstIndex(where: { $0.id == old.id }) { entries[index] = new }
        if let index = pinned.firstIndex(where: { $0.id == old.id }) { pinned[index].entry = new }
        charts[old.id]?.use(ChartTable(columns: result.columns, rows: result.rows))
        shownNow.showCell(row: before, column: 0)
        status = new.summary
        statusIsError = false
    }

    /// A statement that can run twice without doing anything twice.
    static func onlyReads(_ sql: String, backslashEscapes: Bool = false) -> Bool {
        let text = sql as NSString
        let words = SQLScanner.tokens(in: sql, backslashEscapes: backslashEscapes).filter { $0.kind == .word }.map { text.substring(with: $0.range).lowercased() }
        guard let first = words.first, ["select", "with", "table", "values", "show"].contains(first) else { return false }
        let writes: Set<String> = ["insert", "update", "delete", "merge", "into", "call", "nextval", "setval"]
        return !words.contains(where: writes.contains)
    }

    public func exportAllResults() {
        let tabs = pinned + lastResults.filter { tab in !pinned.contains { $0.id == tab.id } }
        resultsExport = ResultsExportModel(results: tabs.compactMap { tab in tab.entry.grid.map { (tab.title, $0) } })
    }

    // MARK: Parameters

    /// Asks for the values of the parameters in the statements; `nil` when the user cancelled.
    private func filled(_ statements: [String]) async -> [String]? {
        guard isSQL, settings.asksParameters else { return statements }
        let format = settings.parameterFormat
        // A question mark has no name: it is counted through all statements.
        var counted = 0
        let places = statements.map { sql in
            let found = QueryParameters.places(
                in: sql, format: format, insideQuotes: settings.parametersInQuotes, backslashEscapes: runner?.usesBackslashEscapes ?? false
            )
            guard format == .question else { return found }
            defer { counted += found.count }
            return found.enumerated().map { QueryParameters.Place(range: $1.range, name: "\(counted + $0 + 1)") }
        }
        var names: [String] = []
        for place in places.joined() where !names.contains(place.name) { names.append(place.name) }
        guard !names.isEmpty else { return statements }
        let values: [String: String]? = await withCheckedContinuation { waiting in
            variables = QueryVariables(names: names, remembered: settings.parameterValues) { waiting.resume(returning: $0) }
        }
        variables = nil
        guard let values else { return nil }
        settings.parameterValues.merge(values) { _, new in new }
        return zip(statements, places).map { QueryParameters.fill($0, places: $1, values: values) }
    }

    /// The names of the result tabs: the comment written before the statement ("-- Orders of May"), else "Query 1" and so on.
    public static func resultTitle(_ sql: String, position: Int) -> String {
        // The comment that asks for a chart is not a name.
        let first = sql.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty && !($0.hasPrefix("-") && ChartSpec.find(in: $0) != nil) } ?? ""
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
                let found = Self.statement(at: min(selection.location, whole.length), of: ranges, in: whole)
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

    /// The part of the text ⌘↩ would run with the caret there.
    public func statementRange(in text: String, selection: NSRange) -> NSRange? {
        guard selection.length == 0 else { return nil }
        let whole = text as NSString
        let caret = min(selection.location, whole.length)
        let line = whole.lineRange(for: NSRange(location: caret, length: 0))
        if runner?.splitsByLine == true { return RedisText.commandLine(at: caret, in: text) == nil ? nil : line }
        if let ranges = runner?.statementRanges(in: text) { return Self.statement(at: caret, of: ranges, in: whole) }
        return SQLScanner.statement(at: caret, in: text, backslashEscapes: runner?.usesBackslashEscapes ?? false)
    }

    /// The statement the caret is in or right after, else the next one on its line.
    private static func statement(at caret: Int, of ranges: [NSRange], in text: NSString) -> NSRange? {
        let line = text.lineRange(for: NSRange(location: caret, length: 0))
        return ranges.last { $0.location <= caret && caret <= $0.location + $0.length }
            ?? ranges.last { $0.location + $0.length <= caret && $0.location + $0.length >= line.location }
            ?? ranges.first { $0.location >= caret && $0.location < line.location + line.length }
    }

    /// What the Vim key binding says: its mode and the command being typed.
    public var vimState = ""

    /// A change the editor's text view is asked to make, so that it can be undone there.
    public private(set) var editRequest: TextEdit?
    public private(set) var editRevision = 0

    /// Beautify, Uglify and the comment toggles.
    /// Whether the text is SQL: only then can it be laid out (Beautify), explained and completed.
    public var isSQL: Bool { (runner?.language ?? .sql) == .sql }

    /// MongoDB: whether the text is command documents ("Mongo Command") and not the shell's JavaScript.
    public var usesCommands = false { didSet { if usesCommands != oldValue { onSyntax?(usesCommands) } } }
    @ObservationIgnored public var onSyntax: ((Bool) -> Void)?
    /// `use name` of the shell.
    @ObservationIgnored public var onUseDatabase: ((String) async -> Void)?
    public var isMongo: Bool { runner?.language == .mongo }

    /// What an empty editor says.
    public var placeholder: String {
        switch runner?.language ?? .sql {
        case .sql: "Type SQL here. ⌘↩ runs the statement at the caret, ⇧⌘↩ runs all."
        case .redis: "Type commands here, one per line: GET user:1. ⌘↩ runs the line at the caret, ⇧⌘↩ runs all."
        case .mongo where usesCommands: "Type command documents here: {find: \"orders\", limit: 10}. ⌘↩ runs the one at the caret, ⇧⌘↩ runs all."
        case .mongo: "Type statements here: db.orders.find({status: \"paid\"}).limit(10). ⌘↩ runs the one at the caret, ⇧⌘↩ runs all."
        }
    }

    /// The pane under the editor with the bar and the results; "Toggle Query Results Pane" hides it.
    public var showsResults = true

    public func perform(_ action: EditorAction) {
        if action == .beautify || action == .uglify, !isSQL { return }
        do {
            guard let edit = try SQLEditing.edit(action, text: text, selection: selection, backslashEscapes: runner?.usesBackslashEscapes ?? false, indent: settings.indent, layout: settings.layout) else { return }
            savesNextChange = action == .beautify || action == .uglify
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
        guard !isRunning, variables == nil else { return }
        guard !holdsChanges(entries.filter { entry in !pinned.contains { $0.id == entry.id } }) else { return }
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
        guard let ready = await filled(statements) else {
            status = "Not sent."
            statusIsError = false
            return
        }
        statements = ready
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
        onAutoSave?()
        repeat {
            triesAgain = false
            await send(statements, runner)
        } while triesAgain
    }

    // MARK: The time-out

    /// After how many seconds a statement counts as slow; 0 never asks.
    @ObservationIgnored public var timeLimit: () -> Int = { 0 }
    /// Told when a statement failed: the connection may be gone.
    @ObservationIgnored public var onFailure: (() -> Void)?
    /// How long the running statement has taken, while the user is asked what to do about it.
    public private(set) var waitedSeconds: Int?
    public private(set) var runningStatement = ""
    @ObservationIgnored private var triesAgain = false
    /// Sending several statements again could do the first ones twice.
    public private(set) var canTryAgain = false

    public func keepWaiting() { waitedSeconds = nil }

    /// Stops the statement and sends it once more.
    public func tryAgain() async {
        waitedSeconds = nil
        guard isRunning, canTryAgain else { return }
        triesAgain = true
        await cancel()
    }

    /// Asks each time the limit has passed again.
    private func watchTime() -> Task<Void, Never>? {
        let limit = timeLimit()
        guard limit > 0 else { return nil }
        return Task { [weak self] in
            var waited = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(limit))
                guard !Task.isCancelled, let self, self.isRunning else { return }
                waited += limit
                self.waitedSeconds = waited
            }
        }
    }

    private func send(_ statements: [String], _ runner: QueryRunning) async {
        isRunning = true
        cancelRequested = false
        canTryAgain = statements.count == 1
        rememberChart()
        entries = []
        opening = []
        charts = charts.filter { chart in pinned.contains { $0.id == chart.key } }
        shownEntry = nil
        status = statements.count == 1 ? "Running..." : "Running \(statements.count) statements..."
        statusIsError = false
        let began = Date()
        let limit = rowLimit
        var failures = 0
        var stopped = false
        var opened: String?
        for (position, sql) in statements.enumerated() {
            if cancelRequested { stopped = true; break }
            runningStatement = sql
            let watch = watchTime()
            let sent = Date()
            let outcome: QueryOutcome
            if usesCommands, !sql.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("{") {
                outcome = QueryOutcome(failure: "The syntax is Mongo Command: a document such as {ping: 1}. Choose Mongo Shell under the editor for db.orders.find().")
            } else {
                outcome = await StatementLog.$isTyped.withValue(true) { await runner.run(sql: sql, maxRows: limit) }
            }
            statementMs = Date().timeIntervalSince(sent) * 1000
            statementFailed = outcome.failure != nil
            watch?.cancel()
            waitedSeconds = nil
            for result in outcome.results {
                var made = entry(position + 1, sql, result, limit: limit, alone: outcome.results.count == 1)
                if result.truncated, outcome.results.count == 1, isSQL, Self.onlyReads(sql, backslashEscapes: runner.usesBackslashEscapes) { made.block = limit }
                entries.append(made)
                drawChart(for: made)
            }
            if let failure = outcome.failure {
                failures += 1
                let text = outcome.cancelled ? "Cancelled." : failure
                entries.append(Entry(number: position + 1, sql: sql, outcome: .failed(text), elapsedMs: 0))
                onStatement?(sql, text)
                if !outcome.cancelled { onFailure?() }
                if outcome.cancelled || returnOnError { stopped = position < statements.count - 1 || outcome.cancelled; break }
            } else {
                onStatement?(sql, outcome.results.last.map { summary(of: $0) } ?? "Done")
            }
            if let name = outcome.opensDatabase {
                // The statements after it are for the other database, so they wait for the next run there.
                stopped = position < statements.count - 1
                opened = name
                break
            }
        }
        isRunning = false
        let elapsed = Date().timeIntervalSince(began) * 1000
        let sets = resultEntries
        showsTogether = sets.count > Self.mostResultTabs || (settings.resultMode == .together && sets.count > 1)
        shownEntry = failures > 0 ? nil : showsTogether ? Self.togetherID : sets.last?.id
        if let failed = entries.last(where: \.isFailure) {
            statusIsError = true
            status = failed.summary + (stopped && statements.count > 1 ? " · Stopped at statement \(failed.number) of \(statements.count)." : "")
        } else if statements.count == 1, let only = entries.last {
            status = "\(only.summary) · \(Self.time(elapsed))"
        } else {
            status = "\(statements.count) statements · \(Self.time(elapsed))"
        }
        if let opened {
            status = "Switched to \(opened)." + (stopped ? " Run the statements after it now: they were not sent." : "")
            await onUseDatabase?(opened)
        }
    }

    /// Where the statement that failed stands in the text, while its message shows.
    public var failedRange: NSRange? {
        guard statusIsError, !isRunning, let failed = entries.last(where: \.isFailure) else { return nil }
        let found = (text as NSString).range(of: failed.sql.trimmingCharacters(in: .whitespacesAndNewlines))
        return found.location == NSNotFound || found.length == 0 ? nil : found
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

    private func entry(_ number: Int, _ sql: String, _ result: QueryResult, limit: Int?, alone: Bool = true) -> Entry {
        guard !result.columns.isEmpty else {
            return Entry(number: number, sql: sql, outcome: .done(summary(of: result)), elapsedMs: result.elapsedMs)
        }
        let rows = ResultRows(columns: result.columns, rows: result.rows)
        let grid = TableGridModel(
            table: "Result \(number)", schema: nil, browser: rows,
            readOnlyReason: ResultRows.readOnlyReason, isQueryResult: true, limit: Int(Int32.max)
        )
        grid.exportPlace = { [weak self] in self?.exportPlace() ?? .init() }
        grid.resultRowCount = result.rows.count
        grid.resultWasCut = result.truncated
        if alone { link(grid, rows, sql, limit: limit) }
        var made = Entry(number: number, sql: sql, outcome: .rows(grid), elapsedMs: result.elapsedMs)
        made.rows = rows
        return made
    }

    /// Finds the table the result comes from: its name for INSERT statements at once, and in a moment
    /// whether the rows can be changed there.
    private func link(_ grid: TableGridModel, _ rows: ResultRows, _ sql: String, limit: Int?) {
        guard let writer = writer(), let runner else { return }
        if isMongo {
            // db.orders.find(...)
            if let match = sql.firstMatch(of: /^\s*db\.([A-Za-z_][\w.]*)\.(?:find|findOne|aggregate)\(/) {
                rows.target = .init(table: String(match.1), schema: nil, writer: writer)
            }
            return
        }
        guard isSQL else { return }
        let resolver = writer as? TableResolving
        guard let source = ResultSource.find(in: sql, foldsNames: resolver?.foldsNames ?? false, backslashEscapes: runner.usesBackslashEscapes) else {
            // Rows of no one table: the statements are to be given a name.
            rows.target = .init(table: "result", schema: nil, writer: writer)
            return
        }
        rows.target = .init(table: source.table, schema: source.schema, writer: writer)
        guard let resolver, Self.onlyReads(sql, backslashEscapes: runner.usesBackslashEscapes) else { return }
        grid.confirm = { [weak self] in await self?.confirm?($0) ?? true }
        grid.onCommitted = { [weak self] in self?.onCommitted?($0, $1) }
        grid.onFailure = { [weak self] in self?.onFailure?() }
        grid.onPendingChanged = { [weak self] _ in self?.changesMoved() }
        rows.readAgain = { await runner.run(sql: sql, maxRows: limit) }
        opening.append(Task { [weak grid] in
            // The schema of now is written down: another one can be the current one when the changes are saved.
            guard let home = try? await resolver.home(of: source.table, schema: source.schema),
                  let info = try? await writer.columnInfo(table: source.table, schema: home),
                  let editable = source.editableColumns(rows.columns, info: info), let grid else { return }
            rows.target = .init(table: source.table, schema: home, writer: writer, info: info)
            grid.allowEditing(info: info, columns: editable, of: rows.columns.count)
        })
    }

    static func time(_ ms: Double) -> String {
        ms < 1000 ? "\(Int(ms.rounded())) ms" : String(format: "%.2f s", ms / 1000)
    }
}
