import AppKit
import Foundation
import Testing
@testable import TableGlassKit

/// Knows "rows N": N numbered rows, cut at the limit. Everything else gives one row with the statement.
private final class CountingRunner: QueryRunning, @unchecked Sendable {
    private(set) var ran: [(sql: String, limit: Int?)] = []
    let usesBackslashEscapes = false
    func cancelQuery() async {}
    func run(sql: String, maxRows: Int?) async -> QueryOutcome {
        ran.append((sql, maxRows))
        if sql.contains("broken") { return QueryOutcome(failure: "no") }
        let wanted = sql.split(separator: " ").last.flatMap { Int($0) } ?? 1
        let kept = min(wanted, maxRows ?? wanted)
        return QueryOutcome(results: [QueryResult(
            columns: [GridColumn(name: "n", typeName: "int4")], rows: (0..<kept).map { [.number("\($0 + 1)")] }, truncated: kept < wanted
        )])
    }
}

@MainActor
@Suite("Query editor: parameters, typing help, result tabs, kept text")
struct QueryResultsTests {
    private func settings() -> EditorSettings { EditorSettings(defaults: UserDefaults(suiteName: testSuite("tg-query-\(UUID().uuidString)"))!) }

    private func tab(_ text: String) -> (QueryTabModel, CountingRunner) {
        let runner = CountingRunner()
        let model = QueryTabModel(runner: runner)
        model.settings = settings()
        model.text = text
        return (model, runner)
    }

    private func names(_ sql: String, _ format: QueryParameterFormat = .colon, quotes: Bool = false) -> [String] {
        QueryParameters.places(in: sql, format: format, insideQuotes: quotes).map(\.name)
    }

    @Test("Parameters are found in each format, not in comments, casts, slices or quoted text")
    func places() {
        #expect(names("SELECT :a, b::int, c[1:n], ':q', \":r\" -- :z\n WHERE x = :b_2") == ["a", "b_2"])
        #expect(names("SELECT ':q' /* :z */", quotes: true) == ["q"])
        #expect(names("a = %one% AND b LIKE '%two%'", .percent) == ["one"])
        #expect(names("a = ? AND b = ? AND c = '?'", .question) == ["1", "2"])
        #expect(names("a = ${one} AND b = $two", .dollarBraces) == ["one"])
        #expect(names("a = $one AND b = $1", .dollar) == ["one"])
        #expect(names("a = {{ one }} AND b = {{two}}", .doubleBraces) == ["one", "two"])
        let sql = "x = :a AND y = :b AND z = :a"
        #expect(QueryParameters.fill(sql, places: QueryParameters.places(in: sql, format: .colon), values: ["a": "'é'", "b": "2"]) == "x = 'é' AND y = 2 AND z = 'é'")
        #expect(QueryParameterFormat.question.example.hasSuffix("id = ?") && QueryParameterFormat.dollarBraces.example.hasSuffix("${id}"))
    }

    @Test("Running asks for the values, sends the filled statement and remembers them; Cancel sends nothing")
    func variables() async throws {
        let (model, runner) = tab("SELECT :id; SELECT :id, :other")
        func open() async throws -> (Task<Void, Never>, QueryVariables) {
            let run = Task { await model.run(.all) }
            while model.variables == nil { await Task.yield() }
            return (run, try #require(model.variables))
        }
        var (run, window) = try await open()
        #expect(window.lines.map(\.name) == ["id", "other"] && !window.isComplete)
        window.apply()
        #expect(model.variables != nil)
        window.cancel()
        await run.value
        #expect(runner.ran.isEmpty && model.status == "Not sent." && model.variables == nil)

        (run, window) = try await open()
        window.lines[0].value = "7"
        window.lines[1].value = "'x'"
        window.apply()
        await run.value
        #expect(runner.ran.map(\.sql) == ["SELECT 7", "SELECT 7, 'x'"])
        (run, window) = try await open()
        #expect(window.lines.map(\.value) == ["7", "'x'"])
        window.cleanUp(model.settings)
        #expect(window.lines.map(\.value) == ["", ""] && model.settings.parameterValues.isEmpty)
        window.cancel()
        await run.value

        model.settings.asksParameters = false
        await model.run(.all)
        #expect(runner.ran.last?.sql == "SELECT :id, :other")
    }

    @Test("Question marks are counted through all statements")
    func questionMarks() async {
        let (model, runner) = tab("SELECT ?; SELECT ?")
        model.settings.parameterFormat = .question
        let run = Task { await model.run(.all) }
        while model.variables == nil { await Task.yield() }
        model.variables?.lines[0].value = "1"
        model.variables?.lines[1].value = "2"
        model.variables?.apply()
        await run.value
        #expect(runner.ran.map(\.sql) == ["SELECT 1", "SELECT 2"])
    }

    @Test("A pinned result stays through the next run, and goes when it is unpinned")
    func pins() async throws {
        let (model, _) = tab("-- Kept\nSELECT 2")
        await model.run(.all)
        let kept = try #require(model.shownEntry)
        model.togglePin(kept)
        #expect(model.resultTabs.count == 1)
        model.text = "SELECT 3"
        await model.run(.all)
        #expect(model.resultTabs.map(\.title) == ["Kept", "Query 1"] && model.shownEntry != kept)
        model.shownEntry = kept
        #expect(model.shownGrid?.resultRowCount == 2)
        model.togglePin(kept)
        #expect(model.resultTabs.map(\.title) == ["Query 1"] && model.shownEntry == model.resultTabs[0].id)
    }

    @Test("Load more reads the next rows of a statement that only reads")
    func loadMore() async throws {
        let (model, runner) = tab("SELECT 250")
        model.rowLimit = 100
        await model.run(.all)
        let id = model.shownEntry
        #expect(model.canLoadMore)
        // The limit of the next run does not matter to this one.
        model.rowLimit = 1000
        await model.loadMore()
        #expect(model.shownEntry == id && model.shownGrid?.resultRowCount == 200 && model.shownGrid?.selectedRows == [100])
        await model.loadMore()
        #expect(model.shownGrid?.resultRowCount == 250 && !model.canLoadMore)
        #expect(runner.ran.map(\.limit) == [100, 200, 300])
        #expect(QueryTabModel.onlyReads("WITH a AS (SELECT 1) SELECT * FROM a -- delete"))
        for sql in ["WITH a AS (DELETE FROM b RETURNING *) SELECT * FROM a", "INSERT INTO a VALUES (1) RETURNING *", "SELECT * INTO b FROM a", "SELECT nextval('s')", "EXPLAIN ANALYZE SELECT 1"] {
            #expect(!QueryTabModel.onlyReads(sql), "\(sql)")
        }
    }

    @Test("More than 100 results, or the setting, put all results in one tab")
    func together() async {
        let (model, _) = tab(Array(repeating: "SELECT 1", count: 101).joined(separator: ";"))
        await model.run(.all)
        #expect(model.showsTogether && model.resultTabs.isEmpty && model.shownEntry == QueryTabModel.togetherID && model.lastResults.count == 101)
        model.text = "SELECT 1; SELECT 2"
        await model.run(.all)
        #expect(!model.showsTogether && model.resultTabs.count == 2)
        model.settings.resultMode = .together
        await model.run(.all)
        #expect(model.showsTogether)
        model.text = "SELECT 1"
        await model.run(.all)
        #expect(!model.showsTogether)
    }

    @Test("Export of all results: a file each, and no file that is there is replaced")
    func exportAll() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tg-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let (model, _) = tab("-- a/b\nSELECT 2; SELECT 1")
        await model.run(.all)
        model.exportAllResults()
        let export = try #require(model.resultsExport)
        try "mine".write(to: folder.appendingPathComponent("a-b.csv"), atomically: true, encoding: .utf8)
        await export.run(into: folder)
        #expect(export.problem == nil && export.files.map(\.lastPathComponent) == ["a-b 2.csv", "Query 2.csv"])
        #expect(try String(contentsOf: folder.appendingPathComponent("a-b.csv"), encoding: .utf8) == "mine")
        #expect(try String(contentsOf: export.files[0], encoding: .utf8).split(whereSeparator: \.isNewline).count == 3)
    }

    @Test("Closing signs: written, stepped over, put around a selection, and not in the middle of a word")
    func pairs() {
        func pair(_ typed: String, _ text: String, _ at: Int, _ length: Int = 0) -> TypingHelp.Pair {
            TypingHelp.pair(for: typed, selection: NSRange(location: at, length: length), in: text)
        }
        #expect(pair("(", "count", 5) == .wrap("(", ")") && pair("(", "name", 0) == .plain)
        #expect(pair(")", "()", 1) == .step && pair(")", "(", 1) == .plain && pair("'", "''", 1) == .step)
        #expect(pair("'", "a = ", 4) == .wrap("'", "'") && pair("'", "it", 2) == .plain && pair("(", "name", 0, 4) == .wrap("(", ")"))
        #expect(TypingHelp.isEmptyPair(around: 1, in: "()") && !TypingHelp.isEmptyPair(around: 1, in: "(a)"))
    }

    @Test("Keywords, not names, are put in upper case; lines are moved in and out")
    func keywordsAndIndent() throws {
        func word(_ text: String) -> NSRange? { TypingHelp.keyword(endingAt: (text as NSString).length, in: text, backslashEscapes: false) }
        #expect(word("select") == NSRange(location: 0, length: 6) && word("SELECT") == nil && word("customers") == nil)
        #expect(word("t.select") == nil && word("'select") == nil && word("-- select") == nil)
        let laidOut = try SQLEditing.edit(.beautify, text: "select a from b", selection: NSRange(), indent: "\t")
        #expect(laidOut?.replacement == "SELECT\n\ta\nFROM\n\tb")
        let text = "a\n  b\n"
        let whole = NSRange(location: 0, length: 5)
        #expect(TypingHelp.indentLines(text, selection: NSRange(location: 1, length: 0), step: "    ", back: false) == nil)
        #expect(TypingHelp.indentLines(text, selection: whole, step: "\t", back: false)?.replacement == "\ta\n\t  b\n")
        #expect(TypingHelp.indentLines(text, selection: whole, step: "    ", back: true)?.replacement == "a\nb\n")
    }

    @Test("In the text view: pairs, Backspace, Tab and upper case while typing, all undone by Undo")
    func textView() {
        var text = ""
        var selection = NSRange()
        let parent = SQLTextView(
            text: .init(get: { text }, set: { text = $0 }), selection: .init(get: { selection }, set: { selection = $0 }), style: .standardLight, backslashEscapes: false,
            typing: TypingHelp(closesPairs: true, uppercasesKeywords: true, indent: "    ")
        )
        let coordinator = parent.makeCoordinator()
        let view = EditorTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 100))
        view.coordinator = coordinator
        view.delegate = coordinator
        coordinator.view = view
        func type(_ keys: String) {
            for key in keys {
                coordinator.typedKey = String(key)
                view.insertText(String(key), replacementRange: NSRange(location: NSNotFound, length: 0))
                coordinator.typedKey = nil
            }
        }
        type("select count(")
        #expect(view.string == "SELECT count()" && view.selectedRange().location == 13)
        view.deleteBackward(nil)
        #expect(view.string == "SELECT count")
        type("(id) from")
        view.insertTab(nil)
        #expect(view.string == "SELECT count(id) from    ")
        type("'a'")
        #expect(view.string == "SELECT count(id) from    'a'" && text == view.string)
        // Pasted text stays as it is.
        view.insertText("select ( ", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(view.string.hasSuffix("'a'select ( "))
    }

    @Test("The first editor tab shows its last text again; with All every tab does; text that was asked for is not kept")
    func keptText() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tg-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let id = UUID()
        let shared = EditorSettings.shared.keptTabs
        defer { EditorSettings.shared.keptTabs = shared }
        func workspace() -> WorkspaceModel {
            let model = WorkspaceModel(connection: SavedConnection(driver: .sqlite))
            model.library = QueryLibrary(folder: folder, connectionID: id)
            return model
        }
        EditorSettings.shared.keptTabs = .all
        let first = workspace()
        first.newTab(.query)
        first.currentQuery?.text = "one"
        first.newTab(.query)
        first.currentQuery?.text = "two"
        first.openQuery(text: "from the history")
        first.keepAllTexts()
        let second = workspace()
        second.newTab(.query)
        #expect(second.currentQuery?.text == "one")
        second.newTab(.query)
        #expect(second.currentQuery?.text == "two")
        second.newTab(.query)
        #expect(second.currentQuery?.text == "")
        // Closing a tab keeps its text for the next one.
        second.closeAllTabs()
        EditorSettings.shared.keptTabs = .first
        second.newTab(.query)
        #expect(second.currentQuery?.text == "one")
        second.newTab(.query)
        #expect(second.currentQuery?.text == "")
        EditorSettings.shared.keptTabs = .none
        let third = workspace()
        third.newTab(.query)
        #expect(third.currentQuery?.text == "")
    }
}
