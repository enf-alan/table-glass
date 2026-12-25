import Foundation
import Testing
@testable import TableGlassKit

@MainActor
@Suite("Folders of saved queries, keywords, the age of the history, files changed elsewhere", .serialized)
struct QueryFolderTests {
    private let base = FileManager.default.temporaryDirectory.appendingPathComponent("tg-folders-\(UUID().uuidString)", isDirectory: true)

    private func library(_ id: UUID = UUID()) -> QueryLibrary {
        let library = QueryLibrary(folder: base, connectionID: id, settings: LibrarySettings(defaults: UserDefaults(suiteName: testSuite("tg-lib-\(UUID())"))!))
        library.trash = { url in
            let bin = base.appendingPathComponent("bin")
            try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: url, to: bin.appendingPathComponent(url.lastPathComponent))
        }
        return library
    }

    private func names(_ library: QueryLibrary, open: Set<String> = []) -> [String] {
        library.lines(matching: TextSearch(mode: .loose), open: open).map { line in
            String(repeating: " ", count: line.depth) + {
                switch line.kind {
                case .folder(let folder, _): folder.name + "/"
                case .query(let query): query.name
                }
            }()
        }
    }

    @Test("Folders in folders, a query moved with its keywords, renamed and deleted")
    func folders() throws {
        let library = library()
        let reports = try library.makeFolder(named: "Reports")
        let monthly = try library.makeFolder(named: "Monthly", in: reports.url)
        let query = try library.save(name: "sales", text: "select 1")
        try library.save(name: "sums", text: "select 2", in: monthly.url)
        #expect(names(library) == ["Reports/", "sales"])
        #expect(names(library, open: [reports.id, monthly.id]) == ["Reports/", " Monthly/", "  sums", "sales"])
        #expect(library.lines(matching: TextSearch(text: "sum", mode: .loose), open: []).count == 1)
        #expect(library.count(in: reports) == 1)
        library.setKeywords(QueryKeywords(words: "rev, income", suggests: true), of: query.url)
        let moved = try library.move(query.url, into: monthly.url)
        #expect(library.keywords(of: moved).list == ["rev", "income"])
        let renamed = try library.rename(reports, to: "Numbers")
        let inside = renamed.appendingPathComponent("Monthly/sales.sql")
        #expect(library.keywords(of: inside).suggests)
        #expect(library.snippets.map(\.word) == ["rev", "income"] && library.snippets[0].file.path == inside.path)
        #expect(throws: ConnectionFailure.self) { try library.move(renamed, into: renamed.appendingPathComponent("Monthly")) }
        #expect(throws: ConnectionFailure.self) { try library.makeFolder(named: "Numbers") }
        #expect(throws: ConnectionFailure.self) { try library.makeFolder(named: " ") }
        try library.delete(QueryFolder(url: renamed, isShared: false))
        #expect(library.saved.isEmpty)
        #expect(FileManager.default.fileExists(atPath: base.appendingPathComponent("bin/Numbers/Monthly/sums.sql").path))
    }

    @Test("A shared folder is listed, and taking it off the list keeps its files; a link in it is not followed")
    func shared() throws {
        let team = base.appendingPathComponent("elsewhere/team", isDirectory: true)
        try FileManager.default.createDirectory(at: team, withIntermediateDirectories: true)
        try Data("select 1".utf8).write(to: team.appendingPathComponent("ours.sql"))
        try FileManager.default.createSymbolicLink(at: team.appendingPathComponent("loop"), withDestinationURL: team)
        let id = UUID()
        let first = library(id)
        try first.addShared(team)
        #expect(throws: ConnectionFailure.self) { try first.addShared(team) }
        let again = library(id)
        #expect(names(again, open: [team.path]) == ["team/", " ours"])
        try again.delete(again.shared[0])
        #expect(again.saved.isEmpty && FileManager.default.fileExists(atPath: team.appendingPathComponent("ours.sql").path))
    }

    @Test("Sorted by name or by when the file was changed")
    func sorting() throws {
        let library = library()
        let a = try library.save(name: "a", text: "1")
        try library.save(name: "b", text: "2")
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 100)], ofItemAtPath: a.url.path)
        library.reloadSaved()
        #expect(names(library) == ["a", "b"])
        library.settings.querySort = .modified
        #expect(names(library) == ["b", "a"])
    }

    @Test("Imported SQL files get a free name")
    func importing() throws {
        let library = library()
        try library.save(name: "x", text: "select 1")
        let file = base.appendingPathComponent("x.sql")
        try Data("select 9".utf8).write(to: file)
        try library.importQueries([file])
        #expect(library.saved.map(\.name) == ["x", "x 2"])
    }

    @Test("The history of an earlier version is taken over; a cut-off last line is left out")
    func historyFile() throws {
        let id = UUID()
        let old = base.appendingPathComponent("history/\(id.uuidString).json")
        try FileManager.default.createDirectory(at: old.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode([HistoryEntry(time: Date(timeIntervalSince1970: 200), sql: "new"), HistoryEntry(time: Date(timeIntervalSince1970: 100), sql: "old")]).write(to: old)
        let library = library(id)
        #expect(library.history.map(\.sql) == ["new", "old"] && !FileManager.default.fileExists(atPath: old.path))
        library.record("newest\nline", at: Date(timeIntervalSince1970: 300))
        let file = try FileHandle(forWritingTo: library.historyFile)
        try file.seekToEnd()
        try file.write(contentsOf: Data("{\"id\":".utf8))
        try file.close()
        #expect(self.library(id).history.map(\.sql) == ["newest\nline", "new", "old"])
    }

    @Test("Older entries go to the Trash as a file that can be imported again; when that fails they stay")
    func age() throws {
        let library = library()
        library.record("old", at: Date(timeIntervalSince1970: 100))
        library.record("new")
        let limit = try #require(HistoryKeep.oneYear.limit())
        let works = library.trash
        library.trash = { _ in throw ConnectionFailure("no") }
        #expect(throws: ConnectionFailure.self) { try library.moveToTrash(olderThan: limit) }
        #expect(library.history.count == 2)
        library.trash = works
        #expect(try library.moveToTrash(olderThan: limit) == 1)
        #expect(library.history.map(\.sql) == ["new"])
        let bin = base.appendingPathComponent("bin")
        let file = try #require(FileManager.default.contentsOfDirectory(at: bin, includingPropertiesForKeys: nil).first)
        #expect(try library.importHistory(file) == 1)
        #expect(try library.importHistory(file) == 0)
        #expect(library.history.map(\.sql) == ["new", "old"])
        let sql = base.appendingPathComponent("two.sql")
        try Data("select 1; select 2;".utf8).write(to: sql)
        #expect(try library.importHistory(sql) == 2)
        #expect(library.history.prefix(2).map { $0.sql.contains("2") } == [true, false])
    }

    @Test("Choosing how long to keep asks first when entries would go")
    func keeping() throws {
        let model = WorkspaceModel(connection: SavedConnection(driver: .sqlite))
        let library = library()
        model.library = library
        library.record("old", at: Date(timeIntervalSince1970: 100))
        model.chooseKeep(.twoYears)
        #expect(library.settings.keep == .forever && model.keepToConfirm?.count == 1)
        model.finishPrune()
        #expect(library.settings.keep == .twoYears && library.history.isEmpty)
        model.askClearOlder(than: .oneYear)
        #expect(model.keepToConfirm == nil && model.libraryProblem != nil)
    }

    @Test("A file changed elsewhere is asked about and not written over; a removed one can be saved again")
    func files() throws {
        let model = WorkspaceModel(connection: SavedConnection(driver: .sqlite))
        let library = library()
        model.library = library
        let saved = try library.save(name: "q", text: "one")
        model.open(saved)
        let query = try #require(model.currentQuery)
        model.checkFile()
        #expect(model.fileQuestion == nil)
        query.text = "mine"
        try Data("theirs".utf8).write(to: saved.url)
        #expect(model.saveCurrentQuery())
        #expect(model.fileQuestion?.kind == .changed("theirs"))
        #expect(try String(contentsOf: saved.url, encoding: .utf8) == "theirs")
        model.answerFileQuestion(keepsMine: true)
        #expect(try String(contentsOf: saved.url, encoding: .utf8) == "mine")
        try Data("theirs".utf8).write(to: saved.url)
        model.checkFile()
        model.answerFileQuestion(keepsMine: false)
        #expect(query.text == "theirs" && !query.hasUnsavedChanges)
        try FileManager.default.removeItem(at: saved.url)
        model.checkFile()
        #expect(model.fileQuestion?.kind == .missing)
        model.answerFileQuestion(keepsMine: true)
        #expect(FileManager.default.fileExists(atPath: saved.url.path))
    }

    @Test("Files are saved by themselves only when that is on, and never over another program's change")
    func autoSaving() throws {
        let model = WorkspaceModel(connection: SavedConnection(driver: .sqlite))
        let library = library()
        model.library = library
        let saved = try library.save(name: "q", text: "one")
        func content() throws -> String { try String(contentsOf: saved.url, encoding: .utf8) }
        model.open(saved)
        let query = try #require(model.currentQuery)
        query.text = "two"
        model.closeCurrentTab()
        #expect(try content() == "one" && model.closeToConfirm != nil)
        model.closeToConfirm = nil
        library.settings.autoSaves = true
        try Data("theirs".utf8).write(to: saved.url)
        model.closeCurrentTab()
        #expect(try content() == "theirs" && model.closeToConfirm != nil)
        model.closeToConfirm = nil
        try Data("one".utf8).write(to: saved.url)
        model.closeCurrentTab()
        #expect(try content() == "two" && model.currentQuery == nil && model.showsAutoSaveNotice)
    }

    @Test("The query window renames, changes the text and keeps the keywords; a taken name stays open")
    func window() throws {
        let model = WorkspaceModel(connection: SavedConnection(driver: .sqlite))
        let library = library()
        model.library = library
        try library.save(name: "taken", text: "")
        let saved = try library.save(name: "q", text: "one")
        model.open(saved)
        model.edit(saved)
        let editor = try #require(model.queryEditor)
        editor.name = "taken"
        model.finishQueryEditor()
        #expect(editor.problem != nil && model.queryEditor != nil)
        editor.name = "better"
        editor.text = "two"
        editor.words = "bet"
        editor.suggests = true
        model.finishQueryEditor()
        #expect(model.queryEditor == nil && model.currentQuery?.text == "two" && model.currentQuery?.fileURL?.lastPathComponent == "better.sql")
        #expect(model.completionCatalog.snippets.map(\.word) == ["bet"])
    }

    @Test("Suggestions: a keyword offers its query; the schema is put before a table that is typed by its name")
    func suggesting() {
        var catalog = CompletionCatalog(tables: ["orders"])
        catalog.schemas = ["ops"]
        catalog.snippets = [QuerySnippet(word: "orev", name: "Revenue", file: URL(fileURLWithPath: "/x.sql"))]
        func items(_ text: String) -> [String] { SQLCompleter.suggestions(text: text, caret: text.count, catalog: catalog)?.items ?? [] }
        #expect(items("or").prefix(2) == ["orev (Revenue)", "orders"])
        catalog.prefix = "public"
        #expect(items("select * from o").suffix(2) == ["public.orders", "ops"])
        #expect(SQLCompleter.suggestions(text: "ore", caret: 3, catalog: catalog)?.snippets["orev (Revenue)"] != nil)
    }

    @Test("Recent files: newest first, each once, at most ten")
    func recent() {
        let recent = RecentFiles(folder: base)
        for number in 0..<12 { recent.add(URL(fileURLWithPath: "/tmp/\(number).sql")) }
        recent.add(URL(fileURLWithPath: "/tmp/5.sql"))
        #expect(recent.urls.count == 10 && recent.urls[0].lastPathComponent == "5.sql")
        #expect(RecentFiles(folder: base).urls == recent.urls)
        recent.clear()
        #expect(RecentFiles(folder: base).urls.isEmpty)
    }
}
