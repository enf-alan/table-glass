import Foundation
import Testing
@testable import TableGlassKit

@Suite("SQL editor: finding statements")
struct SQLScannerTests {
    private func parts(_ sql: String, mysql: Bool = false) -> [String] {
        SQLScanner.statements(in: sql, backslashEscapes: mysql).map { (sql as NSString).substring(with: $0) }
    }

    @Test("Statements end at semicolons; the last one needs none; empty ones are dropped")
    func plain() {
        #expect(parts("select 1; select 2 ;\n\n select 3") == ["select 1", "select 2", "select 3"])
        #expect(parts(" ;; \n ") == [])
        #expect(parts("select 1") == ["select 1"])
    }

    @Test("A semicolon inside a string, a quoted name or a comment does not end a statement")
    func quoted() {
        #expect(parts("select 'a;b', \"c;d\" from t; select `e;f`") == ["select 'a;b', \"c;d\" from t", "select `e;f`"])
        #expect(parts("select 'it''s; fine'; select 2") == ["select 'it''s; fine'", "select 2"])
        #expect(parts("select 1 -- not; here\n, 2; /* nor; here */ select 3") == ["select 1 -- not; here\n, 2", "/* nor; here */ select 3"])
    }

    @Test("Comments alone are not a statement")
    func onlyComments() {
        #expect(parts("-- note\n/* more */") == [])
        #expect(parts("select 1; -- done") == ["select 1"])
    }

    @Test("PostgreSQL dollar quotes keep a function body in one statement")
    func dollarQuotes() {
        let body = "create function f() returns int as $body$ begin return 1; end; $body$ language plpgsql"
        #expect(parts(body + "; select f()") == [body, "select f()"])
        #expect(parts("select $$a;b$$; select $1") == ["select $$a;b$$", "select $1"])
    }

    @Test("MySQL reads a backslash before a quote as part of the string, and # as a comment")
    func mysql() {
        #expect(parts("select 'a\\'; b'; select 2", mysql: true) == ["select 'a\\'; b'", "select 2"])
        #expect(parts("select 1 # one; two\n; select 2", mysql: true) == ["select 1 # one; two", "select 2"])
        // Elsewhere the backslash is an ordinary character.
        #expect(parts("select 'a\\'; select 2") == ["select 'a\\'", "select 2"])
    }

    @Test("The statement at the caret: the one the caret is in, or just behind")
    func atCaret() {
        let sql = "select 1;\nselect 2;\n\nselect 3"
        func at(_ caret: Int) -> String? {
            SQLScanner.statement(at: caret, in: sql).map { (sql as NSString).substring(with: $0) }
        }
        #expect(at(0) == "select 1")
        #expect(at(8) == "select 1")
        // Right after the semicolon, still on its line.
        #expect(at(9) == "select 1")
        #expect(at(10) == "select 2")
        #expect(at(20) == "select 3")
        #expect(at(sql.utf16.count) == "select 3")
        #expect(SQLScanner.statement(at: 0, in: "  ") == nil)
        // Behind the last statement's semicolon, on a later line: the last statement.
        #expect(SQLScanner.statement(at: 12, in: "select 1;\n\n\n").map { ("select 1;\n\n\n" as NSString).substring(with: $0) } == "select 1")
    }

    @Test("Tokens say what to colour")
    func tokens() {
        let kinds = SQLScanner.tokens(in: "select 'x', 12.5, \"n\" -- c").map(\.kind)
        #expect(kinds == [.word, .string, .number, .quotedName, .comment])
    }
}

private final class FakeRunner: QueryRunning, @unchecked Sendable {
    var ran: [(sql: String, maxRows: Int?)] = []
    var cancels = 0
    var usesBackslashEscapes = false
    /// Called while a statement "runs", to cancel in the middle.
    var during: (@Sendable () async -> Void)?

    func run(sql: String, maxRows: Int?) async -> QueryOutcome {
        ran.append((sql, maxRows))
        await during?()
        if sql.contains("boom") { return QueryOutcome(failure: "syntax error at or near \"boom\"") }
        if sql.contains("wait"), cancels > 0 { return QueryOutcome(failure: "cancelled", cancelled: true) }
        if sql.hasPrefix("update") { return QueryOutcome(results: [QueryResult(rowsAffected: 3, elapsedMs: 2)]) }
        if sql.hasPrefix("create") { return QueryOutcome(results: [QueryResult(elapsedMs: 1)]) }
        let rows: [[GridValue]] = [[.number("2"), .text("b")], [.number("10"), .null], [.number("1"), .text("a")]]
        let kept = maxRows.map { Array(rows.prefix($0)) } ?? rows
        return QueryOutcome(results: [QueryResult(
            columns: [GridColumn(name: "n", typeName: "int4"), GridColumn(name: "t", typeName: "text")],
            rows: kept, truncated: kept.count < rows.count, elapsedMs: 5
        )])
    }

    func cancelQuery() async { cancels += 1 }
}

@MainActor
@Suite("SQL editor: running")
struct QueryTabModelTests {
    private func tab(_ text: String) -> (QueryTabModel, FakeRunner) {
        let runner = FakeRunner()
        let model = QueryTabModel(runner: runner)
        model.text = text
        return (model, runner)
    }

    @Test("Run Current runs the statement at the caret and shows its rows")
    func runCurrent() async throws {
        let (model, runner) = tab("select 1;\nselect 2;")
        model.selection = NSRange(location: 12, length: 0)
        var logged: [String] = []
        model.onStatement = { sql, outcome in logged.append("\(sql) -> \(outcome)") }
        await model.run(.current)
        #expect(runner.ran.map(\.sql) == ["select 2"])
        #expect(runner.ran.first?.maxRows == 1000)
        #expect(model.entries.count == 1)
        let grid = try #require(model.entries.first?.grid)
        #expect(model.shownEntry == model.entries.first?.id)
        #expect(grid.isQueryResult)
        #expect(!grid.isEditable)
        await grid.load()
        #expect(grid.rows.count == 3)
        #expect(model.status.hasPrefix("3 rows · "))
        #expect(!model.statusIsError)
        #expect(logged == ["select 2 -> 3 rows"])
    }

    @Test("Selected text is what runs, whichever command")
    func runSelection() async {
        let (model, runner) = tab("select 1; select 2; select 3")
        model.selection = NSRange(location: 10, length: 18)
        await model.run(.current)
        #expect(runner.ran.map(\.sql) == ["select 2", "select 3"])
    }

    @Test("Run All runs every statement; rows and messages are kept apart")
    func runAll() async {
        let (model, runner) = tab("create table t (n int);\nupdate t set n = 1;\nselect * from t")
        await model.run(.all)
        #expect(runner.ran.count == 3)
        #expect(model.entries.map(\.summary) == ["Done", "3 rows affected", "3 rows"])
        #expect(model.resultEntries.count == 1)
        #expect(model.shownEntry == model.resultEntries.last?.id)
        #expect(model.status.hasPrefix("3 statements · "))
    }

    @Test("Return on Error stops at the failing statement; switched off, the rest still run")
    func returnOnError() async {
        let (model, runner) = tab("select 1; select boom; select 3")
        await model.run(.all)
        #expect(runner.ran.map(\.sql) == ["select 1", "select boom"])
        #expect(model.statusIsError)
        #expect(model.status == "syntax error at or near \"boom\" · Stopped at statement 2 of 3.")
        // The messages are shown, not the rows of the first statement.
        #expect(model.shownEntry == nil)
        model.returnOnError = false
        await model.run(.all)
        #expect(runner.ran.count == 5)
        #expect(model.entries.count == 3)
        #expect(model.statusIsError)
        #expect(model.status == "syntax error at or near \"boom\"")
    }

    @Test("The row limit is passed on, and a cut result says so")
    func rowLimit() async throws {
        let (model, runner) = tab("select 1")
        model.rowLimit = 2
        await model.run(.all)
        #expect(runner.ran.first?.maxRows == 2)
        #expect(model.entries.first?.summary == "2 rows (the limit; more were left out)")
        model.rowLimit = nil
        await model.run(.all)
        #expect(runner.ran.last?.maxRows == nil)
        #expect(QueryTabModel.label(for: nil) == "No limit")
        #expect(QueryTabModel.label(for: 5000) == "Limit 5,000 rows")
    }

    @Test("Cancel stops the running statement and the ones after it")
    func cancel() async {
        let (model, runner) = tab("select wait; select 2")
        runner.during = { [weak model] in await model?.cancel() }
        await model.run(.all)
        #expect(runner.cancels == 1)
        #expect(runner.ran.count == 1)
        #expect(model.status.hasPrefix("Cancelled."))
        #expect(!model.isRunning)
    }

    @Test("Nothing to run, and no connection, are said plainly")
    func nothingToRun() async {
        let (model, runner) = tab("  \n")
        await model.run(.current)
        #expect(model.status == "Type a query first.")
        model.text = "-- only a note"
        await model.run(.all)
        #expect(model.status == "There is no statement to run here.")
        #expect(runner.ran.isEmpty)
        model.runner = nil
        model.text = "select 1"
        await model.run(.all)
        #expect(model.status == "Not connected. Press ⇧⌘R to connect again.")
    }

    @Test("A result can be ordered by its columns: numbers by value, NULL first")
    func resultOrder() async throws {
        let (model, _) = tab("select 1")
        await model.run(.all)
        let grid = try #require(model.entries.first?.grid)
        await grid.load()
        await grid.setSort("n", descending: false)
        #expect(grid.rows.map { $0[0] } == [.number("1"), .number("2"), .number("10")])
        await grid.setSort("t", descending: true)
        #expect(grid.rows.map { $0[1] } == [.text("b"), .text("a"), .null])
        #expect(try grid.copyText(as: .csv) == nil)
        grid.selectedRows = [0]
        #expect(try grid.copyText(as: .csvWithHeader) == "n,t\n2,b")
    }
}
