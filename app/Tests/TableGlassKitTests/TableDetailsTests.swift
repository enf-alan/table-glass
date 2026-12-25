import Foundation
import Testing
@testable import TableGlassKit

@Suite("Table details and the connection strip")
@MainActor
struct TableDetailsTests {
    private final class Source: TableDetailing, @unchecked Sendable {
        var answer: [TableDetail] = []
        var problem: String?
        func tableDetails(table: String, schema: String?) async throws -> [TableDetail] {
            if let problem { throw ConnectionFailure(problem) }
            return answer
        }
    }

    @Test("The details in words")
    func words() {
        #expect(TableDetail(key: "row_format", value: "Dynamic").label == "Row format")
        #expect(TableDetail(key: "engine", value: "InnoDB").label == "Engine")
        #expect(TableDetail(key: "rows", value: "~1204").text == "~1,204")
        #expect(TableDetail(key: "auto_increment", value: "90001").text == "90,001")
        #expect(TableDetail(key: "data_bytes", value: "0").text == Int64(0).formatted(.byteCount(style: .file)))
        #expect(TableDetail(key: "comment", value: "12").text == "12")
    }

    @Test("Read for the table in front; a problem is told; the counted rows replace the estimate")
    func loading() async {
        let source = Source(), model = TableDetailsModel()
        let staff = SidebarItem(name: "staff", kind: .table, group: "Tables"), stars = SidebarItem(name: "stars", kind: .table, group: "Tables")
        source.answer = [TableDetail(key: "kind", value: "Table"), TableDetail(key: "rows", value: "~170")]
        await model.load(staff, from: source)
        #expect(model.shown(countedRows: nil).last?.text == "~170" && model.shown(countedRows: 181).last?.text == "181")
        source.problem = "gone"
        await model.load(stars, from: source)
        #expect(model.item == stars && model.details.isEmpty && model.problem == "gone")
        source.problem = nil
        await model.load(stars, from: source)
        #expect(model.problem == nil && model.details.count == 2)
    }

    @Test("The strip stays folded after a restart")
    func strip() {
        let name = "tg-strip-\(UUID())", defaults = UserDefaults(suiteName: testSuite(name))!
        defer { defaults.removePersistentDomain(forName: testSuite(name)) }
        let settings = AppSettings(defaults: defaults)
        #expect(settings.showsStrip)
        settings.showsStrip = false
        #expect(!AppSettings(defaults: defaults).showsStrip)
        settings.restoreDefaults()
        #expect(settings.showsStrip)
    }
}
