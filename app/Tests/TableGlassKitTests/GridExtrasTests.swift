import AppKit
import Foundation
import Testing
@testable import TableGlassKit

/// Five rows with a number, a text, a boolean, an enum, JSON, bytes and a time.
private final class MixedTable: TableBrowsing, PageQueryPreviewing, @unchecked Sendable {
    private(set) var asked: [[GridFilter]] = []
    static let columns = [("id", "int4"), ("label", "text"), ("ok", "bool"), ("state", "mood"), ("doc", "jsonb"), ("pic", "bytea"), ("at", "timestamptz")]

    func columnInfo(table: String, schema: String?) async throws -> [GridColumnInfo] {
        Self.columns.map { GridColumnInfo(name: $0.0, isPrimaryKey: $0.0 == "id", isNullable: true, choices: $0.0 == "state" ? ["sad", "happy"] : []) }
    }
    func previewEdits(table: String, schema: String?, edits: GridEditSet) throws -> [String] { edits.edits.map { _ in "EDIT" } }
    func applyEdits(table: String, schema: String?, edits: GridEditSet) async throws {}
    func countRows(table: String, schema: String?, filters: [GridFilter]) async throws -> Int { 5 }
    func previewPage(table: String, schema: String?, filters: [GridFilter], sorts: [GridSort], limit: Int, offset: Int) throws -> [String] { ["\(filters.count) conditions"] }
    func fetchPage(table: String, schema: String?, filters: [GridFilter], sorts: [GridSort], limit: Int, offset: Int) async throws -> GridPage {
        asked.append(filters)
        return GridPage(
            columns: Self.columns.map { GridColumn(name: $0.0, typeName: $0.1) },
            rows: (1...5).map { id in
                [.number("\(id)"), .text(["Red fox", "red hen", "blue", "a.b", "axb"][id - 1]), .bool(true), .text("sad"),
                 .json(#"{"a":1}"#), .binary(Data([0x89, 0x50, 0x4E, 0x47])), .null]
            }
        )
    }
}

@MainActor
@Suite("Grid extras: undo, row detail, search and replace, OR, column layout")
struct GridExtrasTests {
    private func grid() async -> (TableGridModel, MixedTable) {
        let table = MixedTable()
        let model = TableGridModel(table: "t", schema: nil, browser: table)
        await model.load()
        return (model, table)
    }

    private func field(_ model: TableGridModel, _ name: String) -> TableGridModel.DetailField {
        model.detailFields.first { $0.column.name == name }!
    }

    @Test("Undo and redo go through the changes one by one; a new change ends redo")
    func undo() async {
        let (model, _) = await grid()
        #expect(!model.canUndo)
        model.setText("one", row: 0, column: 1)
        model.setText("two", row: 1, column: 1)
        model.addRow()
        model.selectedRows = [2]
        model.deleteSelectedRows()
        model.undo()
        #expect(model.deletedRows.isEmpty && model.insertedRows.count == 1)
        model.undo()
        model.undo()
        #expect(model.insertedRows.isEmpty && model.changedCells.count == 1)
        model.redo()
        #expect(model.displayValue(row: 1, column: 1) == .text("two"))
        model.undo()
        model.undo()
        #expect(!model.hasChanges && !model.canUndo && model.canRedo)
        model.setText("new", row: 4, column: 1)
        #expect(!model.canRedo)
        model.discardChanges()
        #expect(!model.canUndo && !model.canRedo)
    }

    @Test("Pasting into many cells is one step to undo")
    func undoPaste() async {
        let (model, _) = await grid()
        model.selectedRows = [0, 1, 2]
        model.focusedColumn = 1
        model.pasteToSelectedCells("x")
        #expect(model.changedCells.count == 3)
        model.undo()
        #expect(!model.hasChanges && !model.canUndo)
    }

    @Test("The sidebar changes every selected row; typing is one step; differing values are not shown as one")
    func detail() async {
        let (model, _) = await grid()
        #expect(model.detailFields.isEmpty)
        model.selectedRows = [0, 1]
        #expect(field(model, "label").isMixed && field(model, "label").value == nil && !field(model, "ok").isMixed)
        #expect(model.detailText(field(model, "label")) == "")
        // What a field sends when it only gets the keyboard changes nothing.
        model.setDetail("", field: field(model, "label"))
        #expect(!model.hasChanges)
        for text in ["g", "gr", "gre"] { model.setDetail(text, field: field(model, "label")) }
        #expect(model.changedCells.keys.sorted() == [0, 1] && field(model, "label").value == .text("gre"))
        model.setDetail(value: .null, column: 0)
        #expect(field(model, "id").value == .null)
        model.undo()
        model.undo()
        #expect(!model.hasChanges && !model.canUndo)
    }

    @Test("Choices, NOW() and JSON of the sidebar")
    func detailKinds() async {
        let (model, _) = await grid()
        model.selectedRows = [0]
        #expect(model.valueChoices(column: 3) == [.text("sad"), .text("happy")])
        #expect(model.valueChoices(column: 2) == [.bool(true), .bool(false)] && model.valueChoices(column: 1) == nil)
        let zone = TimeZone(secondsFromGMT: 7200)!
        #expect(model.now(column: 6, at: Date(timeIntervalSince1970: 0), zone: zone) == .moment("1970-01-01 02:00:00+02:00"))
        #expect(model.now(column: 1) == nil)
        model.reformatDetail(field(model, "doc"), pretty: true)
        #expect(model.detailText(field(model, "doc")) == "{\n  \"a\": 1\n}")
        model.reformatDetail(field(model, "doc"), pretty: false)
        #expect(!model.hasChanges)
        #expect(BinaryKind.name(Data([0x89, 0x50, 0x4E, 0x47])) == "PNG image" && BinaryKind.name(Data([1])) == "Binary data" && BinaryKind.size(Data([1])) == "1 byte")
    }

    @Test("The sidebar's search finds a field by its letters, and by its value after >")
    func detailSearch() async {
        let (model, _) = await grid()
        model.selectedRows = [0]
        let search = DetailSearch()
        search.search.text = "st"
        #expect(search.matches(in: model.detailFields) == [3])
        search.search.text = "lbl"
        #expect(search.matches(in: model.detailFields) == [1])
        search.search.text = "> fox"
        #expect(search.matches(in: model.detailFields) == [1])
        search.step(by: -1, count: 3)
        #expect(search.current == 2)
    }

    @Test("Search: case, whole word, regular expression, prefix and suffix")
    func textSearch() {
        func hit(_ text: String, _ value: String, _ change: (inout TextSearch) -> Void = { _ in }) -> Bool {
            var search = TextSearch(text: text)
            change(&search)
            return search.matcher()?.matches(value) ?? false
        }
        #expect(hit("red", "Red fox") && !hit("red", "Red fox") { $0.matchesCase = true })
        #expect(hit("re", "are") && !hit("re", "are") { $0.wholeWord = true })
        #expect(!hit("a.b", "axb") && hit("a.b", "axb") { $0.isRegex = true })
        #expect(hit("re", "red") { $0.mode = .prefix } && !hit("ed", "red") { $0.mode = .prefix } && hit("ed", "red") { $0.mode = .suffix })
        #expect(hit("x", "red") { $0.mode = .notContains })
        #expect(!hit("(", "(") { $0.isRegex = true })
        var broken = TextSearch(text: "(")
        broken.isRegex = true
        #expect(broken.problem != nil)
    }

    @Test("Replace one by one, all at once with groups, and undo in one step")
    func replace() async {
        let (model, _) = await grid()
        let find = model.find
        find.open()
        find.column = "label"
        find.search.text = "red"
        #expect(find.status == "1 of 2")
        find.replacement = "$1!"
        find.replaceCurrent()
        // Without a regular expression $1 is only text.
        #expect(model.displayValue(row: 0, column: 1) == .text("$1! fox") && find.status == "1 of 1")
        model.discardChanges()
        find.search.isRegex = true
        find.search.text = "(r)ed"
        find.replacement = "$1ID"
        #expect(find.replaceAll() == 2)
        #expect(model.displayValue(row: 0, column: 1) == .text("RID fox") && model.displayValue(row: 1, column: 1) == .text("rID hen"))
        model.undo()
        #expect(!model.hasChanges)
        find.close()
        #expect(find.matches.isEmpty)
    }

    @Test("Apply All joins with OR, and the filter keys work on the line with the keyboard")
    func orFilter() async {
        let (model, table) = await grid()
        model.startFilter(on: "label")
        model.filterLines[0].value = "a"
        model.keyboardLineID = model.filterLines[0].id
        #expect(await model.filterKey(.clone))
        #expect(model.filterLines.count == 2)
        #expect(await model.filterKey(.applyAny))
        #expect(table.asked.last?.map(\.orPrevious) == [false, true])
        #expect(await model.filterKey(.applyAll))
        #expect(table.asked.last?.map(\.orPrevious) == [false, false])
        await model.filterKey(.toggle)
        #expect(!model.filterLines[0].isOn)
        model.filterLines[0].isOn = true
        model.showFilterQueries()
        #expect(model.filterQueries.contains("-- This line\n1 conditions") && model.filterQueries.contains("2 conditions"))
        await model.filterKey(.next)
        #expect(model.focusedLineID == model.filterLines[1].id)
        await model.filterKey(.remove)
        #expect(model.filterLines.count == 1)
        model.keyboardLineID = nil
        #expect(await !model.filterKey(.clone))
        #expect(try! MongoText.filter([GridFilter(.compare(column: "a", .equal, values: ["1"])), GridFilter(.compare(column: "b", .equal, values: ["2"]), orPrevious: true)], kinds: [:])?.contains("$or") == true)
    }

    @Test("Column order and widths are remembered per table; new columns come last")
    func layout() {
        let name = "tg-layout-\(UUID().uuidString)"
        let store = ColumnLayouts(defaults: UserDefaults(suiteName: testSuite(name))!)
        let model = TableGridModel(table: "t", schema: nil, browser: MixedTable())
        model.layouts = store
        model.filterPlace = "here/t"
        model.columnLayout.order = ["b", "a"]
        model.columnLayout.widths["a"] = 90
        let again = TableGridModel(table: "t", schema: nil, browser: MixedTable())
        again.layouts = store
        again.filterPlace = "here/t"
        #expect(again.columnLayout.widths == ["a": 90])
        #expect(again.columnLayout.sorted(["a", "new", "b"]) { $0 } == ["b", "a", "new"])
        #expect(store.layout(for: "elsewhere") == ColumnLayout())
        UserDefaults().removePersistentDomain(forName: testSuite(name))
    }

    @Test("Dragged widths, moved columns and Expand come back in a new grid of the same table")
    func layoutInTheTable() async {
        let name = "tg-layout-\(UUID().uuidString)"
        let store = ColumnLayouts(defaults: UserDefaults(suiteName: testSuite(name))!)
        func open() async -> (TableGridModel, NSTableView, TableGridView.Coordinator) {
            let model = TableGridModel(table: "t", schema: nil, browser: MixedTable())
            model.layouts = store
            model.filterPlace = "here/t"
            await model.load()
            let table = NSTableView()
            let coordinator = TableGridView(
                model: model, style: .standardLight, revision: 0, editRevision: 0, columnRequestRevision: 0, sorts: [], run: { _ in }, copy: { _ in }
            ).makeCoordinator()
            coordinator.table = table
            table.delegate = coordinator
            coordinator.rebuildColumns()
            return (model, table, coordinator)
        }
        let (first, table, keeper) = await open()
        // Putting the columns in place is not the user's doing.
        #expect(first.columnLayout == ColumnLayout())
        // The table holds its delegate weakly.
        withExtendedLifetime(keeper) {
            table.tableColumns[1].width = 222
            #expect(first.columnLayout.widths == ["label": 222])
            table.moveColumn(0, toColumn: 2)
            #expect(first.columnLayout.order.prefix(3) == ["label", "ok", "id"])
        }
        let (again, second, coordinator) = await open()
        #expect(second.tableColumns.map(\.title).prefix(3) == ["label", "ok", "id"])
        #expect(second.tableColumns[0].width == 222)
        again.resetColumnPositions()
        coordinator.perform(.resetPositions)
        coordinator.perform(.fitToContent)
        let fitted = second.tableColumns.map(\.width)
        #expect(fitted[1] != 222)
        let (_, third, _) = await open()
        #expect(third.tableColumns.map(\.title).prefix(3) == ["id", "label", "ok"] && third.tableColumns.map(\.width) == fitted)
        UserDefaults().removePersistentDomain(forName: testSuite(name))
    }

    @Test("A result tab is named by the comment before its statement")
    func titles() {
        #expect(QueryTabModel.resultTitle("-- Orders of May\nSELECT 1", position: 2) == "Orders of May")
        #expect(QueryTabModel.resultTitle("SELECT 1 -- no", position: 2) == "Query 2")
        #expect(QueryTabModel.resultTitle("--\nSELECT 1", position: 1) == "Query 1")
    }
}
