import Foundation
import TableGlassCore
import Testing
@testable import TableGlassKit

/// A table of numbered rows held in memory, with a record of what was asked of it.
private final class FakeTable: TableBrowsing, @unchecked Sendable {
    var total: Int
    var failure: String?
    private(set) var requests: [(sorts: [GridSort], limit: Int, offset: Int)] = []
    private(set) var counts = 0

    init(total: Int) {
        self.total = total
    }

    func fetchPage(table: String, schema: String?, sorts: [GridSort], limit: Int, offset: Int) async throws -> GridPage {
        requests.append((sorts, limit, offset))
        if let failure { throw ConnectionFailure(failure) }
        let descending = sorts.first?.descending ?? false
        let ids = (0..<total).map { descending ? total - $0 : $0 + 1 }
        let rows = ids.dropFirst(offset).prefix(limit).map { id -> [GridValue] in
            [.number(String(id)), .text("row \(id)"), id % 2 == 0 ? .null : .text("")]
        }
        return GridPage(
            columns: [GridColumn(name: "id", typeName: "int4"), GridColumn(name: "label", typeName: "text"), GridColumn(name: "note", typeName: "text")],
            rows: Array(rows)
        )
    }

    func countRows(table: String, schema: String?) async throws -> Int {
        counts += 1
        return total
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
