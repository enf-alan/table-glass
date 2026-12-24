import Foundation

/// The file an export writes, whatever its format: tables one after another, each with its rows in pages.
final class ExportFile {
    let url: URL
    private let options: ExportOptions
    private let handle: FileHandle
    private var gzip: GzipFile?
    private var excel: ExcelFile?
    private var columns: [String] = []
    private var wroteRows = false

    init(_ url: URL, options: ExportOptions) throws {
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
            throw ConnectionFailure("\(url.lastPathComponent) cannot be written in this folder.")
        }
        self.url = url
        self.options = options
        handle = try FileHandle(forWritingTo: url)
        if options.format == .excel { excel = ExcelFile(handle) }
        if options.format == .sql, options.gzip { gzip = try GzipFile(handle) }
    }

    /// Text that is no row: comments and statements of a SQL file.
    func write(_ text: String) throws {
        guard !text.isEmpty, excel == nil else { return }
        let data = Data(text.utf8)
        if let gzip { try gzip.write(data) } else { try handle.write(contentsOf: data) }
    }

    func startTable(_ title: String, columns: [String]) throws {
        self.columns = columns
        wroteRows = false
        if let excel { return try excel.startSheet(title.isEmpty ? "Result" : title, columns: columns) }
        try write(ExportWriter.start(columns: columns, options: options))
    }

    func add(_ rows: [[GridValue?]], statements: [String] = []) throws {
        guard !rows.isEmpty else { return }
        if let excel { try excel.add(rows) } else {
            try write(ExportWriter.rows(columns: columns, rows: rows, options: options, first: !wroteRows, statements: statements))
        }
        wroteRows = true
    }

    func endTable() throws {
        if let excel { return try excel.endSheet() }
        try write(ExportWriter.end(options: options, wroteRows: wroteRows))
    }

    func close() throws {
        try excel?.end()
        try gzip?.end()
        try handle.close()
    }

    /// Closes and removes the file: half an export is not left behind.
    func discard() {
        try? handle.close()
        try? FileManager.default.removeItem(at: url)
    }

    /// What is worth knowing about the finished file.
    var note: String {
        guard let cut = excel?.cut, cut > 0 else { return "" }
        return " \(cut.formatted()) value\(cut == 1 ? " was" : "s were") longer than an Excel cell holds (\(ExcelFile.longestText.formatted()) characters) and \(cut == 1 ? "was" : "were") cut."
    }
}
