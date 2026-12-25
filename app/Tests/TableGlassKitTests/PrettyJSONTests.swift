import Foundation
import Testing
@testable import TableGlassKit

@Suite("JSON in cells is shown beautified")
@MainActor
struct PrettyJSONTests {
    @Test("Objects and arrays in any text; not other text, and not what is empty")
    func found() {
        #expect(PrettyJSON.text(#" {"a":[1,2.50],"b":"https:\/\/x"} "#) == "{\n  \"a\": [\n    1,\n    2.50\n  ],\n  \"b\": \"https://x\"\n}")
        for text in ["", "{}", "[]", "12", "\"a\"", "{1,2}", "{\"a\":", "plain [text]"] { #expect(PrettyJSON.text(text) == nil) }
    }

    @Test("A field shows it beautified and stores it on one line; the text stays as it is typed")
    func typing() async {
        let settings = GridSettings.shared, before = settings.prettyJSON
        defer { settings.prettyJSON = before }
        settings.prettyJSON = true
        let model = TableGridModel(table: "t", schema: nil, browser: MixedTable())
        await model.load()
        model.selectedRows = [0]
        func label() -> TableGridModel.DetailField { model.detailFields.first { $0.column.name == "label" }! }
        // Typed into a plain field, a value that becomes JSON does not change under the caret.
        model.setDetail("{\"a\": 1, \"b\": 2}", field: label())
        #expect(model.prettyDetail(label()) == nil && model.detailText(label()) == "{\"a\": 1, \"b\": 2}")
        model.detailDraft = nil
        let pretty = "{\n  \"a\": 1,\n  \"b\": 2\n}"
        #expect(model.detailText(label()) == pretty && model.hasPrettyForm(label()))
        // Half a value is kept as it is typed, a whole one goes back on one line.
        let half = "{\n  \"a\": ,\n  \"b\": 2\n}", whole = "{\n  \"a\": 7,\n  \"b\": 2\n}"
        model.setDetail(half, field: label())
        #expect(label().value == .text(half) && model.detailText(label()) == half)
        model.setDetail(whole, field: label())
        #expect(label().value == .text("{\"a\":7,\"b\":2}") && model.detailText(label()) == whole)
        // Back at the old text the old value is back, spaces and all.
        model.setDetail(pretty, field: label())
        #expect(label().value == .text("{\"a\": 1, \"b\": 2}"))
        settings.prettyJSON = false
        model.detailDraft = nil
        #expect(model.detailText(label()) == "{\"a\": 1, \"b\": 2}" && model.hasPrettyForm(label()))
    }
}
