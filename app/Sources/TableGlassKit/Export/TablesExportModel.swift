import AppKit
import Observation

/// The export window for several tables ("Export Tables..."): which items, which format, and the run.
@MainActor
@Observable
public final class TablesExportModel {
    public struct Item: Identifiable, Equatable {
        public let item: SidebarItem
        public var name: String { item.name }
        public var schema: String? { item.schema }
        public var isOn: Bool
        /// What a SQL file holds of the item.
        public var structure = true
        public var drop = false
        public var data = true
        public var id: String { item.id }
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
    @ObservationIgnored private var madeFolders: [URL] = []
    /// The window "Customize file name", while it is open.
    public var nameEditor: FileNameEditor?
    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let place: FileNamePattern.Place
    /// Whether the database can say how its tables are made.
    public let offersStructure: Bool
    public private(set) var tablePattern: String
    public private(set) var bundlePattern: String

    init(items: [SidebarItem], ticked: Set<String>, browser: TableBrowsing, database: String, place: FileNamePattern.Place = .init(), settings: AppSettings = .shared) {
        let offers = ExportScript.isOffered(browser)
        offersStructure = offers
        self.settings = settings
        var place = place
        if place.database.isEmpty { place.database = database.isEmpty ? "export" : database }
        self.place = place
        tablePattern = settings.exportName
        bundlePattern = settings.exportBundleName
        self.items = items.map {
            // The rows of a view belong to its tables: with its structure in the file they cannot be put in.
            Item(item: $0, isOn: ticked.contains($0.name), structure: offers, data: !(offers && $0.kind == .view))
        }
        self.browser = browser
        self.database = database
    }

    public var tickedCount: Int { items.filter(\.isOn).count }

    public func setAll(_ on: Bool) {
        for index in items.indices { items[index].isOn = on }
    }

    /// Ticks or clears one of the SQL columns "Structure", "Drop" and "Data" for every item.
    public func setAll(_ part: WritableKeyPath<Item, Bool>, _ on: Bool) {
        for index in items.indices { items[index][keyPath: part] = on }
    }

    /// SQL and Excel put all tables in one file; CSV and JSON have one for each.
    public var isOneFile: Bool { options.format == .sql || options.format == .excel }

    private var usesTablePattern: Bool { !isOneFile || tickedCount == 1 }
    public var pattern: String { usesTablePattern ? tablePattern : bundlePattern }

    /// The files a run writes, without their folders' numbers for names that are taken.
    public var fileNames: [String] {
        let ticked = items.filter(\.isOn)
        if isOneFile { return ticked.isEmpty ? [] : [fileName(ticked.count == 1 ? ticked[0].item : nil)] }
        return ticked.map { fileName($0.item) }
    }

    private func place(of item: SidebarItem?) -> FileNamePattern.Place {
        var place = place
        place.table = item?.name ?? ""
        place.schema = item?.schema ?? items.first?.schema ?? ""
        return place
    }

    private func fileName(_ item: SidebarItem?) -> String {
        let name = FileNamePattern.fill(item == nil ? bundlePattern : tablePattern, place(of: item), date: Date(), folders: true)
        return (name.isEmpty ? item?.name ?? place.database : name) + "." + options.fileExtension
    }

    public func customizeName() {
        let item = (items.first(where: \.isOn) ?? items.first)?.item
        nameEditor = FileNameEditor(
            pattern: pattern, standard: usesTablePattern ? AppSettings.standardExportName : AppSettings.standardBundleName,
            place: place(of: usesTablePattern ? item : nil), hasTable: usesTablePattern, folders: true
        )
    }

    /// OK in that window keeps the pattern for the next export; Cancel (`nil`) changes nothing.
    public func finishName(_ new: String?) {
        nameEditor = nil
        guard let new else { return }
        if usesTablePattern {
            tablePattern = new
            settings.exportName = new
        } else {
            bundlePattern = new
            settings.exportBundleName = new
        }
    }

    public func check() -> Bool {
        if tickedCount == 0 {
            problem = "No table is selected. Tick the tables to export."
            return false
        }
        if options.format == .sql, !items.contains(where: { $0.isOn && ($0.data || (offersStructure && ($0.structure || $0.drop))) }) {
            problem = "Nothing goes into the file. Tick Structure, Drop or Data for a table."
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
        var files: [ExportFile] = []
        madeFolders = []
        do {
            if isOneFile {
                let file = try open(fileNames[0], in: folder, &files)
                if options.format == .sql { try await writeScript(ticked, to: file) } else {
                    for item in ticked where !cancelled { try await writeRows(of: item, to: file) }
                }
            } else {
                for item in ticked where !cancelled { try await writeRows(of: item, to: try open(fileName(item.item), in: folder, &files)) }
            }
            if cancelled {
                discard(files)
                problem = "The export was stopped. No file was kept."
                return
            }
            for file in files { try file.close() }
            self.folder = folder
            let tables = "\(tablesDone) table\(tablesDone == 1 ? "" : "s")"
            let place = files.count == 1 ? files[0].url.lastPathComponent : "\(files.count) files"
            result = "Exported \(tables), \(written.formatted()) row\(written == 1 ? "" : "s"), to \(place) in \(folder.lastPathComponent).\(files.map(\.note).joined())"
        } catch {
            discard(files)
            problem = "The export stopped\(current.isEmpty ? "" : " at \(current)"): \(error.localizedDescription) No file was kept."
        }
    }

    /// The SQL file: what is dropped, then each table with its rows, the ones others point at first.
    private func writeScript(_ ticked: [Item], to file: ExportFile) async throws {
        let mark = ExportScript.comment(browser)
        try file.write("\(mark) Database: \(database)\n\(mark) Exported by TableGlass: \(Date().formatted(.iso8601))\n\n")
        let parts = Dictionary(uniqueKeysWithValues: ticked.map { ($0.id, $0) })
        let ordered = try await ExportScript.ordered(ticked.map(\.item), browser: browser).compactMap { parts[$0.id] }
        if offersStructure { try file.write(ExportScript.start(browser)) }
        for item in ordered.reversed() where offersStructure && item.drop { try file.write(ExportScript(item: item.item, browser: browser).drop) }
        for item in ordered where !cancelled {
            current = item.name
            let script = ExportScript(item: item.item, browser: browser)
            try file.write("\n\(mark) \(item.item.kind == .view ? "View" : "Table"): \(item.name)\n")
            if offersStructure, item.structure { try file.write(try await script.structure()) }
            if item.data {
                let rules = try await script.rules()
                try await writeRows(of: item, to: file, rules: rules)
                if offersStructure, item.structure { try file.write(try await script.counter()) }
            } else {
                tablesDone += 1
            }
        }
        if offersStructure { try file.write(ExportScript.end(browser)) }
    }

    /// The rows of one table, fetched page by page.
    private func writeRows(of item: Item, to file: ExportFile, rules: InsertRules = InsertRules()) async throws {
        current = item.name
        let grid = TableGridModel(table: item.name, schema: item.schema, browser: browser)
        var offset = 0
        var names: [String] = []
        while !cancelled {
            let page = try await grid.exportTablePage(offset: offset, limit: RowExportModel.pageSize)
            let taken = page.columns.indices.filter { !rules.computed.contains(page.columns[$0].name) }
            if offset == 0 {
                names = taken.map { page.columns[$0].name }
                try file.startTable(item.name, columns: names)
            }
            if page.rows.isEmpty { break }
            let rows = page.rows.map { row in taken.map { Optional(row[$0]) } }
            let statements = options.format == .sql ? ExportScript.inserts(try grid.insertStatements(columns: names, rows: rows), rules) : []
            try file.add(rows, statements: statements)
            written += rows.count
            offset += rows.count
            if rows.count < RowExportModel.pageSize { break }
        }
        if offset > 0 || !cancelled { try file.endTable() }
        if !cancelled { tablesDone += 1 }
    }

    /// Takes away the files of a run that did not end, and the folders made for them.
    private func discard(_ files: [ExportFile]) {
        files.forEach { $0.discard() }
        for folder in madeFolders.sorted(by: { $0.path.count > $1.path.count })
        where (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.isEmpty == true {
            try? FileManager.default.removeItem(at: folder)
        }
    }

    /// A file that is there already is never replaced: the new one gets a number.
    private func open(_ name: String, in folder: URL, _ files: inout [ExportFile]) throws -> ExportFile {
        let url = ResultsExportModel.freeFile(named: name, ending: options.fileExtension, in: folder)
        var parent = url.deletingLastPathComponent()
        while !FileManager.default.fileExists(atPath: parent.path) {
            madeFolders.append(parent)
            parent.deleteLastPathComponent()
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let file = try ExportFile(url, options: options)
        files.append(file)
        return file
    }

    public func openFolder() {
        if let folder { NSWorkspace.shared.open(folder) }
    }
}
