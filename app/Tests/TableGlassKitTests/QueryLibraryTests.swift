import Foundation
import Testing
@testable import TableGlassKit

@MainActor
@Suite("History and saved queries")
struct QueryLibraryTests {
    private func folder() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("tableglass-library-\(UUID().uuidString)", isDirectory: true)
    }

    @Test("History is newest first, is kept in a file per connection, and can be searched and cleared")
    func history() {
        let base = folder()
        defer { try? FileManager.default.removeItem(at: base) }
        let connection = UUID()
        let library = QueryLibrary(folder: base, connectionID: connection)
        library.record("select 1", at: Date(timeIntervalSince1970: 100))
        library.record("  update t set a = 1  ", at: Date(timeIntervalSince1970: 200))
        library.record("   ")
        #expect(library.history.map(\.sql) == ["update t set a = 1", "select 1"])
        #expect(library.history(matching: "SELECT").map(\.sql) == ["select 1"])

        let again = QueryLibrary(folder: base, connectionID: connection)
        #expect(again.history == library.history)
        // Another connection has its own history.
        #expect(QueryLibrary(folder: base, connectionID: UUID()).history.isEmpty)

        again.deleteHistory(again.history[0].id)
        #expect(again.history.map(\.sql) == ["select 1"])
        again.clearHistory()
        #expect(QueryLibrary(folder: base, connectionID: connection).history.isEmpty)
    }

    @Test("Saved queries are .sql files: save, list by name, rename, delete; bad and taken names are refused")
    func saved() throws {
        let base = folder()
        defer { try? FileManager.default.removeItem(at: base) }
        let library = QueryLibrary(folder: base, connectionID: UUID())
        let b = try library.save(name: "big orders", text: "select * from orders where total > 100")
        try library.save(name: "Active customers.sql", text: "select 1")
        #expect(library.saved.map(\.name) == ["Active customers", "big orders"])
        #expect(try QueryLibrary.text(of: b.url) == "select * from orders where total > 100")
        #expect(library.saved(matching: "ORD").map(\.name) == ["big orders"])

        #expect(throws: ConnectionFailure("There is already a saved query named \"big orders\".")) { try library.save(name: "big orders", text: "") }
        #expect(throws: ConnectionFailure("Give the query a name.")) { try library.save(name: "  ", text: "") }
        #expect(throws: ConnectionFailure.self) { try library.save(name: "a/b", text: "") }

        let renamed = try library.rename(b, to: "Big orders 2")
        #expect(library.saved.map(\.name) == ["Active customers", "Big orders 2"])
        #expect(throws: ConnectionFailure.self) { try library.rename(renamed, to: "Active customers") }
        try library.delete(renamed)
        #expect(library.saved.map(\.name) == ["Active customers"])
        // Every connection sees the same saved queries.
        #expect(QueryLibrary(folder: base, connectionID: UUID()).saved.map(\.name) == ["Active customers"])
    }

    @Test("An editor with a file knows its unsaved changes; saving writes the file")
    func editorFile() throws {
        let base = folder()
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let file = base.appendingPathComponent("report.sql")
        try Data("select 1".utf8).write(to: file)
        let editor = QueryTabModel(runner: nil)
        var told = 0
        editor.onFileStateChanged = { told += 1 }
        editor.attach(file, text: "select 1")
        #expect(editor.text == "select 1")
        #expect(!editor.hasUnsavedChanges)
        editor.text = "select 2"
        #expect(editor.hasUnsavedChanges)
        editor.text = "select 22"
        #expect(told == 2)
        try editor.save()
        #expect(!editor.hasUnsavedChanges)
        #expect(try QueryLibrary.text(of: file) == "select 22")
        let copy = base.appendingPathComponent("copy.sql")
        try editor.save(to: copy)
        #expect(editor.fileURL == copy)
        #expect(try QueryLibrary.text(of: copy) == "select 22")
    }

    @Test("Insert puts text at the caret, in place of the selection")
    func insert() {
        let editor = QueryTabModel(runner: nil)
        editor.text = "select  from t"
        editor.selection = NSRange(location: 7, length: 0)
        editor.insert("a, b")
        #expect(editor.text == "select a, b from t")
        #expect(editor.selection == NSRange(location: 11, length: 0))
        editor.selection = NSRange(location: 7, length: 4)
        editor.insert("*")
        #expect(editor.text == "select * from t")
    }

    @Test("The workspace: files open in editor tabs, statements are recorded, a tab with unsaved changes asks before closing")
    func workspace() throws {
        let base = folder()
        defer { try? FileManager.default.removeItem(at: base) }
        let model = WorkspaceModel(connection: SavedConnection(driver: .sqlite))
        let library = QueryLibrary(folder: base, connectionID: model.connection.id)
        model.library = library
        let saved = try library.save(name: "report", text: "select 1")

        model.newTab(.query)
        model.open(saved)
        // The empty editor was reused.
        #expect(model.tabs.count == 1)
        #expect(model.selectedTab?.title == "report.sql")
        #expect(model.currentQuery?.text == "select 1")
        model.open(saved)
        #expect(model.tabs.count == 1)

        model.currentQuery?.onStatement?("select 1", "1 row")
        #expect(library.history.map(\.sql) == ["select 1"])

        model.currentQuery?.text = "select 2"
        #expect(model.selectedTab?.hasPendingChanges == true)
        let tab = try #require(model.selectedTabID)
        model.closeTab(tab)
        #expect(model.closeToConfirm == tab)
        model.closeToConfirm = nil
        #expect(model.saveCurrentQuery())
        #expect(model.selectedTab?.hasPendingChanges == false)
        #expect(try QueryLibrary.text(of: saved.url) == "select 2")

        model.askName(.rename(saved))
        #expect(model.namePromptText == "report")
        model.namePromptText = "weekly report"
        model.finishNamePrompt()
        #expect(library.saved.map(\.name) == ["weekly report"])
        #expect(model.selectedTab?.title == "weekly report.sql")

        model.insertIntoEditor(" -- x")
        #expect(model.currentQuery?.text.contains("-- x") == true)
        model.openQuery(text: "select 3")
        #expect(model.tabs.count == 2)
        #expect(model.saveCurrentQuery() == false)
        model.askName(.addCurrent)
        model.namePromptText = "weekly report"
        model.finishNamePrompt()
        #expect(model.libraryProblem == "There is already a saved query named \"weekly report\".")
        model.openFile(base.appendingPathComponent("missing.sql"))
        #expect(model.libraryProblem?.hasPrefix("missing.sql could not be read") == true)
    }
}
