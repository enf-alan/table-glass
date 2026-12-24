import AppKit
import Foundation
import Testing
@testable import TableGlassKit

/// Six rows of four columns: a number, two texts and a time.
private final class SmallTable: TableBrowsing, @unchecked Sendable {
    func columnInfo(table: String, schema: String?) async throws -> [GridColumnInfo] {
        ["id", "a", "b", "at"].map { GridColumnInfo(name: $0, isPrimaryKey: $0 == "id", isNullable: true) }
    }
    func previewEdits(table: String, schema: String?, edits: GridEditSet) throws -> [String] { [] }
    func applyEdits(table: String, schema: String?, edits: GridEditSet) async throws {}
    func countRows(table: String, schema: String?, filters: [GridFilter]) async throws -> Int { 6 }
    func fetchPage(table: String, schema: String?, filters: [GridFilter], sorts: [GridSort], limit: Int, offset: Int) async throws -> GridPage {
        GridPage(
            columns: [GridColumn(name: "id", typeName: "int4"), GridColumn(name: "a", typeName: "text"), GridColumn(name: "b", typeName: "text"), GridColumn(name: "at", typeName: "timestamptz")],
            rows: (1...6).map { [.number("\($0)"), .text("a\($0)"), .text($0 == 3 ? "Hello World" : "b\($0)"), .moment("2026-01-0\($0) 10:20:30.5+01")] }
        )
    }
}

@MainActor
@Suite("Grid cells: blocks, jump to a value, dates, hex, geometry")
struct GridCellsTests {
    private func grid() async -> TableGridModel {
        let model = TableGridModel(table: "t", schema: nil, browser: SmallTable())
        await model.load()
        return model
    }

    @Test("A block is copied as rows and columns, from whichever corner it was dragged")
    func copyBlock() async throws {
        let model = await grid()
        model.selectBlock(from: (3, 2), to: (1, 1))
        #expect(model.selectedRows == IndexSet(1...3) && model.selectedColumns == [1, 2])
        #expect(model.blockSize?.rows == 3 && model.blockSize?.columns == 2)
        #expect(try model.selectedCellsText() == "a2\tb2\na3\tHello World\na4\tb4")
        // Another current cell ends the block.
        model.focusedColumn = 1
        #expect(model.selectedColumns == [1] && model.blockEnd == nil)
    }

    @Test("The block follows the columns as they stand on the screen, and a hidden end column ends it")
    func movedColumns() async throws {
        let model = await grid()
        model.columnLayout.order = ["b", "id", "a", "at"]
        model.selectBlock(from: (0, 2), to: (0, 0))
        #expect(model.selectedColumns == [2, 0])
        #expect(try model.selectedCellsText() == "b1\t1")
        model.pasteToSelectedCells("x\t9\ty")
        #expect(model.displayValue(row: 0, column: 2) == .text("x"))
        #expect(model.displayValue(row: 0, column: 0) == .number("9"))
        #expect(model.displayValue(row: 0, column: 1) == .text("y"))
        model.hideColumn("id")
        #expect(model.selectedColumns == [2])
    }

    @Test("One value alone fills the whole block, in one step to undo")
    func fillBlock() async {
        let model = await grid()
        model.selectBlock(from: (0, 1), to: (2, 2))
        model.pasteToSelectedCells("x")
        #expect(model.changedCells.count == 3 && model.changedCells.values.allSatisfy { $0.count == 2 })
        model.undo()
        #expect(!model.hasChanges)
    }

    @Test("The jump bar lists values of the page and makes the chosen one the current cell")
    func jumpToValue() async {
        let model = await grid()
        model.openJumpBar()
        model.jumpText = "world"
        #expect(model.jumpTargets == [.value(row: 2, column: "b", text: "Hello World")])
        model.jumpSearch.matchesCase = true
        #expect(model.jumpTargets.isEmpty)
        model.jumpSearch.matchesCase = false
        model.jumpSearch.mode = .loose
        model.jumpText = "hld"
        #expect(model.jumpTargets.count == 1)
        await model.acceptJump()
        #expect(!model.showsJumpBar && model.selectedRows == [2] && model.currentColumn == 2)
        model.openJumpBar()
        #expect(model.jumpText.isEmpty && model.jumpTargets.count == 4)
    }

    @Test("A date keeps its zone, and its fraction as long as the time stays")
    func dates() {
        var value = DateText("2026-01-31 10:20:30.123456+01", parts: .both)
        #expect(value.text == "2026-01-31 10:20:30.123456+01")
        value.date += 86400
        #expect(value.text == "2026-02-01 10:20:30.123456+01")
        value.date += 60
        #expect(value.text == "2026-02-01 10:21:30+01")
        #expect(DateText("2026-01-31T10:20:30Z", parts: .both).text == "2026-01-31T10:20:30Z")
        #expect(DateText("2026-01-31", parts: .date).text == "2026-01-31")
        #expect(DateText("10:20", parts: .time).text == "10:20")
        #expect(DateText("not a date", parts: .date).text.count == 10)
        #expect(DateText.parts(ofType: "timestamptz") == .both && DateText.parts(ofType: "DATETIME") == .both)
        #expect(DateText.parts(ofType: "date") == .date && DateText.parts(ofType: "text") == nil)
    }

    @Test("Hex text gives the bytes back, and says what is wrong with it")
    func hex() throws {
        let data = Data((0..<40).map { UInt8($0) })
        #expect(try HexText.data(HexText.text(data)) == data)
        #expect(try HexText.data("0xFF 0a") == Data([255, 10]))
        #expect(throws: ConnectionFailure.self) { try HexText.data("F") }
        #expect(throws: ConnectionFailure.self) { try HexText.data("GG") }
        #expect(try HexText.data("").isEmpty)
    }

    @Test("Geometry of PostGIS and MySQL is read as WKT; broken bytes are not")
    func geometry() throws {
        // SELECT 'SRID=4326;POINT(1 2)'::geometry
        let point = "0101000020E6100000000000000000F03F0000000000000040"
        #expect(Geometry(.text(point))?.wkt == "SRID=4326;POINT(1 2)")
        #expect(Geometry(.text(point))?.isOnEarth == true)
        let mysql = Data([0, 0, 0, 0]) + (try HexText.data("0101000000000000000000F03F0000000000000040"))
        #expect(Geometry(.binary(mysql))?.wkt == "POINT(1 2)")
        // LINESTRING(0 0,1 2) and a polygon with one ring
        let line = "01020000000200000000000000000000000000000000000000000000000000F03F0000000000000040"
        #expect(Geometry(.text(line))?.wkt == "LINESTRING(0 0,1 2)")
        #expect(Geometry(.text(String(line.dropLast(2)))) == nil)
        #expect(Geometry(.text("0102000000FFFFFFFF00000000000000000000000000000000")) == nil)
        #expect(Geometry(.text("hello")) == nil)
        #expect(Geometry.isGeometry(type: "geometry(Point,4326)") && !Geometry.isGeometry(type: "text"))
    }

    @Test("Quick Look: JSON as a table, geometry on a map")
    func quickLook() {
        let json = QuickLookModel(column: "c", typeName: "jsonb", rowNumber: 1, value: .json(#"[{"a":1,"b":null},{"a":2,"c":{"x":1}},5]"#), lockReason: nil) { _ in }
        #expect(json.tabs == [.raw, .tree, .table])
        #expect(json.jsonTable?.columns == ["a", "b", "c", "value"])
        #expect(json.jsonTable?.rows == [["1", "null", nil, nil], ["2", nil, #"{"x":1}"#, nil], [nil, nil, nil, "5"]])
        let map = QuickLookModel(column: "g", typeName: "geometry", rowNumber: 1, value: .text("0101000020E6100000000000000000F03F0000000000000040"), lockReason: nil) { _ in }
        #expect(map.tabs == [.map, .text] && map.text == "SRID=4326;POINT(1 2)" && map.isEditable)
    }
}

@Suite("Dates with a zone")
struct ZonedDateTests {
    @Test("Now in a column with a zone names the zone of this Mac; without one it does not")
    func zones() {
        let text = DateText("", parts: .both, zoned: true).text
        #expect(text.wholeMatch(of: /\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}[+-]\d{2}(:\d{2})?/) != nil)
        #expect(DateText("", parts: .both).zone.isEmpty)
        #expect(DateText.hasZone(type: "timestamptz") && !DateText.hasZone(type: "timestamp"))
    }
}
