import Foundation
import Testing
@testable import TableGlassKit

private let shop: [String: (columns: [StructureColumn], keys: [StructureForeignKey], rows: [[GridValue]])] = [
    "customers": ([StructureColumn(name: "id", dataType: "integer", isPrimaryKey: true, isAutoIncrement: true), StructureColumn(name: "name", dataType: "text")], [],
                  [[.number("1"), .text("Ada")], [.number("2"), .text("Zoë")]]),
    "orders": ([StructureColumn(name: "id", dataType: "integer"), StructureColumn(name: "mood", dataType: "mood"), StructureColumn(name: "twice", dataType: "integer")],
               [StructureForeignKey(name: "fk", columns: ["id"], referencedTable: "customers", referencedColumns: ["id"])],
               [[.number("1"), .text("sad"), .number("2")]]),
]

/// A PostgreSQL-like database that writes its statements in a short form.
private struct Shop: TableBrowsing, StructureEditing, ItemManaging, TableScripting, DefinitionReading, InsertRuling {
    var fails = false
    var isMySQL = false
    func columnInfo(table: String, schema: String?) async throws -> [GridColumnInfo] { [] }
    func fetchPage(table: String, schema: String?, filters: [GridFilter], sorts: [GridSort], limit: Int, offset: Int) async throws -> GridPage {
        if fails { throw ConnectionFailure("gone") }
        guard let known = shop[table] else { return GridPage(columns: [GridColumn(name: "v", typeName: "text")], rows: offset == 0 ? [[.text("x")]] : []) }
        return GridPage(columns: known.columns.map { GridColumn(name: $0.name, typeName: $0.dataType) }, rows: Array(known.rows.dropFirst(offset).prefix(limit)))
    }
    func countRows(table: String, schema: String?, filters: [GridFilter]) async throws -> Int { 0 }
    func previewEdits(table: String, schema: String?, edits: GridEditSet) throws -> [String] {
        edits.edits.map { edit in
            guard case .insert(let values) = edit else { return "?" }
            return "INSERT INTO \(schema.map { $0 + "." } ?? "")\(table) (\(values.map(\.column).joined(separator: ", "))) VALUES (\(values.map(\.value.copyText).joined(separator: ", ")))"
        }
    }
    func applyEdits(table: String, schema: String?, edits: GridEditSet) async throws {}
    func definition(table: String, schema: String?) async throws -> TableDefinition {
        TableDefinition(columns: shop[table]?.columns ?? [], indexes: [], foreignKeys: shop[table]?.keys ?? [])
    }
    func previewStructure(table: String, schema: String?, edits: [StructureEdit]) throws -> [String] { [] }
    func applyStructure(table: String, schema: String?, edits: [StructureEdit]) async throws {}
    var dataTypes: [String] { [] }
    var hasColumnComments: Bool { true }
    var hasAutoIncrement: Bool { isMySQL }
    var changesForeignKeys: Bool { true }
    var foreignKeyActions: [String] { [] }
    var changesChecks: Bool { true }
    var defaultChoices: [String] { [] }
    var hasSequences: Bool { !isMySQL }
    func previewItemOperations(_ operations: [ItemOperationRequest]) throws -> [String] { [] }
    func applyItemOperations(_ operations: [ItemOperationRequest]) async throws {}
    var itemOptions: ItemOptions { ItemOptions() }
    func quotedName(of item: SidebarItem) -> String { (item.schema.map { "\"\($0)\"." } ?? "") + "\"\(item.name)\"" }
    func tableScript(table: String, schema: String?) async throws -> String { "CREATE TABLE \(table) ()" }
    func tableSummary(table: String, schema: String?) async throws -> TableSummary { throw ConnectionFailure("no") }
    func hasDefinition(_ item: SidebarItem) -> Bool { true }
    func definition(of item: SidebarItem) async throws -> String {
        if item.kind == .type, item.name != "mood" { throw ConnectionFailure("no such type") }
        return item.kind == .type ? "CREATE TYPE mood AS ENUM ('sad');" : "CREATE VIEW \(item.name) AS SELECT 1"
    }
    func previewDefinition(of item: SidebarItem, text: String, isNew: Bool) throws -> [String] { [] }
    func saveDefinition(of item: SidebarItem, text: String, isNew: Bool) async throws {}
    var newItemGroups: [String] { [] }
    func newDefinition(in group: String, named name: String, schema: String?) -> String { "" }
    func insertRules(table: String, schema: String?) async throws -> InsertRules {
        table == "orders" ? InsertRules(computed: ["twice"], overridesIdentity: true) : InsertRules()
    }
}

/// Runs a tool of the Mac on a file; its output, or `nil` when it fails.
private func tool(_ path: String, _ arguments: [String]) throws -> String? {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = arguments
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = Pipe()
    try process.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return process.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil
}

@MainActor
@Suite("Export windows")
struct ExportFormTests {
    private let folder: URL
    private let settings: AppSettings

    init() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("tg-export-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        settings = AppSettings(defaults: UserDefaults(suiteName: testSuite("tg-export-\(UUID().uuidString)"))!)
    }

    private let items = [
        SidebarItem(name: "orders", kind: .table, group: "Tables"), SidebarItem(name: "customers", kind: .table, group: "Tables"),
        SidebarItem(name: "top", kind: .view, group: "Views"),
    ]

    private func tables(_ ticked: Set<String>, _ browser: Shop = Shop()) -> TablesExportModel {
        TablesExportModel(items: items, ticked: ticked, browser: browser, database: "shop", settings: settings)
    }

    @Test("A file name is filled in once; values cannot make folders, hide the file or leave the folder")
    func pattern() {
        let date = Date(timeIntervalSince1970: 1_766_588_645) // 2025-12-24 15:04:05 UTC
        func fill(_ pattern: String, _ place: FileNamePattern.Place = .init(connection: "Live / EU", database: "shop", schema: "public", table: "{year}", tag: "prod"), folders: Bool = false) -> String {
            FileNamePattern.fill(pattern, place, date: date, folders: folders, timeZone: TimeZone(identifier: "UTC")!)
        }
        #expect(fill("{connection}_{database}-{schema} {tag}") == "Live - EU_shop-public prod")
        #expect(fill("{table}") == "{year}")
        #expect(fill("{year}{month}{day} {monthname} {hour}.{minute}.{second}") == "20251224 December 15.04.05")
        #expect(fill("{date}_{time}") == "2025-12-24_150405")
        #expect(fill("{nope}{database") == "{nope}{database")
        #expect(fill("a/b") == "a-b")
        #expect(fill("{year}/{month}/x", folders: true) == "2025/12/x")
        #expect(fill("../../{database}", folders: true) == "_./_./shop")
        #expect(fill(".x") == "_x")
        #expect(fill(" / ", folders: true).isEmpty)
    }

    @Test("Excel: letters, sheet names, exact numbers and characters XML cannot hold")
    func excelParts() {
        #expect([0, 25, 26, 701, 702, 16383].map(ExcelFile.letters) == ["A", "Z", "AA", "ZZ", "AAA", "XFD"])
        #expect(ExcelFile.sheetName("a/b:c", taken: []) == "a_b_c")
        #expect(ExcelFile.sheetName("Orders", taken: ["orders"]) == "Orders 2")
        let long = String(repeating: "x", count: 40)
        #expect(ExcelFile.sheetName(long, taken: []).count == 31)
        #expect(ExcelFile.sheetName(long, taken: [String(repeating: "x", count: 31)]) == String(repeating: "x", count: 29) + " 2")
        #expect(ExcelFile.sheetName("'", taken: []) == "Sheet")
        #expect(["1", "-2.50", "1e5", "123456789012345"].allSatisfy(ExcelFile.isExact))
        #expect(!["1234567890123456", "NaN", "Infinity", "", "1.", "0x10"].contains(where: ExcelFile.isExact))
        #expect(ExcelFile.escaped("a<&>\"\u{1}\n") == "a&lt;&amp;&gt;&quot;_x0001_\n")
    }

    @Test("An Excel file is a sound archive; more rows than a sheet holds go on in the next one")
    func excelFile() throws {
        let url = folder.appendingPathComponent("a.xlsx")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        let file = ExcelFile(handle, longestSheet: 3)
        try file.startSheet("t", columns: ["id", "name"])
        try file.add([[.number("1"), .text("Zoë & Co")], [.bool(true), .null], [.number("12345678901234567890"), .text(String(repeating: "y", count: 40_000))]])
        try file.endSheet()
        try file.end()
        try handle.close()
        #expect(file.cut == 1)
        #expect(try tool("/usr/bin/unzip", ["-tq", url.path]) != nil)
        let first = try #require(try tool("/usr/bin/unzip", ["-p", url.path, "xl/worksheets/sheet1.xml"]))
        #expect(first.contains("<c r=\"A2\"><v>1</v></c><c r=\"B2\" t=\"inlineStr\"><is><t xml:space=\"preserve\">Zoë &amp; Co</t></is></c>"))
        #expect(first.contains("<row r=\"3\"><c r=\"A3\" t=\"b\"><v>1</v></c></row>"))
        let second = try #require(try tool("/usr/bin/unzip", ["-p", url.path, "xl/worksheets/sheet2.xml"]))
        #expect(second.contains(">id<") && second.contains(">12345678901234567890<"))
        #expect(try tool("/usr/bin/unzip", ["-p", url.path, "xl/workbook.xml"])?.contains("name=\"t 2\"") == true)
        for part in ["xl/worksheets/sheet1.xml", "xl/worksheets/sheet2.xml", "xl/workbook.xml", "xl/styles.xml", "_rels/.rels", "xl/_rels/workbook.xml.rels", "\\[Content_Types\\].xml"] {
            let text = try #require(try tool("/usr/bin/unzip", ["-p", url.path, part]))
            #expect(throws: Never.self) { try XMLDocument(xmlString: text) }
        }
    }

    @Test("A gzip file is read by gzip, and one made by gzip is read here; a damaged one is refused")
    func gzip() throws {
        let url = folder.appendingPathComponent("a.sql.gz")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        let text = (0..<20_000).map { "INSERT \($0) 'Zoë'" }.joined(separator: "\n")
        let file = try GzipFile(handle)
        try file.write(Data(text.prefix(1000).utf8))
        try file.write(Data(text.dropFirst(1000).utf8))
        try file.end()
        try handle.close()
        #expect(try tool("/usr/bin/gzip", ["-dc", url.path]) == text)
        var data = try Data(contentsOf: url)
        #expect(data.count < text.utf8.count / 3)
        #expect(GzipFile.unpacked(data) == Data(text.utf8))
        // Two files put together are one, as gzip has it.
        #expect(GzipFile.unpacked(data + data)?.count == text.utf8.count * 2)
        #expect(GzipFile.unpacked(data.dropLast(20)) == nil)
        data[data.count - 6] ^= 0xFF
        #expect(GzipFile.unpacked(data) == nil)
        let plain = folder.appendingPathComponent("named.sql")
        try Data("SELECT 1;".utf8).write(to: plain)
        _ = try tool("/usr/bin/gzip", [plain.path])
        #expect(GzipFile.unpacked(try Data(contentsOf: plain.appendingPathExtension("gz"))) == Data("SELECT 1;".utf8))
    }

    @Test("SQL of several tables: drops first, tables behind the ones they point at, types, counters, computed columns left out")
    func script() async throws {
        let model = tables(["orders", "customers", "top"])
        model.options.format = .sql
        #expect(model.items.map(\.data) == [true, true, false])
        model.setAll(\.drop, true)
        #expect(model.fileNames == ["shop.sql"])
        await model.run(to: folder)
        #expect(model.problem == nil)
        let text = try String(contentsOf: folder.appendingPathComponent("shop.sql"), encoding: .utf8)
        let body = text.split(separator: "\n").filter { !$0.hasPrefix("--") }.joined(separator: "\n")
        #expect(body == """
        DROP VIEW IF EXISTS "top";
        DROP TABLE IF EXISTS "orders";
        DROP TABLE IF EXISTS "customers";
        CREATE TABLE customers ();
        INSERT INTO customers (id, name) VALUES (1, Ada);
        INSERT INTO customers (id, name) VALUES (2, Zoë);
        SELECT setval(pg_get_serial_sequence('"customers"', 'id'), COALESCE(MAX("id"), 1), MAX("id") IS NOT NULL) FROM "customers";
        DO $tableglass$ BEGIN
        CREATE TYPE mood AS ENUM ('sad');
        EXCEPTION WHEN duplicate_object THEN NULL;
        END $tableglass$;
        CREATE TABLE orders ();
        INSERT INTO orders (id, mood) OVERRIDING SYSTEM VALUE VALUES (1, sad);
        CREATE VIEW top AS SELECT 1;
        """)
        #expect(model.result?.hasPrefix("Exported 3 tables, 3 rows, to shop.sql") == true)
        // A second run does not replace the first file.
        await model.run(to: folder)
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("shop 2.sql").path))
        for index in model.items.indices { (model.items[index].drop, model.items[index].structure, model.items[index].data) = (false, false, false) }
        #expect(!model.check())
    }

    @Test("Several tables: a workbook with a sheet each, or files named by the pattern in folders of their own; a failure keeps nothing")
    func files() async throws {
        let model = tables(["orders", "customers"])
        model.options.format = .excel
        await model.run(to: folder)
        let book = folder.appendingPathComponent("shop.xlsx")
        #expect(try tool("/usr/bin/unzip", ["-p", book.path, "xl/workbook.xml"])?.contains("name=\"customers\"") == true)
        model.options.format = .csv
        model.customizeName()
        #expect(model.nameEditor?.pattern == "{table}" && model.nameEditor?.folders == true)
        model.finishName("{database}/{table}")
        #expect(model.fileNames == ["shop/orders.csv", "shop/customers.csv"] && settings.exportName == "{database}/{table}")
        await model.run(to: folder)
        #expect(try String(contentsOf: folder.appendingPathComponent("shop/customers.csv"), encoding: .utf8).hasPrefix("\"id\",\"name\"\n\"1\",\"Ada\""))
        let failing = tables(["customers"], Shop(fails: true))
        failing.options.format = .excel
        failing.finishName("{year}/deep/{table}")
        await failing.run(to: folder)
        #expect(failing.problem?.contains("gone") == true)
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent(FileNamePattern.fill("{year}", .init(), date: Date())).path))
    }

    @Test("SQL of one table: the drop, the structure and the content are chosen; packed when asked")
    func oneTable() async throws {
        let grid = TableGridModel(table: "orders", schema: nil, browser: Shop())
        grid.item = items[0]
        await grid.load()
        let page = RowExportModel(scope: .page, grid: grid, settings: settings)
        #expect(!page.options.includesStructure && page.title == "Export current page")
        let model = RowExportModel(scope: .table, grid: grid, settings: settings)
        #expect(model.offersStructure && model.options.includesStructure)
        model.options.format = .sql
        model.options.includesDrop = true
        model.options.gzip = true
        #expect(model.fileName == "orders.sql.gz")
        let url = folder.appendingPathComponent(model.fileName)
        await model.run(to: url)
        let text = String(decoding: try #require(GzipFile.unpacked(try Data(contentsOf: url))), as: UTF8.self)
        #expect(text.contains("DROP TABLE IF EXISTS \"orders\";\nDO $tableglass$"))
        #expect(text.contains("INSERT INTO orders (id, mood) OVERRIDING SYSTEM VALUE"))
        #expect(model.result?.contains("twice by itself") == true)
        model.options.includesContent = false
        model.options.includesStructure = false
        model.options.includesDrop = false
        #expect(!model.check())
        model.customizeName()
        model.finishName(nil)
        #expect(model.pattern == "{table}")
    }

    @Test("The space as quote character")
    func spaceQuote() {
        var options = ExportOptions()
        options.quote = .space
        #expect(ExportWriter.field("a b", isNumber: false, options) == " a  b ")
    }

    @Test("A MySQL file never names its database: it would drop the tables there, wherever it is imported")
    func noDatabaseName() async throws {
        let table = SidebarItem(name: "customers", kind: .table, group: "Tables", schema: "live")
        for isMySQL in [true, false] {
            let model = TablesExportModel(items: [table], ticked: ["customers"], browser: Shop(isMySQL: isMySQL), database: "live", settings: settings)
            model.options.format = .sql
            model.setAll(\.drop, true)
            model.finishName(isMySQL ? "my" : "pg")
            await model.run(to: folder)
            let text = try String(contentsOf: folder.appendingPathComponent(isMySQL ? "my.sql" : "pg.sql"), encoding: .utf8)
            #expect(text.contains(isMySQL ? "EXISTS \"customers\";" : "EXISTS \"live\".\"customers\";"))
            #expect(text.contains(isMySQL ? "INTO customers " : "INTO live.customers "))
            #expect(text.contains("SET FOREIGN_KEY_CHECKS = 1;") == isMySQL)
        }
    }

    @Test("A new table takes text in every column when asked")
    func textColumns() throws {
        let url = folder.appendingPathComponent("people.csv")
        try Data("id,zip\n1,123\n".utf8).write(to: url)
        let model = FileImportModel(file: url, tables: [], table: nil, browser: Shop())
        model.createsTable = true
        #expect(model.newColumnKinds == [.integer, .integer])
        model.newTypes = .text
        #expect(model.createStatement.contains("\"id\" TEXT,\n    \"zip\" TEXT"))
        model.newTypes = .detected
        #expect(model.newColumnKinds == [.integer, .integer])
    }
}
