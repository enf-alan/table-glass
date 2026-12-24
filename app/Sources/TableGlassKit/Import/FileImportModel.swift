import Foundation
import Observation

/// What an import reads.
public enum ImportKind: String, Sendable {
    case csv = "From CSV..."
    case json = "From JSON..."
    case sqlDump = "From SQL Dump..."

    var fileTypes: [String] {
        switch self {
        case .csv: ["csv", "tsv", "txt"]
        case .json: ["json", "ndjson", "jsonl"]
        case .sqlDump: ["sql"]
        }
    }

    var panelMessage: String {
        switch self {
        case .csv: "Choose the CSV file to import"
        case .json: "Choose the JSON file to import"
        case .sqlDump: "Choose the SQL file to import"
        }
    }
}

/// The rows of a file being imported, one after another, whatever the file is.
struct ImportRows {
    private(set) var columns: [String] = []
    private var csv: CSVReader?
    /// Rows already read: all of a JSON file, the first ones of a CSV file.
    private var ahead: [[GridValue]] = []
    private var at = 0

    var endedInsideQuote: Bool { csv?.endedInsideQuote ?? false }

    init(csv reader: CSVReader, header: Bool) {
        var reader = reader
        var first = reader.rows(limit: FileImportModel.previewLimit + 1)
        let width = first.map(\.count).max() ?? 0
        if header, !first.isEmpty {
            let names = first.removeFirst()
            columns = (0..<width).map { $0 < names.count && !names[$0].text.isEmpty ? names[$0].text : "Column \($0 + 1)" }
        } else {
            columns = (0..<width).map { "Column \($0 + 1)" }
        }
        ahead = first.map { $0.map { FileImportModel.value($0) } }
        csv = reader
    }

    init(json file: JSONRows.File) {
        columns = file.columns
        ahead = file.rows
    }

    mutating func next() -> [GridValue]? {
        if at < ahead.count {
            at += 1
            return ahead[at - 1]
        }
        return csv?.next().map { $0.map { FileImportModel.value($0) } }
    }

    mutating func rows(limit: Int) -> [[GridValue]] {
        var out: [[GridValue]] = []
        while out.count < limit, let row = next() { out.append(row) }
        return out
    }
}

/// The import wizard of a CSV or JSON file: the file, how to read it, where each column goes, and the run.
@MainActor
@Observable
public final class FileImportModel {
    public enum Delimiter: String, CaseIterable, Sendable {
        case comma = ","
        case semicolon = ";"
        case tab = "Tab"
        case custom = "Custom"
    }

    public enum Quote: String, CaseIterable, Sendable {
        case double = "\""
        case single = "'"
        case space = "Space"
        case custom = "Custom"
    }

    public enum Encoding: String, CaseIterable, Sendable {
        case utf8 = "UTF-8"
        case windows = "Windows CP1252"
        case macRoman = "Mac OS Roman"

        var value: String.Encoding {
            switch self {
            case .utf8: .utf8
            case .windows: .windowsCP1252
            case .macRoman: .macOSRoman
            }
        }
    }

    public enum InsertOption: String, CaseIterable, Sendable {
        case stop = "STOP ON ERROR"
        case replace = "REPLACE"
        case update = "UPDATE ON DUPLICATE"
    }

    public nonisolated static let previewLimit = 100
    static let batchSize = 500
    /// The entry of a column's popup that leaves the column out.
    public static let skip = "Do not import"

    public let kind: ImportKind
    public let file: URL
    public let tables: [String]
    public var table: String { didSet { if table != oldValue { Task { await loadColumns() } } } }
    public var delimiter = Delimiter.comma { didSet { reread() } }
    public var customDelimiter = "|" { didSet { if delimiter == .custom { reread() } } }
    public var quote = Quote.double { didSet { reread() } }
    public var customQuote = "`" { didSet { if quote == .custom { reread() } } }
    public var encoding = Encoding.utf8 { didSet { reread() } }
    public var firstLineIsHeader = true { didSet { reread() } }
    public var matching = CSVMatching.nameAndOrder { didSet { match() } }
    public var insertOption = InsertOption.stop

    /// The file's columns: the header line, or "Column 1", "Column 2", ...
    public private(set) var fileColumns: [String] = []
    public private(set) var preview: [[GridValue]] = []
    public private(set) var tableColumns: [GridColumnInfo] = []
    /// For each file column, the table column it goes to.
    public private(set) var targets: [String?] = []
    public private(set) var problem: String?
    public private(set) var isRunning = false
    public private(set) var imported = 0
    public private(set) var result: String?

    @ObservationIgnored private let browser: TableBrowsing
    @ObservationIgnored private let schemas: [String: String?]
    @ObservationIgnored private var data = Data()
    @ObservationIgnored private var cancelled = false
    /// Safe mode's question before anything is sent, with the first statements of the import.
    @ObservationIgnored var confirm: ([String]) async -> Bool = { _ in true }
    /// Called with the table's name once rows went in.
    @ObservationIgnored var onImported: (String) async -> Void = { _ in }

    init(kind: ImportKind = .csv, file: URL, tables: [SidebarItem], table: String?, browser: TableBrowsing) {
        self.kind = kind
        self.file = file
        self.tables = tables.map(\.name)
        self.schemas = Dictionary(tables.map { ($0.name, $0.schema) }, uniquingKeysWith: { first, _ in first })
        // With no table to go by, none is chosen: a guess could put the rows in the wrong table.
        self.table = table.flatMap { name in tables.contains { $0.name == name } ? name : nil } ?? ""
        self.browser = browser
        do {
            data = try Data(contentsOf: file, options: .mappedIfSafe)
        } catch {
            problem = "The file cannot be read: \(error.localizedDescription)"
        }
        if file.pathExtension.lowercased() == "tsv" { delimiter = .tab }
        reread()
        Task { await loadColumns() }
    }

    public var title: String {
        "Import \(file.lastPathComponent) (\(ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file)))"
    }

    private var delimiterCharacter: Character? {
        switch delimiter {
        case .comma: ","
        case .semicolon: ";"
        case .tab: "\t"
        case .custom: customDelimiter.first
        }
    }

    private var quoteCharacter: Character? {
        switch quote {
        case .double: "\""
        case .single: "'"
        case .space: " "
        case .custom: customQuote.first
        }
    }

    /// Opens the file with the options as they stand. Says why when it cannot.
    private func open() -> ImportRows? {
        guard let text = String(data: data, encoding: encoding.value) else {
            problem = "The file cannot be read as \(encoding.rawValue). Choose another encoding."
            return nil
        }
        if kind == .json {
            do {
                return ImportRows(json: try JSONRows.read(text))
            } catch {
                problem = error.localizedDescription
                return nil
            }
        }
        guard let delimiterCharacter else {
            problem = "Type the delimiter character."
            return nil
        }
        guard let quoteCharacter else {
            problem = "Type the quote character."
            return nil
        }
        if delimiterCharacter == quoteCharacter {
            problem = "The delimiter and the quote cannot be the same character."
            return nil
        }
        return ImportRows(csv: CSVReader(text, delimiter: delimiterCharacter, quote: quoteCharacter), header: firstLineIsHeader)
    }

    /// Reads the columns and the first rows again after a reading option changed.
    private func reread() {
        result = nil
        problem = nil
        guard !data.isEmpty, var rows = open() else {
            if data.isEmpty, problem == nil { problem = "The file is empty." }
            fileColumns = []
            preview = []
            targets = []
            return
        }
        fileColumns = rows.columns
        preview = rows.rows(limit: Self.previewLimit)
        if rows.endedInsideQuote {
            problem = "The file ends in the middle of a row. Check the quote character and the encoding."
        }
        match()
    }

    private func loadColumns() async {
        guard !table.isEmpty else {
            tableColumns = []
            match()
            return
        }
        let name = table
        do {
            let columns = try await browser.columnInfo(table: name, schema: schemas[name] ?? nil)
            guard name == table else { return }
            tableColumns = columns
        } catch {
            tableColumns = []
            problem = "The columns of \(name) cannot be read: \(error.localizedDescription)"
        }
        match()
    }

    private func match() {
        targets = matching.targets(file: fileColumns, table: tableColumns.map(\.name))
    }

    /// The entries of a file column's popup: every table column no other file column took, and "Do not import".
    public func choices(for index: Int) -> [String] {
        let taken = Set(targets.enumerated().compactMap { $0.offset == index ? nil : $0.element })
        return tableColumns.map(\.name).filter { !taken.contains($0) }
    }

    public func setTarget(_ target: String?, for index: Int) {
        guard targets.indices.contains(index) else { return }
        targets[index] = target
    }

    /// What the matching came to, in words.
    public var matchText: String {
        if fileColumns.isEmpty { return "No column found in the file." }
        if tableColumns.isEmpty { return table.isEmpty ? "Choose a table." : "Reading the columns of \(table)..." }
        let matched = targets.compactMap { $0 }.count
        var text = "\(matched) of \(fileColumns.count) file column\(fileColumns.count == 1 ? "" : "s") matched."
        let used = Set(targets.compactMap { $0 })
        let left = tableColumns.map(\.name).filter { !used.contains($0) }
        if !left.isEmpty {
            text += " Not filled: \(left.prefix(4).joined(separator: ", "))\(left.count > 4 ? ", ..." : "")."
        }
        return text
    }

    public func check() -> Bool {
        if isRunning { return false }
        if problem != nil, fileColumns.isEmpty { return false }
        if table.isEmpty {
            problem = "Choose the table to import into."
            return false
        }
        if targets.compactMap({ $0 }).isEmpty {
            problem = "No file column goes to a table column. Choose a target for at least one column."
            return false
        }
        return true
    }

    public func cancel() {
        cancelled = true
    }

    /// The value a file field becomes: nothing at all and a bare NULL are NULL; anything else is its text, which the database reads as the column's type.
    nonisolated static func value(_ field: CSVField?) -> GridValue {
        guard let field else { return .null }
        if !field.quoted, field.text.isEmpty || field.text == "NULL" { return .null }
        return .text(field.text)
    }

    /// Inserts the file's rows, some hundred at a time. Each lot goes in whole or not at all; a failing lot stops the run.
    public func run() async {
        guard check(), var reader = open() else { return }
        isRunning = true
        cancelled = false
        imported = 0
        result = nil
        problem = nil
        defer { isRunning = false }
        let name = table
        let schema = schemas[name] ?? nil
        let places = targets.enumerated().compactMap { index, target in target.map { (index, $0) } }
        // A CSV file's header is its first row; the objects of a JSON file count from one.
        var line = kind == .csv && firstLineIsHeader ? 1 : 0
        let unit = kind == .csv ? "row" : "object"
        func inserts(_ rows: [[GridValue]]) -> [GridEdit] {
            rows.map { row in
                GridEdit.insert(values: places.map { index, column in GridCell(column, index < row.count ? row[index] : .null) })
            }
        }
        // Safe mode is asked with the first statements; the rest are of the same kind.
        var ahead = reader
        let sample = GridEditSet(keyIsPrimary: true, edits: inserts(ahead.rows(limit: 3)))
        var statements = (try? browser.previewEdits(table: name, schema: schema, edits: sample)) ?? []
        if ahead.next() != nil { statements.append("-- and the other rows of \(file.lastPathComponent)") }
        guard await confirm(statements) else {
            problem = "Nothing was imported: the import was not confirmed."
            return
        }
        while !cancelled {
            let rows = reader.rows(limit: Self.batchSize)
            if rows.isEmpty { break }
            let edits = inserts(rows)
            do {
                try await browser.applyEdits(table: name, schema: schema, edits: GridEditSet(keyIsPrimary: true, edits: edits))
            } catch {
                // The lot went in not at all. Its rows go in one by one up to the one that fails, so the message can name it.
                var failure = error
                for edit in edits {
                    do {
                        try await browser.applyEdits(table: name, schema: schema, edits: GridEditSet(keyIsPrimary: true, edits: [edit]))
                        imported += 1
                        line += 1
                    } catch {
                        failure = error
                        break
                    }
                }
                let kept = imported == 0
                    ? "Nothing was imported."
                    : "The \(imported.formatted()) row\(imported == 1 ? "" : "s") before it \(imported == 1 ? "was" : "were") imported and stay\(imported == 1 ? "s" : "") in the table."
                problem = "The import stopped at \(unit) \((line + 1).formatted()) of the file: \(failure.localizedDescription) \(kept)"
                if imported > 0 { await onImported(name) }
                return
            }
            imported += rows.count
            line += rows.count
            await Task.yield()
        }
        if reader.endedInsideQuote {
            problem = "The file ends in the middle of a row. Check the quote character and the encoding."
        }
        await onImported(name)
        let rows = "\(imported.formatted()) row\(imported == 1 ? "" : "s")"
        result = cancelled ? "Stopped. \(rows) imported into \(name) stay in the table." : "Imported \(rows) into \(name)."
    }
}
