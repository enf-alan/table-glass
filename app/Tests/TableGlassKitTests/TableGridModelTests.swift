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

    var keys = ["id"]
    /// Where the "label" column points, when it is a foreign key.
    var labelReference: GridReference?
    private(set) var applied: [GridEditSet] = []
    var refuseEdits: String?

    func columnInfo(table: String, schema: String?) async throws -> [GridColumnInfo] {
        ["id", "label", "note"].map {
            GridColumnInfo(name: $0, isPrimaryKey: keys.contains($0), isNullable: $0 != "id", reference: $0 == "label" ? labelReference : nil)
        }
    }

    func previewEdits(table: String, schema: String?, edits: GridEditSet) throws -> [String] {
        if let refuseEdits { throw ConnectionFailure(refuseEdits) }
        return edits.edits.map { edit in
            switch edit {
            case .update: "UPDATE"
            case .insert: "INSERT"
            case .delete: "DELETE"
            }
        }
    }

    func applyEdits(table: String, schema: String?, edits: GridEditSet) async throws {
        if let refuseEdits { throw ConnectionFailure(refuseEdits) }
        applied.append(edits)
        for edit in edits.edits {
            if case .insert = edit { total += 1 }
            if case .delete = edit { total -= 1 }
        }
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
        #expect(model.countText == "1-300 of 1,000 rows")
        #expect(!model.canGoBack)
        #expect(model.canGoForward)
        await model.nextPage()
        #expect(table.counts == 1)
        #expect(model.countText == "301-600 of 1,000 rows")
    }

    @Test("Next stops at the last page, previous at the first")
    func pageEnds() async {
        let (model, table) = grid(650)
        await model.load()
        await model.nextPage()
        await model.nextPage()
        #expect(model.countText == "601-650 of 650 rows")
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
        #expect(model.countText == "0 rows")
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
        #expect(model.countText == "981-1,000 of 1,000 rows")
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

    @Test("With no order chosen the page is read in primary key order; a table without a key is read as it comes")
    func defaultOrder() async {
        let (model, table) = grid(10)
        await model.load()
        #expect(model.sorts.isEmpty)
        #expect(table.requests.last?.sorts == [GridSort(column: "id", descending: false)])
        let bare = FakeTable(total: 3)
        bare.keys = []
        let keyless = TableGridModel(table: "log", schema: nil, browser: bare)
        await keyless.load()
        #expect(bare.requests.last?.sorts == [])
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
        #expect(model.detailFields.map(\.column.name) == ["id", "label", "note"])
    }

    @Test("A failed reload keeps the rows and reports the reason; a failed first load has no rows")
    func failures() async {
        let (model, table) = grid(5)
        await model.load()
        table.failure = "relation does not exist"
        await model.reload()
        #expect(model.error == "relation does not exist")
        #expect(model.rows.count == 5)
        #expect(model.countText == "1-5 of 5 rows")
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
        #expect(model.countText == "1-7 of 7 rows")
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
        #expect(model.countText == "1-5 of 5 rows")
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
        #expect(model.countText == "1-3 of 3 rows")
        await model.clearFilters()
        #expect(model.appliedFilters.isEmpty)
        #expect(model.countText == "1-300 of 1,000 rows")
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
        #expect(model.countText == "1-300 of 1,000 rows")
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

@MainActor
@Suite("Data grid: changes that wait for Commit")
struct TableGridEditTests {
    private func grid(_ total: Int = 5, keys: [String] = ["id"]) async -> (TableGridModel, FakeTable) {
        let table = FakeTable(total: total)
        table.keys = keys
        let model = TableGridModel(table: "orders", schema: nil, browser: table)
        await model.load()
        return (model, table)
    }

    @Test("A typed value is kept as a change; typed back, the cell is no longer changed")
    func editCell() async {
        let (model, _) = await grid()
        var pending: [Bool] = []
        model.onPendingChanged = { pending.append($0) }
        model.setText("renamed", row: 1, column: 1)
        #expect(model.isChanged(row: 1, column: 1))
        #expect(model.displayValue(row: 1, column: 1) == .text("renamed"))
        #expect(model.rows[1][1] == .text("row 2"))
        #expect(model.hasChanges)
        #expect(model.changeCount == 1)
        model.setText("row 2", row: 1, column: 1)
        #expect(!model.hasChanges)
        #expect(pending == [true, false])
    }

    @Test("Typed text becomes the kind of value the column holds")
    func typedKinds() async {
        let (model, _) = await grid()
        model.setText("42", row: 0, column: 0)
        #expect(model.displayValue(row: 0, column: 0) == .number("42"))
        // Row 2's note is NULL; the other rows of the column hold text.
        model.setText("7", row: 1, column: 2)
        #expect(model.displayValue(row: 1, column: 2) == .text("7"))
        #expect(model.editText(row: 1, column: 2) == "7")
        #expect(model.editText(row: 0, column: 2) == "")
        model.setValue(.null, row: 0, column: 1)
        #expect(model.displayValue(row: 0, column: 1) == .null)
    }

    @Test("The values from before a commit are comments; a value of two lines stays inside its comment")
    func originals() async {
        let (model, _) = await grid()
        model.setText("one\r\nDROP TABLE x;\u{2028}y", row: 0, column: 1)
        await model.commitChanges()
        var told: [String] = []
        model.onCommitted = { _, originals in told = originals }
        model.setText("two", row: 0, column: 1)
        #expect(model.originalValues().count == 1)
        #expect(model.originalValues()[0].hasPrefix("-- Original values of the changed row: id = 1, label = "))
        #expect(model.originalValues().allSatisfy { line in !line.contains(where: \.isNewline) })
        await model.commitChanges()
        #expect(told.count == 1)
    }

    @Test("Updates find the row by its primary key and carry only the changed cells")
    func updateByKey() async {
        let (model, table) = await grid()
        model.setText("a", row: 0, column: 1)
        model.setValue(.null, row: 0, column: 2)
        model.setText("b", row: 2, column: 1)
        #expect(model.editSet() == GridEditSet(keyIsPrimary: true, edits: [
            .update(key: [GridCell("id", .number("1"))], changes: [GridCell("label", .text("a")), GridCell("note", .null)]),
            .update(key: [GridCell("id", .number("3"))], changes: [GridCell("label", .text("b"))]),
        ]))
        await model.commitChanges()
        #expect(table.applied.count == 1)
        #expect(!model.hasChanges)
        #expect(model.editProblem == nil)
    }

    @Test("Without a primary key a row is found by all its values")
    func updateWithoutKey() async {
        let (model, _) = await grid(keys: [])
        model.setText("a", row: 1, column: 1)
        #expect(model.editSet() == GridEditSet(keyIsPrimary: false, edits: [
            .update(key: [GridCell("id", .number("2")), GridCell("label", .text("row 2")), GridCell("note", .null)], changes: [GridCell("label", .text("a"))]),
        ]))
    }

    @Test("New rows start at the defaults, are shown under the page, and leave out what was not filled in")
    func addRows() async {
        let (model, table) = await grid()
        let row = model.addRow()
        #expect(row == 5)
        #expect(model.displayRowCount == 6)
        #expect(model.rowState(5) == .inserted)
        #expect(model.displayValue(row: 5, column: 1) == nil)
        #expect(model.selectedRows == [5])
        model.setText("new", row: 5, column: 1)
        model.setText("x", row: 5, column: 2)
        model.setValue(nil, row: 5, column: 2)
        #expect(model.editSet().edits == [.insert(values: [GridCell("label", .text("new"))])])
        await model.commitChanges()
        #expect(table.applied.last?.edits.count == 1)
        #expect(model.countText == "1-6 of 6 rows")
    }

    @Test("Duplicated rows copy the values but not the key")
    func duplicate() async {
        let (model, _) = await grid()
        model.setText("edited", row: 0, column: 1)
        model.selectedRows = [0, 1]
        model.duplicateSelectedRows()
        #expect(model.insertedRows.count == 2)
        #expect(model.insertedRows[0] == [nil, .text("edited"), .text("")])
        #expect(model.insertedRows[1] == [nil, .text("row 2"), .null])
        #expect(model.selectedRows == [5, 6])
    }

    @Test("Copy Selected Cells takes the current column of the selected rows")
    func copyCells() async throws {
        let (model, _) = await grid()
        model.selectedRows = [0, 1]
        #expect(try model.selectedCellsText() == nil)
        model.focusedColumn = 1
        #expect(try model.selectedCellsText() == "row 1\nrow 2")
        #expect(try model.selectedCellsText(as: .insert) == "INSERT;\nINSERT;")
        model.focusedColumn = 2
        #expect(try model.selectedCellsText() == "\nNULL")
    }

    @Test("Paste adds the clipboard's lines as new rows")
    func pasteRows() async {
        let (model, _) = await grid()
        model.pasteRows("DEFAULT\tpasted\tNULL\r\n9\tshort\n\n")
        #expect(model.insertedRows.count == 2)
        #expect(model.insertedRows[0] == [nil, .text("pasted"), .null])
        #expect(model.insertedRows[1] == [.number("9"), .text("short"), nil])
        #expect(model.selectedRows == [5, 6])
        model.pasteRows("1\t2\t3\t4")
        #expect(model.insertedRows.count == 2)
        #expect(model.editProblem == "Nothing was pasted: a line of the clipboard has 4 values, and the table shows 3 columns.")
        model.pasteRows("\n")
        #expect(model.editProblem == "The clipboard holds no text to paste.")
    }

    @Test("Paste to Selected Cells fills from the current cell and says what did not fit")
    func pasteCells() async {
        let (model, _) = await grid()
        model.selectedRows = [0, 1, 2]
        model.pasteToSelectedCells("x")
        #expect(model.editProblem?.hasPrefix("Click a cell first") == true)
        model.focusedColumn = 1
        model.pasteToSelectedCells("x")
        #expect((0...2).map { model.displayValue(row: $0, column: 1) } == [.text("x"), .text("x"), .text("x")])
        #expect(model.editProblem == nil)
        model.selectedRows = [0, 1]
        model.pasteToSelectedCells("a\tNULL\tover\nb\tn\nc\tz")
        #expect(model.displayValue(row: 0, column: 1) == .text("a"))
        #expect(model.displayValue(row: 0, column: 2) == .null)
        #expect(model.displayValue(row: 1, column: 2) == .text("n"))
        #expect(model.displayValue(row: 2, column: 1) == .text("x"))
        #expect(model.editProblem == "Pasted 4 cells. Skipped: 1 line of the clipboard had no selected row; 1 value in a line had no column to the right.")
        model.selectedRows = [0, 1, 2]
        model.pasteToSelectedCells("p\nq")
        #expect(model.editProblem == "Pasted 2 cells. Skipped: 1 selected row got nothing, the clipboard has only 2 lines.")
    }

    @Test("Deleting marks rows of the table and removes rows that are new")
    func delete() async {
        let (model, table) = await grid()
        model.addRow()
        model.setText("gone", row: 1, column: 1)
        model.selectedRows = [1, 5]
        model.deleteSelectedRows()
        #expect(model.rowState(1) == .deleted)
        #expect(model.insertedRows.isEmpty)
        #expect(!model.isChanged(row: 1, column: 1))
        #expect(!model.canEdit(row: 1, column: 1))
        #expect(model.editSet().edits == [.delete(key: [GridCell("id", .number("2"))])])
        await model.commitChanges()
        #expect(table.total == 4)
        #expect(model.rows.count == 4)
    }

    @Test("Discard puts everything back")
    func discard() async {
        let (model, _) = await grid()
        model.setText("a", row: 0, column: 1)
        model.addRow()
        model.selectedRows = [2]
        model.deleteSelectedRows()
        model.discardChanges()
        #expect(!model.hasChanges)
        #expect(model.displayRowCount == 5)
        #expect(model.rowState(2) == .normal)
    }

    @Test("Preview lists the statements; a refused commit keeps the changes and says why")
    func previewAndRefusal() async {
        let (model, table) = await grid()
        model.setText("a", row: 0, column: 1)
        model.addRow()
        model.previewChanges()
        #expect(model.preview == ["UPDATE", "INSERT"])
        model.preview = nil
        table.refuseEdits = "duplicate key value"
        await model.commitChanges()
        #expect(model.editProblem == "duplicate key value")
        #expect(model.hasChanges)
        #expect(table.applied.isEmpty)
        model.previewChanges()
        #expect(model.preview == nil)
        #expect(model.editProblem == "duplicate key value")
    }

    @Test("A view's rows cannot be changed, and it says why")
    func readOnly() async {
        let model = TableGridModel(table: "totals", schema: nil, browser: FakeTable(total: 3), readOnlyReason: "A view.")
        await model.load()
        #expect(!model.isEditable)
        #expect(!model.canEdit(row: 0, column: 1))
        model.setText("x", row: 0, column: 1)
        #expect(model.editProblem == "A view.")
        model.editProblem = nil
        #expect(model.addRow() == nil)
        model.selectedRows = [0]
        model.deleteSelectedRows()
        model.duplicateSelectedRows()
        #expect(!model.hasChanges)
        #expect(model.editProblem == "A view.")
    }

    @Test("Paging, ordering, filtering and reloading wait while there are changes")
    func blocked() async {
        let (model, table) = await grid(1000)
        model.setText("a", row: 0, column: 1)
        let asked = table.requests.count
        await model.nextPage()
        #expect(model.editProblem == "Commit or discard the changes first.")
        model.editProblem = nil
        await model.cycleSort("id")
        await model.reload()
        model.toggleFilterBar()
        await model.applyAllFilters()
        #expect(table.requests.count == asked)
        #expect(model.offset == 0)
        #expect(model.sorts.isEmpty)
        #expect(model.editProblem == "Commit or discard the changes first.")
        model.discardChanges()
        await model.nextPage()
        #expect(model.offset == 300)
    }
}

@Suite("Data grid: copy rows as")
struct GridCopyTests {
    private let columns = ["id", "name", "note"]
    private let rows: [[GridValue?]] = [
        [.number("1"), .text("Ada, \"the\" first"), .null],
        [.number("2.50"), .text("line\nbreak | bar"), .json("{\"a\": [1, 2]}")],
        [nil, .bool(true), .text("")],
    ]

    @Test("Plain text: tabs between cells, one row a line, line breaks in a value become spaces")
    func plain() {
        #expect(GridCopy.text(.plainText, columns: columns, rows: rows) == "1\tAda, \"the\" first\tNULL\n2.50\tline break | bar\t{\"a\": [1, 2]}\nDEFAULT\tTRUE\t")
    }

    @Test("CSV: quotes around commas, quotes and line breaks; the header is optional")
    func csv() {
        let body = "1,\"Ada, \"\"the\"\" first\",NULL\n2.50,\"line\nbreak | bar\",\"{\"\"a\"\": [1, 2]}\"\nDEFAULT,TRUE,"
        #expect(GridCopy.text(.csv, columns: columns, rows: rows) == body)
        #expect(GridCopy.text(.csvWithHeader, columns: columns, rows: rows) == "id,name,note\n" + body)
    }

    @Test("JSON: numbers, booleans, null and JSON values keep their kind, and the result parses")
    func json() throws {
        let text = GridCopy.text(.json, columns: columns, rows: rows)
        let parsed = try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [[String: Any]])
        #expect(parsed.count == 3)
        #expect(parsed[0]["id"] as? Int == 1)
        #expect(parsed[0]["name"] as? String == "Ada, \"the\" first")
        #expect(parsed[0]["note"] is NSNull)
        #expect(parsed[1]["id"] as? Double == 2.5)
        #expect(parsed[1]["name"] as? String == "line\nbreak | bar")
        #expect((parsed[1]["note"] as? [String: [Int]])?["a"] == [1, 2])
        #expect(parsed[2]["name"] as? Bool == true)
        #expect(GridCopy.text(.json, columns: columns, rows: []) == "[]")
        // A number JSON cannot hold as written goes in as text.
        #expect(GridCopy.text(.json, columns: ["n"], rows: [[.number("NaN")], [.number("007")]]).contains("\"NaN\""))
    }

    @Test("Markdown table: a header, a rule, bars in values escaped")
    func markdown() {
        #expect(GridCopy.text(.markdown, columns: columns, rows: Array(rows.prefix(2))) == """
        | id | name | note |
        | --- | --- | --- |
        | 1 | Ada, "the" first | NULL |
        | 2.50 | line break \\| bar | {"a": [1, 2]} |
        """)
    }

    @Test("HTML: a table with the special characters escaped")
    func html() {
        let text = GridCopy.text(.html, columns: ["a<b"], rows: [[.text("x & y > \"z\"")]])
        #expect(text.contains("<th>a&lt;b</th>"))
        #expect(text.contains("<td>x &amp; y &gt; &quot;z&quot;</td>"))
        #expect(text.hasPrefix("<table>") && text.hasSuffix("</table>"))
    }
}

@MainActor
@Suite("Data grid: copy and columns in the model")
struct TableGridCopyTests {
    private func grid() async -> (TableGridModel, FakeTable) {
        let table = FakeTable(total: 5)
        let model = TableGridModel(table: "orders", schema: nil, browser: table)
        await model.load()
        return (model, table)
    }

    @Test("Copy Rows As takes the selected rows and the visible columns")
    func copyAs() async throws {
        let (model, _) = await grid()
        #expect(try model.copyText(as: .csv) == nil)
        model.selectedRows = [0, 1]
        model.hideColumn("note")
        #expect(try model.copyText(as: .csvWithHeader) == "id,label\n1,row 1\n2,row 2")
        #expect(try model.copyText(as: .plainText) == "1\trow 1\n2\trow 2")
        // INSERT statements come from the core, one a row.
        #expect(try model.copyText(as: .insert) == "INSERT;\nINSERT;")
    }

    @Test("Copy All Column Values lists the column of every row on the page")
    func columnValues() async {
        let (model, _) = await grid()
        #expect(model.columnValuesText("note") == "\nNULL\n\nNULL\n")
        #expect(model.columnValuesText("nope") == nil)
    }

    @Test("Columns can be ticked off and on; the last one stays; jumping to a hidden column shows it")
    func columnTools() async {
        let (model, _) = await grid()
        model.setColumn("label", visible: false)
        model.setColumn("note", visible: false)
        model.setColumn("id", visible: false)
        #expect(model.visibleColumns.map(\.column.name) == ["id"])
        model.setColumn("label", visible: true)
        #expect(model.visibleColumns.map(\.column.name) == ["id", "label"])
        let before = model.columnRequestRevision
        model.showsColumnJump = true
        model.jump(to: "note")
        #expect(!model.hiddenColumns.contains("note"))
        #expect(model.columnRequest == .jump("note"))
        #expect(!model.showsColumnJump)
        model.fitColumnsToContent()
        model.resetColumnPositions()
        #expect(model.columnRequest == .resetPositions)
        #expect(model.columnRequestRevision == before + 3)
        model.jump(to: "nope")
        #expect(model.columnRequestRevision == before + 3)
    }

    @Test("A grid can start with one condition already applied")
    func preset() async {
        let table = FakeTable(total: 5)
        let model = TableGridModel(table: "orders", schema: nil, browser: table)
        model.presetFilter(column: "id", value: .number("3"))
        await model.load()
        #expect(table.filters.last == [GridFilter(.compare(column: "id", .equal, values: ["3"]))])
        #expect(model.showsFilterBar)
        #expect(model.filterLines.count == 1)
        #expect(model.isApplied(model.filterLines[0]))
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
        #expect(GridValue(Value.float(value: .infinity)) == .number("Infinity"))
        #expect(GridValue(Value.float(value: -.infinity)) == .number("-Infinity"))
        #expect(GridValue(Value.float(value: .nan)) == .number("NaN"))
        #expect(GridValue(Value.uuid(value: "a0ee")) == .text("a0ee"))
        #expect(GridValue(Value.dateTime(value: "2026-12-22 13:45:30")) == .moment("2026-12-22 13:45:30"))
        #expect(GridValue(Value.json(value: "[]")) == .json("[]"))
        #expect(GridValue(Value.array(values: [.int(value: 1), .null, .text(value: "a b")])) == .text("{1,NULL,\"a b\"}"))
        // As PostgreSQL writes an array: quotes where an item could be misread.
        let words: [Value] = [.text(value: "one"), .text(value: "two words"), .text(value: "with \"quote\""), .text(value: ""), .text(value: "null"), .text(value: "a\\b")]
        #expect(GridValue(Value.array(values: words)) == .text(#"{one,"two words","with \"quote\"","","null","a\\b"}"#))
        #expect(GridValue(Value.array(values: [.array(values: [.int(value: 1)]), .array(values: [])])) == .text("{{1},{}}"))
    }
}

@MainActor
@Suite("Data grid: tabs")
struct WorkspaceGridTests {
    private struct Backend: WorkspaceBackend {
        let table: FakeTable?
        func serverVersion() async throws -> String { "Fake 1.0" }
        var sections: [SidebarSection] = []
        func loadItems() async throws -> [SidebarSection] { sections }
        func disconnect() async {}
        var browser: TableBrowsing? { table }
    }

    private struct Connector: WorkspaceConnector {
        var rows = true
        var sections: [SidebarSection] = []
        var reference: GridReference?
        func open(_ connection: SavedConnection) async throws -> WorkspaceBackend {
            let table = rows ? FakeTable(total: 3) : nil
            table?.labelReference = reference
            return Backend(table: table, sections: sections)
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

    @Test("A foreign key cell opens the referenced table in a new tab, filtered to the row")
    func followForeignKey() async throws {
        let items = [orders, SidebarItem(name: "labels", kind: .table, group: "Tables", schema: "public")]
        let connector = Connector(sections: [SidebarSection(title: "Tables", items: items)], reference: GridReference(table: "labels", schema: nil, column: "code"))
        let model = WorkspaceModel(connection: SavedConnection(driver: .postgres), connector: connector)
        await model.connect()
        model.openItem(orders)
        let grid = try #require(model.currentGrid)
        await grid.load()
        #expect(grid.reference(row: 0, column: 1) == GridReference(table: "labels", schema: nil, column: "code"))
        #expect(grid.reference(row: 0, column: 0) == nil)
        grid.follow(row: 0, column: 1)
        #expect(model.tabs.count == 2)
        let opened = try #require(model.currentGrid)
        #expect(opened.table == "labels")
        #expect(opened.schema == "public")
        #expect(opened.appliedFilters == [GridFilter(.compare(column: "code", .equal, values: ["row 1"]))])
        #expect(opened.showsFilterBar)
        #expect(model.followProblem == nil)
    }

    @Test("A foreign key to a table that is not listed says so")
    func followMissingTable() async throws {
        let connector = Connector(sections: [SidebarSection(title: "Tables", items: [orders])], reference: GridReference(table: "gone", schema: nil, column: "id"))
        let model = WorkspaceModel(connection: SavedConnection(driver: .postgres), connector: connector)
        await model.connect()
        model.openItem(orders)
        let grid = try #require(model.currentGrid)
        await grid.load()
        grid.follow(row: 0, column: 1)
        #expect(model.tabs.count == 1)
        #expect(model.followProblem == "The table \"gone\" is not in the list of this database.")
    }

    @Test("A tab with changes that are not committed asks before it closes")
    func closeWithChanges() async throws {
        let model = WorkspaceModel(connection: SavedConnection(driver: .postgres), connector: Connector())
        await model.connect()
        model.openItem(orders)
        let grid = try #require(model.currentGrid)
        let id = try #require(model.selectedTabID)
        await grid.load()
        grid.setText("x", row: 0, column: 1)
        #expect(model.selectedTab?.hasPendingChanges == true)
        model.closeTab(id)
        #expect(model.tabs.count == 1)
        #expect(model.closeToConfirm == id)
        // A click on another item opens a new tab and leaves the changed one alone.
        model.openItem(customers)
        #expect(model.tabs.count == 2)
        model.closeTab(id, discardingChanges: true)
        #expect(model.tabs.count == 1)
        #expect(model.closeToConfirm == nil)
    }

    @Test("An engine without table rows opens no grid")
    func noRows() async {
        let model = WorkspaceModel(connection: SavedConnection(driver: .postgres), connector: Connector(rows: false))
        await model.connect()
        model.openItem(orders)
        #expect(model.currentGrid == nil)
    }
}

@MainActor
@Suite("Add a file to a cell")
struct GridFileTests {
    private func file(_ data: Data, _ name: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("tg-\(UUID().uuidString)-\(name)")
        try data.write(to: url)
        return url
    }

    @Test("Text goes into a text cell, a file that is not text is refused there, a missing file says so")
    func text() async throws {
        let model = TableGridModel(table: "t", schema: nil, browser: FakeTable(total: 3))
        await model.reload()
        #expect(model.canSetFile(row: 0, column: 1) && !model.holdsBytes(column: 1))
        model.setFile(try file(Data("from a file".utf8), "a.txt"), row: 0, column: 1)
        #expect(model.displayValue(row: 0, column: 1) == .text("from a file") && model.isChanged(row: 0, column: 1))
        model.setFile(try file(Data([0xFF, 0xFE, 0x00, 0x80]), "b.bin"), row: 1, column: 1)
        #expect(model.editProblem?.contains("is not text (UTF-8)") == true && !model.isChanged(row: 1, column: 1))
        model.setFile(URL(fileURLWithPath: "/nonexistent/tg-none.bin"), row: 1, column: 1)
        #expect(model.editProblem == "\"tg-none.bin\" could not be read.")
    }
}

@MainActor
@Suite("Jump bar and word selection")
struct JumpTests {
    @Test("A number is a row of the page or of the table; text finds columns, prefix first")
    func targets() async {
        let model = TableGridModel(table: "t", schema: nil, browser: FakeTable(total: 1000), limit: 100)
        await model.reload()
        model.openJumpBar()
        #expect(model.showsJumpBar && model.jumpTargets == [.column("id"), .column("label"), .column("note")])
        model.jumpText = "L"
        #expect(model.jumpTargets == [.column("label")])
        model.jumpText = "e"
        #expect(model.jumpTargets == [.column("label"), .column("note")])
        model.moveJumpChoice(by: 1)
        #expect(model.jumpChoice == 1)
        model.moveJumpChoice(by: 1)
        #expect(model.jumpChoice == 0)
        model.moveJumpChoice(by: -1)
        #expect(model.jumpChoice == 1)
        model.jumpText = "zz"
        #expect(model.jumpTargets.isEmpty && model.jumpChoice == 0)
        await model.acceptJump()
        #expect(model.showsJumpBar)
        // On the first page a row of the page is the same row of the table: one suggestion.
        model.jumpText = "7"
        #expect(model.jumpTargets.prefix(2) == [.pageRow(7), .value(row: 6, column: "id", text: "7")])
        model.jumpText = "250"
        #expect(model.jumpTargets == [.tableRow(250)])
        await model.acceptJump()
        #expect(!model.showsJumpBar && model.offset == 200 && model.selectedRows == IndexSet(integer: 49))
        #expect(model.columnRequest == .row(49))
        model.openJumpBar()
        model.jumpText = "7"
        #expect(model.jumpTargets.prefix(2) == [.pageRow(7), .tableRow(7)])
        await model.jump(to: .pageRow(7))
        #expect(model.offset == 200 && model.selectedRows == IndexSet(integer: 6))
        model.jumpText = "5000"
        #expect(model.jumpTargets.isEmpty)
        #expect(TableGridModel.JumpTarget.tableRow(3).title == "Row 3 of the table")
    }

    @Test("Select all Words finds whole words only")
    func words() {
        func found(_ word: String, _ text: String) -> [Int] { EditorTextView.occurrences(of: word, in: text).map(\.location) }
        #expect(found("id", "select id, idx, user_id, id from t where id=1") == [7, 25, 41])
        #expect(found("ID", "id ID") == [3])
        #expect(found("a", "a") == [0] && found("", "abc").isEmpty && found("x", "abc").isEmpty)
        #expect(found("é", "é e é") == [0, 4])
    }
}

/// A table of a SQL database: it can say which queries a filter runs, so "Any column" is offered.
private final class SQLTable: TableBrowsing, PageQueryPreviewing, @unchecked Sendable {
    private(set) var filters: [[GridFilter]] = []
    private(set) var sorts: [[GridSort]] = []

    func fetchPage(table: String, schema: String?, filters: [GridFilter], sorts: [GridSort], limit: Int, offset: Int) async throws -> GridPage {
        self.filters.append(filters)
        self.sorts.append(sorts)
        return GridPage(
            columns: ["id", "zeta", "Alpha"].map { GridColumn(name: $0, typeName: "text") },
            rows: [[.number("1"), .text("z"), .text("a")]]
        )
    }
    func columnInfo(table: String, schema: String?) async throws -> [GridColumnInfo] {
        ["id", "zeta", "Alpha"].map { GridColumnInfo(name: $0, isPrimaryKey: $0 == "zeta", isNullable: true) }
    }
    func countRows(table: String, schema: String?, filters: [GridFilter]) async throws -> Int { 1 }
    func previewEdits(table: String, schema: String?, edits: GridEditSet) throws -> [String] { [] }
    func applyEdits(table: String, schema: String?, edits: GridEditSet) async throws {}
    func previewPage(table: String, schema: String?, filters: [GridFilter], sorts: [GridSort], limit: Int, offset: Int) throws -> [String] { [] }
}

@MainActor
@Suite("Filter settings and Any column")
struct FilterSettingsTests {
    private func settings() -> FilterSettings {
        let name = "tg-filter-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: testSuite(name))!
        defaults.removePersistentDomain(forName: testSuite(name))
        return FilterSettings(defaults: defaults)
    }

    private func grid(_ table: SQLTable, _ settings: FilterSettings, place: String? = nil) async -> TableGridModel {
        let model = TableGridModel(table: "t", schema: nil, browser: table)
        model.filterSettings = settings
        model.filterPlace = place
        await model.load()
        return model
    }

    @Test("Out of the box: position order, the primary key with =, the bar as it was left, primary key ascending")
    func defaults() async {
        let table = SQLTable()
        let model = await grid(table, settings())
        #expect(model.filterColumnNames == ["id", "zeta", "Alpha"])
        #expect(!model.showsFilterBar)
        #expect(table.sorts.last == [GridSort(column: "zeta", descending: false)])
        model.toggleFilterBar()
        #expect(model.filterLines.count == 1 && model.filterLines[0].column == "zeta" && model.filterLines[0].op == .equal)
    }

    @Test("Each setting changes what it names")
    func choices() async {
        let table = SQLTable()
        let chosen = settings()
        chosen.columnSort = .byName
        chosen.defaultColumn = .anyColumn
        chosen.defaultOperator = .contains
        chosen.barState = .alwaysShow
        chosen.tableSort = .descending
        let model = await grid(table, chosen)
        #expect(model.filterColumnNames == ["Alpha", "id", "zeta"])
        #expect(model.showsFilterBar && model.filterLines.count == 1)
        #expect(model.filterLines[0].isAnyColumn && model.filterLines[0].op == .contains)
        #expect(table.sorts.last == [GridSort(column: "zeta", descending: true)])

        // A new table sort is read at once.
        await model.setFilterSetting { $0.tableSort = .none }
        #expect(table.sorts.last == [])
        // The user's own order is not replaced by the setting.
        await model.cycleSort("id")
        let reads = table.sorts.count
        await model.setFilterSetting { $0.tableSort = .ascending }
        #expect(table.sorts.count == reads)

        chosen.defaultColumn = .rawSQL
        chosen.barState = .alwaysHide
        let raw = await grid(SQLTable(), chosen)
        #expect(!raw.showsFilterBar)
        raw.toggleFilterBar()
        // A Raw SQL line has no operator to preset.
        #expect(raw.filterLines[0].column == nil && raw.filterLines[0].op == .equal)
    }

    @Test("Remember the last state: per table, and only for a table that has a place")
    func remembered() async {
        let kept = settings()
        let first = await grid(SQLTable(), kept, place: "c/db/orders")
        first.toggleFilterBar()
        #expect(await grid(SQLTable(), kept, place: "c/db/orders").showsFilterBar)
        #expect(!(await grid(SQLTable(), kept, place: "c/db/customers").showsFilterBar))
        #expect(!(await grid(SQLTable(), kept).showsFilterBar))
        first.toggleFilterBar()
        #expect(!(await grid(SQLTable(), kept, place: "c/db/orders").showsFilterBar))
        // Only the newest tables are kept.
        for index in 0...FilterSettings.rememberedTables { kept.rememberBar(shown: true, place: "t\(index)") }
        #expect(!kept.barWasShown(place: "t0") && kept.barWasShown(place: "t1"))
    }

    @Test("An Any column line looks in every column of the table")
    func anyColumn() async throws {
        let table = SQLTable()
        let model = await grid(table, settings())
        #expect(model.offersAnyColumn)
        model.toggleFilterBar()
        model.filterLines[0].column = TableGridModel.FilterLine.anyColumn
        model.filterLines[0].op = .contains
        model.filterLines[0].value = "a"
        await model.applyAllFilters()
        #expect(table.filters.last == [GridFilter(.anyColumn(columns: ["id", "zeta", "Alpha"], .contains, values: ["a"]))])
        #expect(model.appliedConditionTexts == ["Any column Contains a"])
        model.filterLines[0].op = .between
        await model.applyAllFilters()
        #expect(model.filterProblem == "BETWEEN on any column needs two values.")
        // The core takes it as one condition over the columns.
        let core = Filter(GridFilter(.anyColumn(columns: ["a", "b"], .notContains, values: ["x"])))
        #expect(core.anyOf == ["a", "b"] && core.operator == .notContains && core.column.isEmpty)
        // Where no SQL condition can be written, the choice is not offered and a first line never starts with it.
        let other = settings()
        other.defaultColumn = .anyColumn
        let plain = TableGridModel(table: "t", schema: nil, browser: FakeTable(total: 3))
        plain.filterSettings = other
        await plain.load()
        plain.toggleFilterBar()
        #expect(!plain.offersAnyColumn && plain.filterLines[0].column == "id")
    }
}
