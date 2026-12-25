import AppKit
import Observation

/// The export window for several tables ("Export Tables..."): which items, which format, and the run.
@MainActor
@Observable
public final class TablesExportModel {
    public struct Item: Identifiable, Equatable {
        public let name: String
        public let schema: String?
        public var isOn: Bool
        public var id: String { name }
    }

    public var items: [Item]
    public var options = ExportOptions.standard
    public private(set) var problem: String?
    public private(set) var isRunning = false
    /// The table being written, and how far the run is.
    public private(set) var current = ""
    public private(set) var written = 0
    public private(set) var tablesDone = 0
    public private(set) var result: String?
    public private(set) var folder: URL?

    @ObservationIgnored private let browser: TableBrowsing
    @ObservationIgnored private let database: String
    @ObservationIgnored private var cancelled = false

    init(items: [SidebarItem], ticked: Set<String>, browser: TableBrowsing, database: String) {
        self.items = items.map { Item(name: $0.name, schema: $0.schema, isOn: ticked.contains($0.name)) }
        self.browser = browser
        self.database = database
    }

    public var tickedCount: Int { items.filter(\.isOn).count }

    public func setAll(_ on: Bool) {
        for index in items.indices { items[index].isOn = on }
    }

    /// The files a run writes: one per table for CSV and JSON, one for all tables for SQL.
    public var fileNames: [String] {
        let ticked = items.filter(\.isOn).map(\.name)
        if options.format == .sql { return ticked.isEmpty ? [] : [sqlFileName(ticked)] }
        return ticked.map { $0 + "." + options.format.fileExtension }
    }

    private func sqlFileName(_ ticked: [String]) -> String {
        (ticked.count == 1 ? ticked[0] : (database.isEmpty ? "export" : database)) + ".sql"
    }

    public func check() -> Bool {
        if tickedCount == 0 {
            problem = "No table is selected. Tick the tables to export."
            return false
        }
        problem = options.problem
        return problem == nil
    }

    public func cancel() {
        cancelled = true
    }

    /// Writes the files into `folder`, table after table, each fetched page by page.
    public func run(to folder: URL) async {
        guard check(), !isRunning else { return }
        isRunning = true
        cancelled = false
        written = 0
        tablesDone = 0
        result = nil
        defer {
            isRunning = false
            current = ""
        }
        let ticked = items.filter(\.isOn)
        let task = BackgroundTasks.shared.begin(
            .export, "Export \(ticked.count) table\(ticked.count == 1 ? "" : "s") to \(folder.lastPathComponent)",
            progress: { [weak self] in self.map { "\($0.current) · \($0.written.formatted()) rows" } ?? "" }, stop: { [weak self] in self?.cancel() }
        )
        defer { BackgroundTasks.shared.end(task, result: result, problem: problem, stopped: cancelled, folder: folder) }
        var files: [URL] = []
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let stamp = Date().formatted(.iso8601)
            var shared: FileHandle?
            if options.format == .sql {
                let url = folder.appendingPathComponent(sqlFileName(ticked.map(\.name)))
                shared = try open(url, &files)
                try write(shared, "-- Database: \(database)\n-- Exported by TableGlass: \(stamp)\n")
            }
            defer { try? shared?.close() }
            for item in ticked {
                if cancelled { break }
                current = item.name
                let grid = TableGridModel(table: item.name, schema: item.schema, browser: browser)
                var handle = shared
                if handle == nil {
                    handle = try open(folder.appendingPathComponent(item.name + "." + options.format.fileExtension), &files)
                }
                defer { if shared == nil { try? handle?.close() } }
                var offset = 0
                var names: [String] = []
                var rowsOfTable = 0
                while !cancelled {
                    let page = try await grid.exportTablePage(offset: offset, limit: RowExportModel.pageSize)
                    if offset == 0 {
                        names = page.columns.map(\.name)
                        try write(handle, options.format == .sql ? "\n-- Table: \(item.name)\n" : ExportWriter.start(columns: names, options: options))
                    }
                    if page.rows.isEmpty { break }
                    let rows = page.rows.map { $0.map { Optional($0) } }
                    let statements = options.format == .sql ? try grid.insertStatements(columns: names, rows: rows) : []
                    try write(handle, ExportWriter.rows(columns: names, rows: rows, options: options, first: rowsOfTable == 0, statements: statements))
                    rowsOfTable += rows.count
                    written += rows.count
                    offset += rows.count
                    if rows.count < RowExportModel.pageSize { break }
                }
                try write(handle, ExportWriter.end(options: options, wroteRows: rowsOfTable > 0))
                if !cancelled { tablesDone += 1 }
            }
            if cancelled {
                try? shared?.close()
                for file in files { try? FileManager.default.removeItem(at: file) }
                problem = "The export was stopped. No file was kept."
                return
            }
            self.folder = folder
            let tables = "\(tablesDone) table\(tablesDone == 1 ? "" : "s")"
            result = "Exported \(tables), \(written.formatted()) row\(written == 1 ? "" : "s"), to \(files.count) file\(files.count == 1 ? "" : "s") in \(folder.lastPathComponent)."
        } catch {
            for file in files { try? FileManager.default.removeItem(at: file) }
            problem = "The export stopped at \(current): \(error.localizedDescription) No file was kept."
        }
    }

    private func open(_ url: URL, _ files: inout [URL]) throws -> FileHandle {
        FileManager.default.createFile(atPath: url.path, contents: nil)
        files.append(url)
        return try FileHandle(forWritingTo: url)
    }

    private func write(_ handle: FileHandle?, _ text: String) throws {
        if !text.isEmpty { try handle?.write(contentsOf: Data(text.utf8)) }
    }

    public func openFolder() {
        if let folder { NSWorkspace.shared.open(folder) }
    }
}
