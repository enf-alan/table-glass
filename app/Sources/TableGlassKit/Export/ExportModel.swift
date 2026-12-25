import AppKit
import Observation

/// Which rows an export takes.
public enum ExportScope: Equatable, Sendable {
    /// The rows on screen ("Export current page...").
    case page
    /// Every row that matches the applied filter (the filter bar's "Export").
    case filter
    /// Every row of the table ("Export this Table with Column Selection...").
    case table
}

/// The export window of one table, filter or page: which fields, which format, and the run.
@MainActor
@Observable
public final class RowExportModel: Identifiable {
    public struct Field: Identifiable, Equatable {
        public let name: String
        public var isOn = true
        public var id: String { name }
    }

    public nonisolated let id = UUID()
    public let scope: ExportScope
    public let tableName: String
    /// The filter's conditions, shown in the window of a filter export.
    public let conditions: [String]
    public var fields: [Field]
    public var options = ExportOptions.standard
    public private(set) var problem: String?
    public private(set) var isRunning = false
    public private(set) var written = 0
    /// Set when the export is done: what was written, and where.
    public private(set) var result: String?
    public private(set) var file: URL?

    @ObservationIgnored private let grid: TableGridModel
    @ObservationIgnored private var cancelled = false
    /// The window "Customize file name", while it is open.
    public var nameEditor: FileNameEditor?
    public private(set) var pattern: String
    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let place: FileNamePattern.Place
    /// Rows asked for at a time when the whole table or filter is exported.
    static let pageSize = 5000

    init(scope: ExportScope, grid: TableGridModel, settings: AppSettings = .shared) {
        self.settings = settings
        pattern = settings.exportName
        var place = grid.exportPlace()
        place.table = grid.table.isEmpty || Self.isResult(grid) ? "result" : grid.table
        self.place = place
        self.scope = scope
        self.grid = grid
        tableName = grid.table
        conditions = scope == .filter ? grid.appliedConditionTexts : []
        fields = grid.columns.map { Field(name: $0.name) }
        // The whole table can be made again from its file; a page or a filter result is rows to add somewhere.
        options.includesStructure = scope == .table && grid.exportScript != nil
    }

    /// The result of a query; other lists that cannot be changed (the item overview, the processes) have a name of their own.
    private static func isResult(_ grid: TableGridModel) -> Bool { grid.isQueryResult && grid.table.hasPrefix("Result ") }

    public var title: String {
        if Self.isResult(grid) { return "Export result" }
        return switch scope {
        case .page: "Export current page"
        case .filter: "Export filter result"
        case .table: "Export table"
        }
    }

    /// SQL needs a table to insert into; a query result has none.
    public var formats: [ExportOptions.Format] {
        grid.isQueryResult ? [.csv, .json, .excel] : ExportOptions.Format.allCases
    }

    /// Whether "Drop table if exists" and "Include table structure" are offered.
    public var offersStructure: Bool { grid.exportScript != nil }

    public var fileName: String {
        let name = FileNamePattern.fill(pattern, place, date: Date())
        return (name.isEmpty ? place.table : name) + "." + options.fileExtension
    }

    public func customizeName() {
        nameEditor = FileNameEditor(pattern: pattern, standard: AppSettings.standardExportName, place: place, hasTable: true, folders: false)
    }

    /// OK in that window keeps the pattern for the next export; Cancel (`nil`) changes nothing.
    public func finishName(_ new: String?) {
        nameEditor = nil
        guard let new else { return }
        pattern = new
        settings.exportName = new
    }

    public func setAll(_ on: Bool) {
        for index in fields.indices { fields[index].isOn = on }
    }

    /// What stops the export before a file is asked for.
    public func check() -> Bool {
        if !fields.contains(where: \.isOn) {
            problem = "Select at least one field to export."
            return false
        }
        if options.format == .sql, !options.includesContent, !offersStructure || !(options.includesDrop || options.includesStructure) {
            problem = "Nothing goes into the file. Tick the content, the structure or the drop statement."
            return false
        }
        problem = options.problem
        return problem == nil
    }

    public func cancel() {
        cancelled = true
    }

    /// Writes the file. The rows of a table or filter are fetched page by page, so a large table never sits in memory.
    public func run(to url: URL) async {
        guard check(), !isRunning else { return }
        isRunning = true
        cancelled = false
        written = 0
        result = nil
        defer { isRunning = false }
        let task = BackgroundTasks.shared.begin(
            .export, "\(title) to \(url.lastPathComponent)",
            progress: { [weak self] in self.map { "\($0.written.formatted()) rows" } ?? "" }, stop: { [weak self] in self?.cancel() }
        )
        defer { BackgroundTasks.shared.end(task, result: result, problem: problem, stopped: cancelled, folder: url.deletingLastPathComponent()) }
        var names = fields.filter(\.isOn).map(\.name)
        var output: ExportFile?
        do {
            let isSQL = options.format == .sql
            let script = isSQL ? grid.exportScript : nil
            let hasContent = !isSQL || options.includesContent
            // Everything that can be refused is asked before the file is made.
            let structure = options.includesStructure ? try await script?.structure() ?? "" : ""
            let rules = hasContent ? try await script?.rules() ?? InsertRules() : InsertRules()
            let left = names.filter(rules.computed.contains)
            names.removeAll(where: rules.computed.contains)
            let counter = hasContent && options.includesStructure ? try await script?.counter() ?? "" : ""
            let made = try ExportFile(url, options: options)
            output = made
            let mark = grid.documentSource == nil ? "--" : "//"
            if isSQL { try made.write("\(mark) Table: \(tableName)\n\(mark) Exported by TableGlass: \(Date().formatted(.iso8601))\n\n") }
            // A table others point at cannot be dropped, and rows cannot come before the ones they point at, while keys are checked.
            let isMaking = script != nil && (options.includesDrop || options.includesStructure)
            if isMaking, let script {
                try made.write(ExportScript.start(script.browser))
                if options.includesDrop { try made.write(script.drop) }
                try made.write(structure)
            }
            if hasContent {
                try made.startTable(tableName, columns: names)
                var offset = 0
                while !cancelled {
                    let rows = try await grid.exportRows(scope, columns: names, offset: offset, limit: Self.pageSize)
                    if rows.isEmpty { break }
                    try made.add(rows, statements: isSQL ? ExportScript.inserts(try grid.insertStatements(columns: names, rows: rows), rules) : [])
                    written += rows.count
                    offset += rows.count
                    if scope == .page || rows.count < Self.pageSize { break }
                }
                try made.endTable()
                try made.write(counter)
            }
            if isMaking, let script { try made.write(ExportScript.end(script.browser)) }
            if cancelled {
                made.discard()
                problem = "The export was stopped. No file was kept."
                return
            }
            try made.close()
            file = url
            let what = hasContent ? "\(written.formatted()) row\(written == 1 ? "" : "s")" : "the structure"
            result = "Exported \(what) to \(url.lastPathComponent).\(made.note)"
                + (left.isEmpty ? "" : " The server works out \(left.joined(separator: ", ")) by itself, so \(left.count == 1 ? "it is" : "they are") not in the rows.")
        } catch {
            output?.discard()
            problem = "The export stopped: \(error.localizedDescription)"
        }
    }

    public func openFolder() {
        if let file { NSWorkspace.shared.activateFileViewerSelecting([file]) }
    }
}
