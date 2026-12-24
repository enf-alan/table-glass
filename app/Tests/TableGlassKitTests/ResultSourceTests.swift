import Foundation
import Testing
@testable import TableGlassKit

@Suite("Results: which table the rows come from")
struct ResultSourceTests {
    private func find(_ sql: String, folds: Bool = true) -> ResultSource? { ResultSource.find(in: sql, foldsNames: folds) }

    @Test("One table with its columns, alias, schema and quotes")
    func simple() {
        #expect(find("select id, name, email, upper(country) as land from customers order by id limit 5;")
            == ResultSource(schema: nil, table: "customers", items: [.column("id"), .column("name"), .column("email"), .other]))
        #expect(find("SELECT * FROM Orders") == ResultSource(schema: nil, table: "orders", items: [.all]))
        #expect(find("SELECT * FROM Orders", folds: false)?.table == "Orders")
        #expect(find("select o.*, o.id + 1 from shop.orders as o where o.id in (select 1 union select 2)")
            == ResultSource(schema: "shop", table: "orders", items: [.all, .other]))
        #expect(find("select \"Id\", id as id, id as nr, null, x.id from \"Weird \"\"Table\"\"\" t")
            == ResultSource(schema: nil, table: "Weird \"Table\"", items: [.column("Id"), .column("id"), .other, .other, .other]))
        #expect(find("-- a, b from c\nselect extract(year from d), d from t")?.items == [.other, .column("d")])
    }

    @Test("A query is put on one line only where that changes nothing")
    func oneLine() {
        #expect(SQLScanner.oneLine("select 1\nfrom t") == "select 1 from t")
        for sql in ["-- chart: bar\nselect 1", "select 'a\nb'", "# note\nselect 1"] { #expect(SQLScanner.oneLine(sql) == sql) }
    }

    @Test("Rows of no one table have no source")
    func refused() {
        for sql in [
            "select distinct id from t", "select a.id from a, b", "select a.id from a join b on a.x = b.x", "select id from t group by id",
            "select id from t union select id from u", "select id from t where a = 1 union all select 1", "select id from (select 1 id) t",
            "select 1", "update t set a = 1", "with t as (select 1) select * from t", "select * from f(1)", "select id from t having true",
            "select id into b from t", "select id from only t", "", "select", "select * from",
        ] { #expect(find(sql) == nil, "\(sql)") }
    }

    @Test("Columns can be changed only with the whole key, under their own names")
    func editable() throws {
        func columns(_ names: String...) -> [GridColumn] { names.map { GridColumn(name: $0, typeName: "text") } }
        let info = [GridColumnInfo(name: "id", isPrimaryKey: true, isNullable: false), GridColumnInfo(name: "name", isPrimaryKey: false, isNullable: false)]
        #expect(try #require(find("select id, name, upper(name) as big from t")).editableColumns(columns("id", "name", "big"), info: info) == [0, 1])
        #expect(try #require(find("select * from t")).editableColumns(columns("id", "name"), info: info) == [0, 1])
        #expect(try #require(find("select name from t")).editableColumns(columns("name"), info: info) == nil)
        #expect(try #require(find("select id, id from t")).editableColumns(columns("id", "id"), info: info) == nil)
        // The table is not what it was.
        #expect(try #require(find("select * from t")).editableColumns(columns("id", "other"), info: info) == nil)
        #expect(try #require(find("select id, name from t")).editableColumns(columns("id", "name"), info: [GridColumnInfo(name: "id", isPrimaryKey: false, isNullable: false)]) == nil)
    }
}

/// A table "people" (id, name) that a query reads and a commit changes.
private final class People: TableBrowsing, QueryRunning, TableResolving, @unchecked Sendable {
    var names = ["Ada", "Zoë"]
    var applied: [GridEditSet] = []
    var ran: [String] = []
    var failsReading = false
    let usesBackslashEscapes = false
    let foldsNames = true

    func cancelQuery() async {}
    func home(of table: String, schema: String?) async throws -> String? { table == "people" ? "public" : nil }
    func columnInfo(table: String, schema: String?) async throws -> [GridColumnInfo] {
        [GridColumnInfo(name: "id", isPrimaryKey: true, isNullable: false), GridColumnInfo(name: "name", isPrimaryKey: false, isNullable: true)]
    }
    func run(sql: String, maxRows: Int?) async -> QueryOutcome {
        ran.append(sql)
        if failsReading { return QueryOutcome(failure: "connection lost") }
        let rows: [[GridValue]] = names.enumerated().map { [.number("\($0 + 1)"), .text($1), .number("\($1.count)")] }
        return QueryOutcome(results: [QueryResult(columns: ["id", "name", "size"].map { GridColumn(name: $0, typeName: "text") }, rows: rows, truncated: false)])
    }
    func fetchPage(table: String, schema: String?, filters: [GridFilter], sorts: [GridSort], limit: Int, offset: Int) async throws -> GridPage { GridPage(columns: [], rows: []) }
    func countRows(table: String, schema: String?, filters: [GridFilter]) async throws -> Int { 0 }
    func previewEdits(table: String, schema: String?, edits: GridEditSet) throws -> [String] {
        edits.edits.map { edit in
            if case .insert(let values) = edit { return "INSERT \(schema ?? "-").\(table) \(values.map(\.column))" }
            return "CHANGE \(schema ?? "-").\(table)"
        }
    }
    func applyEdits(table: String, schema: String?, edits: GridEditSet) async throws {
        applied.append(edits)
        for case .update(let key, let changes) in edits.edits {
            if let id = key.first.flatMap({ Int($0.value.display) }), let name = changes.first { names[id - 1] = name.value.display }
        }
    }
}

@MainActor
@Suite("Results: rows of one table can be changed")
struct ResultEditingTests {
    private func open(_ sql: String, _ people: People = People()) async throws -> (QueryTabModel, TableGridModel, People) {
        let tab = QueryTabModel(runner: people)
        tab.writer = { people }
        tab.text = sql
        await tab.run(.all)
        await tab.settle()
        let grid = try #require(tab.shownGrid)
        await grid.load()
        return (tab, grid, people)
    }

    private let plain = "select id, name, length(name) as size from people"

    @Test("A change is written to the table, and the query is read again")
    func commit() async throws {
        let (tab, grid, people) = try await open(plain)
        #expect(grid.isEditable && grid.canEdit(row: 0, column: 1) && !grid.canEdit(row: 0, column: 2))
        grid.setText("Grace", row: 1, column: 1)
        #expect(tab.changedResults.count == 1)
        // Running again would lose it.
        await tab.run(.all)
        #expect(people.ran.count == 1 && tab.statusIsError && grid.editProblem?.contains("not saved") == true)
        await grid.commitChanges()
        #expect(people.names == ["Ada", "Grace"] && people.ran.count == 2 && !grid.hasChanges)
        #expect(grid.displayValue(row: 1, column: 2) == .number("5"))
        #expect(!tab.statusIsError && tab.changedResults.isEmpty)
    }

    @Test("A worked-out column refuses with its reason")
    func fixed() async throws {
        let (_, grid, _) = try await open(plain)
        grid.setText("9", row: 0, column: 2)
        #expect(!grid.hasChanges && grid.editProblem?.contains("\"size\"") == true)
        grid.selectedRows = [0]
        grid.duplicateSelectedRows()
        #expect(grid.displayValue(row: 2, column: 2) != .number("3"))
    }

    @Test("Saved but not read again is said")
    func readingFails() async throws {
        let (_, grid, people) = try await open(plain)
        grid.setText("Grace", row: 0, column: 1)
        people.failsReading = true
        await grid.commitChanges()
        #expect(people.names[0] == "Grace")
        #expect([grid.error, grid.editProblem].compactMap { $0 }.joined().contains("The changes are saved"))
    }

    @Test("Other results stay as they are, but give INSERT statements")
    func readOnly() async throws {
        let (_, grid, people) = try await open("select count(*) as id, name, 1 as size from people group by name")
        #expect(!grid.isEditable && people.applied.isEmpty)
        #expect(try grid.insertStatements(columns: ["id"], rows: [[.number("1")]]) == ["INSERT -.result [\"id\"]"])
        let (_, source, _) = try await open(plain)
        #expect(try source.insertStatements(columns: ["id", "size"], rows: [[.number("1"), .number("3")]]) == ["INSERT public.people [\"id\"]"])
    }

    @Test("A query draws the chart its comment asks for; the next run keeps the chart")
    func chart() async throws {
        let (tab, _, _) = try await open("-- chart: bar, x: NAME, y: size\n" + plain)
        #expect(tab.shownChart?.spec.x == "name" && tab.shownChart?.data.points.count == 2)
        tab.shownChart?.spec.kind = .pie
        tab.text = plain
        await tab.run(.all)
        #expect(tab.shownChart?.spec.kind == .pie)
        tab.showChart(false)
        #expect(tab.shownChart == nil)
        await tab.run(.all)
        #expect(tab.shownChart == nil)
    }
}
