import Foundation
import TableGlassCore
import Testing
@testable import TableGlassKit

/// A table of numbered rows held in memory, with a record of what was asked of it.
private final class FakeTable: TableBrowsing, @unchecked Sendable {
    var total: Int
    var failure: String?
    private(set) var requests: [(sorts: [GridSort], limit: Int, offset: Int)] = []
    private(set) var filters: [[GridFilter]] = []
    /// A condition the fake server refuses.
    var refused: String?
    private(set) var counts = 0

    init(total: Int) {
        self.total = total
    }

    func fetchPage(table: String, schema: String?, filters: [GridFilter], sorts: [GridSort], limit: Int, offset: Int) async throws -> GridPage {
        requests.append((sorts, limit, offset))
        self.filters.append(filters)
        if let failure { throw ConnectionFailure(failure) }
        if let refused, filters.contains(GridFilter(.rawSQL(refused))) { throw ConnectionFailure("syntax error") }
        let descending = sorts.first?.descending ?? false
        let ids = (0..<matching(filters)).map { descending ? total - $0 : $0 + 1 }
        let rows = ids.dropFirst(offset).prefix(limit).map { id -> [GridValue] in
            [.number(String(id)), .text("row \(id)"), id % 2 == 0 ? .null : .text("")]
        }
        return GridPage(
            columns: [GridColumn(name: "id", typeName: "int4"), GridColumn(name: "label", typeName: "text"), GridColumn(name: "note", typeName: "text")],
            rows: Array(rows)
        )
    }

    func countRows(table: String, schema: String?, filters: [GridFilter]) async throws -> Int {
        counts += 1
        return matching(filters)
    }

    /// With a filter the first rows match: as many as the first value of the first condition says, else 2.
    private func matching(_ filters: [GridFilter]) -> Int {
        guard let first = filters.first else { return total }
        if case .compare(_, _, let values) = first.condition, let count = values.first.flatMap(Int.init) { return min(count, total) }
        return min(2, total)
    }
}

@MainActor
@Suite("Data grid: pages, order, columns, copy")
struct TableGridModelTests {
    private func grid(_ total: Int) -> (TableGridModel, FakeTable) {
        let table = FakeTable(total: total)
        return (TableGridModel(table: "orders", schema: "public", browser: table), table)
    }

    @Test("The first page holds 300 rows and the count is read once")
    func firstPage() async {
        let (model, table) = grid(1000)
        #expect(model.countText == "Loading…")
        await model.load()
        #expect(model.rows.count == 300)
        #expect(model.columns.map(\.name) == ["id", "label", "note"])
        #expect(model.countText == "Rows 1–300 of 1,000")
        #expect(!model.canGoBack)
        #expect(model.canGoForward)
        await model.nextPage()
        #expect(table.counts == 1)
        #expect(model.countText == "Rows 301–600 of 1,000")
    }

    @Test("Next stops at the last page, previous at the first")
    func pageEnds() async {
        let (model, table) = grid(650)
        await model.load()
        await model.nextPage()
        await model.nextPage()
        #expect(model.countText == "Rows 601–650 of 650")
        #expect(!model.canGoForward)
        let asked = table.requests.count
        await model.nextPage()
        #expect(table.requests.count == asked)
        await model.previousPage()
        await model.previousPage()
        await model.previousPage()
        #expect(model.offset == 0)
    }

    @Test("An empty table says so")
    func emptyTable() async {
        let (model, _) = grid(0)
        await model.load()
        #expect(model.rows.isEmpty)
        #expect(model.countText == "No rows")
        #expect(!model.canGoForward)
    }

    @Test("Limit and offset are checked before they are used", arguments: [
        ("abc", "0", "Limit must be a whole number from 1 to 100,000."),
        ("0", "0", "Limit must be a whole number from 1 to 100,000."),
        ("", "0", "Limit must be a whole number from 1 to 100,000."),
        ("1.5", "0", "Limit must be a whole number from 1 to 100,000."),
        ("100001", "0", "Limit must be a whole number from 1 to 100,000."),
        ("50", "-1", "Offset must be a whole number, 0 or more."),
        ("50", "x", "Offset must be a whole number, 0 or more."),
    ])
    func wrongPageSettings(limit: String, offset: String, message: String) async {
        let (model, table) = grid(1000)
        await model.load()
        model.openPageSettings()
        #expect(model.limitText == "300")
        #expect(model.offsetText == "0")
        model.limitText = limit
        model.offsetText = offset
        let accepted = await model.applyPageSettings()
        #expect(!accepted)
        #expect(model.pageError == message)
        #expect(model.showsPageSettings)
        #expect(model.limit == 300)
        #expect(table.requests.count == 1)
    }

    @Test("Limit and offset move the page")
    func pageSettings() async {
        let (model, _) = grid(1000)
        await model.load()
        model.openPageSettings()
        model.limitText = " 50 "
        model.offsetText = "980"
        let accepted = await model.applyPageSettings()
        #expect(accepted)
        #expect(!model.showsPageSettings)
        #expect(model.countText == "Rows 981–1,000 of 1,000")
        #expect(!model.canGoForward)
        model.openPageSettings()
        model.offsetText = "5000"
        await model.applyPageSettings()
        #expect(model.countText == "No rows on this page · 1,000 in the table")
    }

    @Test("A header click orders descending, then ascending, then not at all, from the first page")
    func cycleSort() async {
        let (model, table) = grid(1000)
        await model.load()
        await model.nextPage()
        await model.cycleSort("id")
        #expect(model.sorts == [GridSort(column: "id", descending: true)])
        #expect(model.offset == 0)
        #expect(model.rows.first?.first == .number("1000"))
        await model.cycleSort("id")
        #expect(model.sorts == [GridSort(column: "id", descending: false)])
        await model.cycleSort("id")
        #expect(model.sorts.isEmpty)
        await model.cycleSort("id")
        await model.cycleSort("label")
        #expect(model.sorts == [GridSort(column: "label", descending: true)])
        #expect(table.requests.last?.sorts == model.sorts)
    }

    @Test("Several columns can be ordered by, and one taken out again")
    func multiSort() async {
        let (model, _) = grid(10)
        await model.load()
        await model.setSort("label", descending: false)
        await model.setSort("id", descending: true, adding: true)
        #expect(model.sorts == [GridSort(column: "label", descending: false), GridSort(column: "id", descending: true)])
        await model.setSort("label", descending: true, adding: true)
        #expect(model.sorts == [GridSort(column: "id", descending: true), GridSort(column: "label", descending: true)])
        await model.removeSort("id")
        #expect(model.sorts == [GridSort(column: "label", descending: true)])
        // A header click on a table ordered by several columns starts over with that column.
        await model.setSort("id", descending: false, adding: true)
        await model.cycleSort("label")
        #expect(model.sorts == [GridSort(column: "label", descending: true)])
    }

    @Test("Columns can be hidden, but never the last one")
    func hideColumns() async {
        let (model, _) = grid(5)
        await model.load()
        model.hideColumn("label")
        model.hideColumn("nothing")
        #expect(model.visibleColumns.map(\.column.name) == ["id", "note"])
        #expect(model.visibleColumns.map(\.index) == [0, 2])
        model.hideColumn("id")
        model.hideColumn("note")
        #expect(model.visibleColumns.map(\.column.name) == ["note"])
        model.showAllColumns()
        #expect(model.visibleColumns.count == 3)
    }

    @Test("Copy gives the selected rows as tab-separated lines of the visible columns")
    func copy() async {
        let (model, _) = grid(5)
        await model.load()
        #expect(model.copyText() == nil)
        model.selectedRows = [0, 1]
        #expect(model.copyText() == "1\trow 1\t\n2\trow 2\tNULL")
        model.hideColumn("label")
        #expect(model.copyText() == "1\t\n2\tNULL")
        #expect(model.detailRow?.map(\.column.name) == ["id", "label", "note"])
    }

    @Test("A failed reload keeps the rows and reports the reason; a failed first load has no rows")
    func failures() async {
        let (model, table) = grid(5)
        await model.load()
        table.failure = "relation does not exist"
        await model.reload()
        #expect(model.error == "relation does not exist")
        #expect(model.rows.count == 5)
        #expect(model.countText == "Rows 1–5 of 5")
        table.failure = nil
        await model.reload()
        #expect(model.error == nil)

        let (broken, brokenTable) = grid(5)
        brokenTable.failure = "permission denied"
        await broken.load()
        #expect(broken.error == "permission denied")
        #expect(broken.columns.isEmpty)
        #expect(broken.countText == "")
        #expect(!broken.isFirstLoad)
    }

    @Test("Reload counts the rows again and clears the selection")
    func reload() async {
        let (model, table) = grid(5)
        await model.load()
        model.selectedRows = [1]
        table.total = 7
        await model.reload()
        #expect(model.countText == "Rows 1–7 of 7")
        #expect(model.selectedRows.isEmpty)
        #expect(table.counts == 2)
    }
}

@MainActor
@Suite("Data grid: filter bar")
struct TableGridFilterTests {
    private func grid(_ total: Int = 1000) async -> (TableGridModel, FakeTable) {
        let table = FakeTable(total: total)
        let model = TableGridModel(table: "orders", schema: nil, browser: table)
        await model.load()
        return (model, table)
    }

    @Test("Opening the bar gives one line on the first column; closing keeps the lines")
    func toggle() async {
        let (model, _) = await grid()
        model.toggleFilterBar()
        #expect(model.showsFilterBar)
        #expect(model.filterLines.map(\.column) == ["id"])
        #expect(model.filterLines[0].op == .equal)
        model.filterLines[0].value = "7"
        model.toggleFilterBar()
        #expect(!model.showsFilterBar)
        model.toggleFilterBar()
        #expect(model.filterLines.map(\.value) == ["7"])
    }

    @Test("Apply on a line filters by that line alone, from the first page, and counts again")
    func applyOne() async {
        let (model, table) = await grid()
        await model.nextPage()
        model.toggleFilterBar()
        model.filterLines[0].value = "5"
        let id = model.filterLines[0].id
        await model.applyFilter(id)
        #expect(table.filters.last == [GridFilter(.compare(column: "id", .equal, values: ["5"]))])
        #expect(model.offset == 0)
        #expect(model.countText == "Rows 1–5 of 5")
        #expect(model.isApplied(model.filterLines[0]))
        model.filterLines[0].value = "6"
        #expect(!model.isApplied(model.filterLines[0]))
    }

    @Test("Apply All joins the checked lines and skips the others")
    func applyAll() async {
        let (model, table) = await grid()
        model.toggleFilterBar()
        model.filterLines[0].value = "9"
        model.addFilterLine(after: model.filterLines[0].id)
        #expect(model.filterLines.map(\.value) == ["9", "9"])
        model.filterLines[1].column = "label"
        model.filterLines[1].op = .contains
        model.filterLines[1].value = "row"
        model.addFilterLine(after: model.filterLines[1].id)
        model.filterLines[2].isOn = false
        await model.applyAllFilters()
        #expect(table.filters.last == [
            GridFilter(.compare(column: "id", .equal, values: ["9"])),
            GridFilter(.compare(column: "label", .contains, values: ["row"])),
        ])
        #expect(model.isApplied(model.filterLines[0]))
        #expect(model.isApplied(model.filterLines[1]))
        #expect(!model.isApplied(model.filterLines[2]))
        model.filterLines[0].isOn = false
        model.filterLines[1].isOn = false
        await model.applyAllFilters()
        #expect(model.filterProblem == "No filter line is checked.")
        #expect(model.appliedFilters.count == 2)
    }

    @Test("Each operator takes its values from the line")
    func lineConditions() throws {
        var line = TableGridModel.FilterLine(column: "amount")
        line.op = .isNull
        line.value = "ignored"
        #expect(try line.filter() == GridFilter(.compare(column: "amount", .isNull, values: [])))
        line.op = .inList
        line.value = " 1, 2 ,,3 "
        #expect(try line.filter() == GridFilter(.compare(column: "amount", .inList, values: ["1", "2", "3"])))
        line.value = " , "
        #expect(throws: TableGridModel.FilterProblem("IN on amount needs a list of values, separated by commas.")) { try line.filter() }
        line.op = .between
        line.value = "1"
        #expect(throws: TableGridModel.FilterProblem("BETWEEN on amount needs two values.")) { try line.filter() }
        line.secondValue = "9"
        #expect(try line.filter() == GridFilter(.compare(column: "amount", .between, values: ["1", "9"])))
        line.op = .equal
        line.value = ""
        #expect(try line.filter() == GridFilter(.compare(column: "amount", .equal, values: [""])))
        var raw = TableGridModel.FilterLine(column: nil)
        #expect(throws: TableGridModel.FilterProblem("Type the condition for the Raw SQL line.")) { try raw.filter() }
        raw.value = "  amount > 1 "
        #expect(try raw.filter() == GridFilter(.rawSQL("amount > 1")))
    }

    @Test("A line that cannot be used is reported and nothing is read")
    func wrongLine() async {
        let (model, table) = await grid()
        model.toggleFilterBar()
        model.filterLines[0].op = .between
        let asked = table.requests.count
        await model.applyFilter(model.filterLines[0].id)
        #expect(model.filterProblem == "BETWEEN on id needs two values.")
        #expect(table.requests.count == asked)
        #expect(model.appliedFilters.isEmpty)
    }

    @Test("A condition the server refuses is reported in the bar; the rows and the old filter stay")
    func refused() async {
        let (model, table) = await grid()
        table.refused = "amount >"
        model.toggleFilterBar()
        model.filterLines[0].value = "4"
        await model.applyFilter(model.filterLines[0].id)
        model.addFilterLine(after: model.filterLines[0].id)
        model.filterLines[1].column = nil
        model.filterLines[1].value = "amount >"
        await model.applyFilter(model.filterLines[1].id)
        #expect(model.filterProblem == "syntax error")
        #expect(model.error == nil)
        #expect(model.rows.count == 4)
        #expect(model.appliedFilters == [GridFilter(.compare(column: "id", .equal, values: ["4"]))])
        #expect(model.isApplied(model.filterLines[0]))
    }

    @Test("Clear shows the whole table again and keeps the lines")
    func clear() async {
        let (model, _) = await grid()
        model.toggleFilterBar()
        model.filterLines[0].value = "3"
        await model.applyAllFilters()
        #expect(model.countText == "Rows 1–3 of 3")
        await model.clearFilters()
        #expect(model.appliedFilters.isEmpty)
        #expect(model.countText == "Rows 1–300 of 1,000")
        #expect(model.filterLines.count == 1)
        #expect(!model.isApplied(model.filterLines[0]))
    }

    @Test("Removing an applied line reads the table without it; removing the last line closes the bar")
    func remove() async {
        let (model, _) = await grid()
        model.toggleFilterBar()
        model.filterLines[0].value = "3"
        await model.applyAllFilters()
        await model.removeFilterLine(model.filterLines[0].id)
        #expect(model.filterLines.isEmpty)
        #expect(!model.showsFilterBar)
        #expect(model.appliedFilters.isEmpty)
        #expect(model.countText == "Rows 1–300 of 1,000")
    }

    @Test("Filter with column reuses an empty first line, else adds a line")
    func startOnColumn() async {
        let (model, _) = await grid()
        model.startFilter(on: "label")
        #expect(model.showsFilterBar)
        #expect(model.filterLines.map(\.column) == ["label"])
        #expect(model.focusedLineID == model.filterLines[0].id)
        model.filterLines[0].value = "x"
        model.startFilter(on: "note")
        #expect(model.filterLines.map(\.column) == ["label", "note"])
    }

    @Test("A filter that matches nothing says so")
    func noMatch() async {
        let (model, _) = await grid()
        model.toggleFilterBar()
        model.filterLines[0].value = "0"
        await model.applyAllFilters()
        #expect(model.rows.isEmpty)
        #expect(model.countText == "No rows match the filter")
    }
}

@Suite("Data grid: how values are shown")
struct GridValueTests {
    @Test("NULL and empty values show a placeholder word")
    func placeholders() {
        #expect(GridValue.null.display == "NULL")
        #expect(GridValue.null.isPlaceholder)
        #expect(GridValue.text("").display == "EMPTY")
        #expect(GridValue.text("").copyText == "")
        #expect(GridValue.text("NULL").isPlaceholder == false)
        #expect(GridValue.binary(Data()).display == "EMPTY")
        #expect(GridValue.bool(true).display == "TRUE")
    }

    @Test("Binary data is shown as hex, cut short in the cell and whole when copied")
    func binary() {
        #expect(GridValue.binary(Data([0xDE, 0xAD, 0xBE, 0xEF])).display == "0xDEADBEEF")
        let long = GridValue.binary(Data(repeating: 0xAB, count: 40))
        #expect(long.display.count == 2 + 64 + 1)
        #expect(long.copyText.count == 2 + 80)
    }

    @Test("Values of the database core become grid values")
    func fromCore() {
        #expect(GridValue(Value.null) == .null)
        #expect(GridValue(Value.int(value: -5)) == .number("-5"))
        #expect(GridValue(Value.uInt(value: 18_446_744_073_709_551_615)) == .number("18446744073709551615"))
        #expect(GridValue(Value.decimal(value: "12345.678900")) == .number("12345.678900"))
        #expect(GridValue(Value.float(value: 3)) == .number("3"))
        #expect(GridValue(Value.float(value: 1.5)) == .number("1.5"))
        #expect(GridValue(Value.float(value: -0.000001)) == .number("-0.000001"))
        #expect(GridValue(Value.float(value: .infinity)) == .number("inf"))
        #expect(GridValue(Value.uuid(value: "a0ee")) == .text("a0ee"))
        #expect(GridValue(Value.dateTime(value: "2026-12-22 13:45:30")) == .moment("2026-12-22 13:45:30"))
        #expect(GridValue(Value.json(value: "[]")) == .json("[]"))
        #expect(GridValue(Value.array(values: [.int(value: 1), .null, .text(value: "a b")])) == .text("{1,NULL,a b}"))
    }
}

@MainActor
@Suite("Data grid: tabs")
struct WorkspaceGridTests {
    private struct Backend: WorkspaceBackend {
        let table: FakeTable?
        func serverVersion() async throws -> String { "Fake 1.0" }
        func loadItems() async throws -> [SidebarSection] { [] }
        func disconnect() async {}
        var browser: TableBrowsing? { table }
    }

    private struct Connector: WorkspaceConnector {
        var rows = true
        func open(_ connection: SavedConnection) async throws -> WorkspaceBackend {
            Backend(table: rows ? FakeTable(total: 3) : nil)
        }
    }

    private let orders = SidebarItem(name: "orders", kind: .table, group: "Tables", schema: "public")
    private let customers = SidebarItem(name: "customers", kind: .view, group: "Views")
    private let total = SidebarItem(name: "total", kind: .function, group: "Functions")

    @Test("A table or view tab gets a grid; a function tab does not")
    func gridPerTab() async {
        let model = WorkspaceModel(connection: SavedConnection(driver: .postgres), connector: Connector())
        await model.connect()
        model.openItem(orders)
        let first = model.currentGrid
        #expect(first?.table == "orders")
        #expect(first?.schema == "public")
        model.openItem(customers, inNewTab: true)
        #expect(model.currentGrid?.table == "customers")
        #expect(model.grids.count == 2)
        model.openItem(orders)
        #expect(model.currentGrid === first)
        model.openItem(total, inNewTab: true)
        #expect(model.currentGrid == nil)
    }

    @Test("Closing a tab forgets its grid; reusing a tab replaces it")
    func gridLifetime() async {
        let model = WorkspaceModel(connection: SavedConnection(driver: .postgres), connector: Connector())
        await model.connect()
        model.openItem(orders)
        model.openItem(customers)
        #expect(model.grids.count == 1)
        #expect(model.currentGrid?.table == "customers")
        if let id = model.selectedTabID {
            model.closeTab(id)
        }
        #expect(model.grids.isEmpty)
    }

    @Test("Open tables read their rows again after a reconnect, and show nothing while disconnected")
    func reconnect() async {
        let model = WorkspaceModel(connection: SavedConnection(driver: .postgres), connector: Connector())
        await model.connect()
        model.openItem(orders)
        let before = model.currentGrid
        await model.disconnect()
        #expect(model.currentGrid == nil)
        await model.connect()
        #expect(model.currentGrid?.table == "orders")
        #expect(model.currentGrid !== before)
    }

    @Test("An engine without table rows opens no grid")
    func noRows() async {
        let model = WorkspaceModel(connection: SavedConnection(driver: .postgres), connector: Connector(rows: false))
        await model.connect()
        model.openItem(orders)
        #expect(model.currentGrid == nil)
    }
}
