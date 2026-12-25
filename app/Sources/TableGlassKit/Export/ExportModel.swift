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
    /// Rows asked for at a time when the whole table or filter is exported.
    static let pageSize = 5000

    init(scope: ExportScope, grid: TableGridModel) {
        self.scope = scope
        self.grid = grid
        tableName = grid.table
        conditions = scope == .filter ? grid.appliedConditionTexts : []
        fields = grid.columns.map { Field(name: $0.name) }
    }

    public var title: String {
        switch scope {
        case .page: "Export current page"
        case .filter: "Export filter result"
        case .table: "Export table"
        }
    }

    /// SQL needs a table to insert into; a query result has none.
    public var formats: [ExportOptions.Format] {
        grid.isQueryResult ? [.csv, .json] : ExportOptions.Format.allCases
    }

    public var fileName: String {
        (tableName.isEmpty || grid.isQueryResult ? "result" : tableName) + "." + options.format.fileExtension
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
        let names = fields.filter(\.isOn).map(\.name)
        do {
            FileManager.default.createFile(atPath: url.path, contents: nil)
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            func write(_ text: String) throws {
                if !text.isEmpty { try handle.write(contentsOf: Data(text.utf8)) }
            }
            let stamp = Date().formatted(.iso8601)
            try write(ExportWriter.start(columns: names, options: options, comment: "Table: \(tableName)\nExported by TableGlass: \(stamp)"))
            var offset = 0
            while !cancelled {
                let rows = try await grid.exportRows(scope, columns: names, offset: offset, limit: Self.pageSize)
                if rows.isEmpty { break }
                let statements = options.format == .sql ? try grid.insertStatements(columns: names, rows: rows) : []
                try write(ExportWriter.rows(columns: names, rows: rows, options: options, first: written == 0, statements: statements))
                written += rows.count
                offset += rows.count
                if scope == .page || rows.count < Self.pageSize { break }
            }
            try write(ExportWriter.end(options: options, wroteRows: written > 0))
            if cancelled {
                try? handle.close()
                try? FileManager.default.removeItem(at: url)
                problem = "The export was stopped. No file was kept."
                return
            }
            file = url
            result = "Exported \(written.formatted()) row\(written == 1 ? "" : "s") to \(url.lastPathComponent)."
        } catch {
            try? FileManager.default.removeItem(at: url)
            problem = "The export stopped: \(error.localizedDescription)"
        }
    }

    public func openFolder() {
        if let file { NSWorkspace.shared.activateFileViewerSelecting([file]) }
    }
}
