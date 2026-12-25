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

    @Test("An icon moves within the strip, and comes in from another window at the place it is dropped")
    func dragging() {
        let (a, b, c, d) = (workspace("a"), workspace("b"), workspace("c"), workspace("d"))
        let window = WindowWorkspaces(a)
        window.add(b)
        window.add(c)
        for (index, model) in window.all.enumerated() { window.centres[model.stripID] = CGFloat(100 + index * 50) }
        var names: [String] { window.all.map(\.connection.name) }
        // Between b (150) and c (200), without a itself.
        #expect(window.index(at: 170, leaving: a) == 1)
        window.move(a, to: window.index(at: 170, leaving: a))
        #expect(names == ["b", "a", "c"])
        window.move(a, to: 99)
        #expect(names == ["b", "c", "a"])
        window.move(a, to: 0)
        #expect(names == ["a", "b", "c"])
        #expect(window.current === c)
        window.move(d, to: 0)
        #expect(names == ["a", "b", "c"])

        #expect(window.index(at: 20, leaving: nil) == 0)
        #expect(window.index(at: 160, leaving: nil) == 2)
        #expect(window.index(at: 900, leaving: nil) == 3)
        window.add(d, at: 2)
        #expect(names == ["a", "b", "d", "c"])
        #expect(window.current === d)
        window.add(a, at: 3)
        #expect(names == ["a", "b", "d", "c"])
        #expect(window.current === a)
    }

    @Test("A window that is pulled out comes up with its icon under the pointer, and stays on the screen")
    func pulledOut() {
        let screen = CGRect(x: 0, y: 0, width: 2000, height: 1000)
        let (size, grab) = (CGSize(width: 1000, height: 600), CGSize(width: 32, height: 80))
        let free = StripDrag.frame(size: size, grab: grab, at: CGPoint(x: 500, y: 800), in: screen)
        #expect(free == CGRect(x: 468, y: 280, width: 1000, height: 600))
        let corner = StripDrag.frame(size: size, grab: grab, at: CGPoint(x: 1990, y: 5), in: screen)
        #expect(corner == CGRect(x: 1000, y: 0, width: 1000, height: 600))
        let top = StripDrag.frame(size: size, grab: grab, at: CGPoint(x: 5, y: 995), in: screen)
        #expect(top == CGRect(x: 0, y: 400, width: 1000, height: 600))
        // Larger than the screen: the title bar is the part that shows.
        let large = StripDrag.frame(size: CGSize(width: 2400, height: 1200), grab: grab, at: CGPoint(x: 900, y: 300), in: screen)
        #expect(large.minX == 0 && large.maxY == 1000)
        // From a window in the lower right corner it comes up a step to the left and above, not exactly over it.
        #expect(StripDrag.beside(corner, corner, in: screen) == corner.offsetBy(dx: -28, dy: 28))
        #expect(StripDrag.beside(top, top, in: screen) == top.offsetBy(dx: 28, dy: -28))
        #expect(StripDrag.beside(top, free, in: screen) == free)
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
        // The strip's + button opens in its own window.
        let inside = ConnectionPickerModel(store: store, opens: .thisWindow) { connection, place in
            asked.append("\(connection.name) \(place)")
            return nil
        }
        await inside.open()
        #expect(asked.last == "Alpha thisWindow")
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
