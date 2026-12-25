import Foundation
import Testing
@testable import TableGlassKit

@Suite("Charts of a result")
struct ChartTests {
    private func table(_ columns: [(String, String)], _ rows: [[GridValue]]) -> ChartTable {
        ChartTable(columns: columns.map { GridColumn(name: $0.0, typeName: $0.1) }, rows: rows)
    }

    private var sales: ChartTable {
        table([("id", "int4"), ("day", "date"), ("shop", "text"), ("total", "numeric"), ("cost", "numeric")], [
            [.number("1"), .moment("2026-03-02"), .text("B"), .number("20"), .number("5")],
            [.number("2"), .moment("2026-03-01"), .text("A"), .number("10.5"), .null],
            [.number("3"), .moment("2026-03-03"), .text("B"), .number("30"), .number("7")],
        ])
    }

    private func spec(_ kind: ChartSpec.Kind, _ x: String, _ ys: String...) -> ChartSpec {
        var spec = ChartSpec()
        (spec.kind, spec.x, spec.ys) = (kind, x, ys)
        return spec
    }

    @Test("The first chart suits the columns: a date makes a line, and keys are not drawn")
    func suggested() {
        let first = ChartSpec.suggested(for: sales)
        #expect(first.kind == .line && first.x == "day" && first.ys == ["total"])
        let second = ChartSpec.suggested(for: table([("n", "int8"), ("status", "text")], [[.number("4"), .text("paid")]]))
        #expect(second.kind == .bar && second.x == "status" && second.ys == ["n"])
        #expect(ChartSpec.suggested(for: table([("a", "text")], [[.text("x")]])).ys.isEmpty)
    }

    @Test("A comment of the query gives the chart, and the copied comment gives it back")
    func comment() throws {
        let found = try #require(ChartSpec.find(in: "-- Chart: line, x: day, y: total, cost, rotation: 45, labels: 7, grid: off, min: -2.5\nSELECT 1"))
        #expect(found.kind == .line && found.x == "day" && found.ys == ["total", "cost"])
        #expect(found.rotation == 45 && found.labelCount == 7 && !found.showsGrid && found.minimum == -2.5)
        #expect(ChartSpec.find(in: found.comment) == found)
        #expect(ChartSpec.find(in: "/* chart: pie, x: a, y: b, percent: off */ SELECT 1")?.ys == ["b"])
        #expect(ChartSpec.find(in: "/* chart: pie, x: a, y: b, percent: off */\nSELECT 1")?.showsPercent == false)
        #expect(ChartSpec.find(in: "-- a chart of sales\nSELECT 'chart: bar'") == nil)
    }

    @Test("Lines run from left to right; empty values leave a gap")
    func line() {
        let data = ChartData.make(spec(.line, "day", "total", "cost"), sales)
        #expect(data.axis == .dates && data.series == ["total", "cost"] && data.problem == nil)
        #expect(data.points.filter { $0.series == "total" }.map(\.value) == [10.5, 20, 30])
        #expect(data.points.filter { $0.series == "cost" }.map(\.value) == [5, 7])
        // One place alone has no scale.
        #expect(ChartData.make(spec(.line, "day", "total"), ChartTable(columns: [GridColumn(name: "day", typeName: "date"), GridColumn(name: "total", typeName: "int4")], rows: [[.moment("2026-03-02"), .number("1")]])).axis == .words)
    }

    @Test("Bars add up rows with the same name and say so")
    func bars() {
        let data = ChartData.make(spec(.bar, "shop", "total"), sales)
        #expect(data.points.map(\.label) == ["B", "A"] && data.points.map(\.value) == [50, 10.5])
        #expect(data.note == "Rows with the same shop are added up.")
        #expect(ChartData.make(spec(.bar, "id", "total"), sales).note == nil)
    }

    @Test("A pie shows the largest slices and folds the rest into Other")
    func pie() {
        let many = table([("name", "text"), ("n", "int4")], (1...8).map { [.text("s\($0)"), .number("\($0)")] })
        let data = ChartData.make(spec(.pie, "name", "n"), many)
        #expect(data.series == ["s8", "s7", "s6", "s5", "Other (4)"] && data.points.last?.value == 10)
        let negative = table([("name", "text"), ("n", "int4")], [[.text("a"), .number("-1")], [.text("b"), .number("2")]])
        #expect(ChartData.make(spec(.pie, "name", "n"), negative).problem?.contains("negative") == true)
    }

    @Test("What cannot be drawn is said")
    func problems() {
        #expect(ChartData.make(spec(.bar, "shop", "shop"), sales).problem == "\"shop\" holds no numbers, so it cannot be drawn.")
        #expect(ChartData.make(spec(.bar, "gone", "total"), sales).problem == "The result has no column \"gone\".")
        #expect(ChartData.make(spec(.bar, "shop"), sales).problem?.contains("Y axis") == true)
        #expect(ChartData.make(spec(.bar, "shop", "total"), table([("shop", "text"), ("total", "int4")], [])).problem?.contains("no rows") == true)
    }

    @Test("Labels along the bottom are spread evenly")
    func labels() {
        let data = ChartData.make(spec(.bar, "name", "n"), table([("name", "text"), ("n", "int4")], (0..<30).map { [.text("p\($0)"), .number("\($0 + 1)")] }))
        #expect(data.shownLabels(10, room: 5) == stride(from: 0, to: 30, by: 3).map { "p\($0)" })
        #expect(data.shownLabels(0, room: 100).count == 30)
    }

    @Test("At most five columns are drawn, a picture can be made, and Reset goes back")
    @MainActor func model() throws {
        let wide = table((0..<7).map { ("c\($0)", "int4") }, [Array(repeating: .number("1"), count: 7), Array(repeating: .number("2"), count: 7)])
        let chart = ResultChart(table: wide, spec: spec(.bar, "c0", "c1"))
        for index in 2..<7 { chart.toggle("c\(index)") }
        #expect(chart.spec.ys == ["c1", "c2", "c3", "c4", "c5"] && chart.message != nil)
        chart.minimumText = "x"
        #expect(chart.spec.minimum == nil)
        chart.minimumText = "3"
        #expect(chart.spec.minimum == 3 && chart.minimumText == "3")
        chart.reset()
        #expect(chart.spec.ys == ["c1"] && chart.spec.minimum == nil && chart.message == nil)
        let picture = try #require(ResultChart.picture(chart.spec, chart.data, style: AppStyle.all[0], size: CGSize(width: 400, height: 300)))
        #expect(picture.prefix(4) == Data([0x89, 0x50, 0x4E, 0x47]))
    }
}
