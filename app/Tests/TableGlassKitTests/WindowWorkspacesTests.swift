import Foundation
import Testing
@testable import TableGlassKit

/// Answers its first page only after `stop`, and every later one at once.
private final class SlowBrowser: TableBrowsing, @unchecked Sendable {
    var reads = 0
    var stopped = false

    func columnInfo(table: String, schema: String?) async throws -> [GridColumnInfo] { [] }
    func previewEdits(table: String, schema: String?, edits: GridEditSet) throws -> [String] { [] }
    func applyEdits(table: String, schema: String?, edits: GridEditSet) async throws {}
    func countRows(table: String, schema: String?, filters: [GridFilter]) async throws -> Int { 1 }
    func fetchPage(table: String, schema: String?, filters: [GridFilter], sorts: [GridSort], limit: Int, offset: Int) async throws -> GridPage {
        reads += 1
        if reads == 1 {
            while !stopped { try await Task.sleep(for: .milliseconds(10)) }
            throw ConnectionFailure("cancelled")
        }
        return GridPage(columns: [GridColumn(name: "id", typeName: "int")], rows: [[.number("1")]])
    }
}

@MainActor
@Suite("The workspaces of a window")
struct WindowWorkspacesTests {
    private func workspace(_ name: String, _ database: String = "app") -> WorkspaceModel {
        var connection = SavedConnection(driver: .postgres)
        connection.name = name
        connection.database = database
        return WorkspaceModel(connection: connection)
    }

    @Test("A new workspace comes behind the one in front; closing one shows its neighbour, and the last one stays")
    func order() {
        let (a, b, c) = (workspace("a"), workspace("b"), workspace("c"))
        let window = WindowWorkspaces(a)
        window.add(b)
        window.select(a)
        window.add(c)
        #expect(window.all.map(\.connection.name) == ["a", "c", "b"])
        #expect(window.current === c)
        window.add(b)
        #expect(window.all.count == 3 && window.current === b)
        #expect(window.remove(b))
        #expect(window.current === c)
        #expect(window.remove(a))
        #expect(window.current === c)
        #expect(!window.remove(c))
        #expect(window.all.count == 1)
        window.select(a)
        #expect(window.current === c)
    }

    @Test("Changes are named with their workspace only when several have some")
    func unsaved() {
        let (a, b) = (workspace("a"), workspace("b", "logs"))
        #expect(WindowWorkspaces.unsaved(in: [a, b]).isEmpty)
        a.newTab(.query)
        a.tabs[0].hasPendingChanges = true
        #expect(WindowWorkspaces.unsaved(in: [a, b]) == [a.tabs[0].title])
        b.newTab(.query)
        b.tabs[0].hasPendingChanges = true
        #expect(WindowWorkspaces.unsaved(in: [a, b]) == ["a · app, \(a.tabs[0].title)", "b · logs, \(b.tabs[0].title)"])
    }

    @Test("The overview lists every window's workspaces, moves with the arrows and opens the picked one")
    func overview() {
        let (a, b, c) = (workspace("a"), workspace("b"), workspace("c"))
        let window = WindowWorkspaces(b)
        window.everywhere = { [a, b, c] }
        var shown: [String] = []
        window.show = { shown.append($0.connection.name) }
        window.openOverview()
        #expect(window.showsOverview && window.overviewPicked === b)
        window.moveOverviewPick(by: 1)
        window.moveOverviewPick(by: 5)
        #expect(window.overviewPicked === c)
        window.moveOverviewPick(by: -9)
        #expect(window.overviewPicked === a)
        window.openOverviewPick()
        #expect(shown == ["a"] && !window.showsOverview)
    }

    @Test("The connection sheet: search, keys, a failure that stays, a cancelled question, and where it opens")
    func picker() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("picker-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let store = ConnectionStore(fileURL: file)
        for name in ["Alpha", "Beta", "Gamma"] {
            var connection = SavedConnection(driver: .postgres)
            connection.name = name
            try store.save(connection)
        }
        var asked: [String] = []
        var answer: String? = "no route"
        let picker = ConnectionPickerModel(store: store) { connection, place in
            asked.append("\(connection.name) \(place)")
            return answer
        }
        var done = 0
        picker.onDone = { done += 1 }
        #expect(picker.canOpen)
        picker.moveSelection(by: 1)
        await picker.open()
        #expect(picker.problem == "no route" && done == 0)
        answer = ""
        await picker.open()
        #expect(picker.problem == nil && done == 0)
        picker.search = "gam"
        answer = nil
        await picker.open(in: .newWindow)
        #expect(asked == ["Beta here", "Beta here", "Gamma newWindow"])
        #expect(done == 1)
        picker.search = "zzz"
        #expect(!picker.canOpen)
    }

    @Test("A table that loads longer than the time-out asks, and Try Again reads it once more")
    func slowTable() async {
        let browser = SlowBrowser()
        let grid = TableGridModel(table: "big", schema: nil, browser: browser)
        grid.timeLimit = { 1 }
        grid.stop = { browser.stopped = true }
        let first = Task { await grid.load() }
        for _ in 0..<300 where grid.waitedSeconds == nil { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(grid.waitedSeconds == 1)
        await grid.tryAgain()
        await first.value
        #expect(browser.reads == 2 && grid.rows.count == 1)
        #expect(grid.error == nil && grid.waitedSeconds == nil && !grid.isLoading)
    }
}
