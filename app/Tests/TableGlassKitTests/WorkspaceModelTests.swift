import Foundation
import Testing
@testable import TableGlassKit

@MainActor
@Suite("Workspace window state")
struct WorkspaceModelTests {
    private func model() -> WorkspaceModel {
        var connection = SavedConnection(driver: .postgres)
        connection.name = "Shop"
        return WorkspaceModel(connection: connection)
    }

    @Test("A new tab opens after the current one and is shown")
    func newTab() {
        let model = model()
        let first = model.newTab(.empty)
        let second = model.newTab(.query)
        model.select(first)
        let third = model.newTab(.item(name: "orders"))
        #expect(model.tabs.map(\.id) == [first, third, second])
        #expect(model.selectedTabID == third)
        #expect(model.tabs.map(\.title) == ["New Tab", "orders", "SQL Query"])
    }

    @Test("Closing the shown tab shows the one to its right, or the last one")
    func closeTab() {
        let model = model()
        let a = model.newTab(), b = model.newTab(), c = model.newTab()
        model.select(b)
        model.closeTab(b)
        #expect(model.selectedTabID == c)
        model.closeTab(c)
        #expect(model.selectedTabID == a)
        model.closeCurrentTab()
        #expect(model.tabs.isEmpty)
        #expect(model.selectedTabID == nil)
        // Nothing to close: no crash, no change.
        model.closeCurrentTab()
        #expect(model.tabs.isEmpty)
    }

    @Test("Closing a tab that is not shown keeps the shown one")
    func closeOtherKeepsSelection() {
        let model = model()
        let a = model.newTab(), b = model.newTab()
        model.closeTab(a)
        #expect(model.selectedTabID == b)
    }

    @Test("Close other tabs and close tabs to the right")
    func closeMany() {
        let model = model()
        let a = model.newTab(), b = model.newTab(), c = model.newTab(), d = model.newTab()
        model.select(d)
        model.closeTabs(rightOf: b)
        #expect(model.tabs.map(\.id) == [a, b])
        // The shown tab was closed: the tab the command was used on is shown.
        #expect(model.selectedTabID == b)
        _ = c
        model.closeOtherTabs(than: a)
        #expect(model.tabs.map(\.id) == [a])
        #expect(model.selectedTabID == a)
        model.closeAllTabs()
        #expect(model.tabs.isEmpty)
    }

    @Test("Next and previous tab wrap around; tab numbers count from 1")
    func stepping() {
        let model = model()
        let a = model.newTab(), b = model.newTab(), c = model.newTab()
        model.selectNextTab()
        #expect(model.selectedTabID == a)
        model.selectPreviousTab()
        #expect(model.selectedTabID == c)
        model.selectTab(number: 2)
        #expect(model.selectedTabID == b)
        model.selectTab(number: 9)
        #expect(model.selectedTabID == b)
        model.selectTab(number: 0)
        #expect(model.selectedTabID == b)
    }

    @Test("Renaming a tab; an empty name brings its own title back")
    func rename() {
        let model = model()
        let id = model.newTab(.query)
        model.beginRename(id)
        #expect(model.renaming?.text == "SQL Query")
        model.renaming?.text = "  Orders report  "
        model.finishRename()
        #expect(model.tabs[0].title == "Orders report")
        #expect(model.renaming == nil)
        model.beginRename(id)
        model.renaming?.text = "   "
        model.finishRename()
        #expect(model.tabs[0].title == "SQL Query")
    }

    @Test("Moving a tab puts it where the other one is")
    func move() {
        let model = model()
        let a = model.newTab(), b = model.newTab(), c = model.newTab()
        model.moveTab(c, to: a)
        #expect(model.tabs.map(\.id) == [c, a, b])
        model.moveTab(c, to: b)
        #expect(model.tabs.map(\.id) == [a, b, c])
        model.moveTab(a, to: a)
        #expect(model.tabs.map(\.id) == [a, b, c])
    }

    @Test("Safe mode, status colour and styles are saved with the connection")
    func persisted() {
        let model = model()
        var saved: [SavedConnection] = []
        model.persist = { saved.append($0) }
        model.setSafeMode(.safe1)
        model.setSafeMode(.safe1)
        model.setStatusColor("FF3B30")
        model.setStyle(.nord)
        model.setStyle(.latte)
        #expect(saved.count == 4)
        #expect(saved.last?.safeMode == .safe1)
        #expect(saved.last?.statusColor == "FF3B30")
        #expect(saved.last?.look.darkStyle == AppStyle.nord.id)
        #expect(saved.last?.look.lightStyle == AppStyle.latte.id)
    }

    @Test("An edited connection is taken over; another connection is not")
    func update() {
        let model = model()
        var edited = model.connection
        edited.name = "Shop (new)"
        model.update(edited)
        #expect(model.connection.name == "Shop (new)")
        var other = SavedConnection(driver: .mysql)
        other.name = "Other"
        model.update(other)
        #expect(model.connection.name == "Shop (new)")
    }

    @Test("The console log keeps its newest 1,000 lines")
    func console() {
        let model = model()
        for number in 1...1003 {
            model.log("SELECT \(number)")
        }
        #expect(model.console.count == 1000)
        #expect(model.console.first?.text == "SELECT 4")
        model.clearConsole()
        #expect(model.console.isEmpty)
    }

    @Test("Find in the sidebar shows the sidebar")
    func sidebarSearch() {
        let model = model()
        model.showsSidebar = false
        model.focusSidebarSearch()
        #expect(model.showsSidebar)
        #expect(model.sidebarSearchFocus == 1)
    }
}

private struct FakeBackend: WorkspaceBackend {
    var sections: [SidebarSection]
    func serverVersion() async throws -> String { "Fake 1.0" }
    func loadItems() async throws -> [SidebarSection] { sections }
    func disconnect() async {}
}

private struct FakeConnector: WorkspaceConnector {
    var failure: String?
    var sections: [SidebarSection] = []
    func open(_ connection: SavedConnection) async throws -> WorkspaceBackend {
        if let failure { throw ConnectionFailure(failure) }
        return FakeBackend(sections: sections)
    }
}

@Suite("Status area words")
struct StatusWordsTests {
    @Test("The status area and the window title are worded as in the reference app")
    func words() {
        #expect(StatusWords.status(tag: "local", server: "PostgreSQL 18.7", name: "Shop", database: "tableglass") == "LOCAL | PostgreSQL 18.7 : Shop : tableglass")
        #expect(StatusWords.status(tag: "", server: "PostgreSQL 18.7", name: "Shop", database: "tableglass") == "PostgreSQL 18.7 : Shop : tableglass")
        #expect(StatusWords.status(tag: "development", server: "Redis 8.12.2", name: "Cache", database: "") == "DEVELOPMENT | Redis 8.12.2 : Cache")
        #expect(StatusWords.status(tag: "testing", server: "MongoDB 8.3.18", name: "Docs", database: "tableglass") == "TESTING | Mongo 8.3.18 : Docs : tableglass")
        // A table in the front tab is named last.
        #expect(StatusWords.status(tag: "local", server: "PostgreSQL 18.7", name: "Shop", database: "tableglass", item: "public.customers") == "LOCAL | PostgreSQL 18.7 : Shop : tableglass : public.customers")
        // Before the server has answered there is no version yet.
        #expect(StatusWords.status(tag: "local", server: "", name: "Shop", database: "tableglass") == "LOCAL | Shop : tableglass")
        #expect(StatusWords.title(server: "PostgreSQL 18.7", name: "Shop", database: "tableglass") == "Shop : tableglass - PostgreSQL 18.7")
        #expect(StatusWords.title(server: "Redis 8.12.2", name: "Cache", database: "") == "Cache - Redis 8.12.2")
        #expect(StatusWords.title(server: "", name: "Shop", database: "tableglass") == "Shop : tableglass")
    }
}

@Suite("Item list layout")
struct SidebarLayoutTests {
    @Test("Views are listed among the tables and procedures among the functions, by name without regard to case")
    func layout() {
        let items = [
            SidebarItem(name: "orders", kind: .table, group: "Tables"),
            SidebarItem(name: "Weird Table", kind: .table, group: "Tables"),
            SidebarItem(name: "order_totals", kind: .view, group: "Materialized Views"),
            SidebarItem(name: "active_customers", kind: .view, group: "Views"),
            SidebarItem(name: "touch", kind: .function, group: "Functions"),
            SidebarItem(name: "orders_for_customer", kind: .function, group: "Procedures"),
        ]
        let sections = SidebarLayout.sections(items)
        #expect(sections.map(\.title) == ["Functions", "Tables"])
        #expect(sections[0].items.map(\.name) == ["orders_for_customer", "touch"])
        #expect(sections[1].items.map(\.name) == ["active_customers", "order_totals", "orders", "Weird Table"])
        // An item still says what it is.
        #expect(sections[1].items.map(\.group) == ["Views", "Materialized Views", "Tables", "Tables"])
        #expect(SidebarLayout.sections(items.filter { $0.kind != .function }).map(\.title) == ["Tables"])
        #expect(SidebarLayout.sections([]).isEmpty)
    }
}

@MainActor
@Suite("Workspace connection and item list")
struct WorkspaceLinkTests {
    private let sections = [
        SidebarSection(title: "Tables", items: ["orders", "order_items", "customers"].map { SidebarItem(name: $0, kind: .table, group: "Tables") }),
        SidebarSection(title: "Views", items: [SidebarItem(name: "active_customers", kind: .view, group: "Views")]),
    ]

    private func model(_ connector: FakeConnector?) -> WorkspaceModel {
        WorkspaceModel(connection: SavedConnection(driver: .postgres), connector: connector)
    }

    @Test("Connecting reads the server version and the item list; disconnecting clears them")
    func connectAndDisconnect() async {
        let model = model(FakeConnector(sections: sections))
        await model.connect()
        #expect(model.link == .connected)
        #expect(model.serverVersion == "Fake 1.0")
        #expect(model.sections == sections)
        await model.disconnect()
        #expect(model.link == .notConnected)
        #expect(model.sections.isEmpty)
        #expect(model.serverVersion.isEmpty)
    }

    @Test("A failed connection keeps the reason")
    func failed() async {
        let model = model(FakeConnector(failure: "Nothing answered at 127.0.0.1:1."))
        await model.connect()
        #expect(model.link == .failed("Nothing answered at 127.0.0.1:1."))
        #expect(model.sections.isEmpty)
        let none = self.model(nil)
        await none.connect()
        #expect(none.link == .failed("This build cannot open connections."))
    }

    @Test("Go Back and Go Forward step through the items a tab showed")
    func history() async {
        let model = WorkspaceModel(connection: SavedConnection(driver: .postgres), connector: FakeConnector(sections: sections))
        await model.connect()
        let orders = sections[0].items[0], items = sections[0].items[1], customers = sections[0].items[2]
        #expect(!model.canGoBackInTab && !model.canGoForwardInTab)
        model.openItem(orders)
        #expect(!model.canGoBackInTab)
        model.openItem(items)
        model.openItem(customers)
        #expect(model.tabs.count == 1 && model.canGoBackInTab && !model.canGoForwardInTab)
        model.goBackInTab()
        #expect(model.selectedTab?.kind == .item(name: "order_items") && model.selectedItemID == items.id)
        model.goBackInTab()
        #expect(model.selectedTab?.kind == .item(name: "orders") && !model.canGoBackInTab && model.canGoForwardInTab)
        model.goBackInTab()
        #expect(model.selectedTab?.kind == .item(name: "orders"))
        model.goForwardInTab()
        #expect(model.selectedTab?.kind == .item(name: "order_items"))
        // Opening another item from here drops what was ahead.
        model.openItem(sections[1].items[0])
        #expect(!model.canGoForwardInTab)
        model.goBackInTab()
        #expect(model.selectedTab?.kind == .item(name: "order_items"))
        // A query tab has no items to step through; a new tab starts its own history.
        model.newTab(.query)
        #expect(!model.canGoBackInTab && !model.canGoForwardInTab)
    }

    @Test("Pinned items come first in their section and are remembered per connection")
    func pins() async throws {
        let suite = "tableglass.tests.pins.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: testSuite(suite)))
        defer { defaults.removePersistentDomain(forName: testSuite(suite)) }
        let connection = SavedConnection(driver: .postgres)
        let model = WorkspaceModel(connection: connection, connector: FakeConnector(sections: sections))
        model.pinDefaults = defaults
        await model.connect()
        let customers = sections[0].items[2], view = sections[1].items[0]
        #expect(!model.isPinned(customers))
        model.togglePin(customers)
        model.togglePin(view)
        #expect(model.visibleSections[0].items.map(\.name) == ["customers", "orders", "order_items"])
        #expect(model.sections == sections)
        model.sidebarSearch = "ORDER"
        #expect(model.visibleSections[0].items.map(\.name) == ["orders", "order_items"])
        model.sidebarSearch = ""

        // The same connection, opened again, has its pins; another connection has none.
        let again = WorkspaceModel(connection: connection, connector: FakeConnector(sections: sections))
        again.pinDefaults = defaults
        await again.connect()
        #expect(again.isPinned(customers) && again.isPinned(view))
        let other = WorkspaceModel(connection: SavedConnection(driver: .postgres), connector: FakeConnector(sections: sections))
        other.pinDefaults = defaults
        await other.connect()
        #expect(other.pinnedItemIDs.isEmpty)

        again.togglePin(customers)
        again.togglePin(view)
        #expect(again.visibleSections == sections)
        #expect(defaults.dictionary(forKey: "sidebar.pinnedItems")?.isEmpty == true)
    }

    @Test("Search keeps the items whose name has the text, and drops empty sections")
    func search() async {
        let model = model(FakeConnector(sections: sections))
        await model.connect()
        model.sidebarSearch = "ORDER"
        #expect(model.visibleSections.map(\.title) == ["Tables"])
        #expect(model.visibleSections[0].items.map(\.name) == ["orders", "order_items"])
        model.sidebarSearch = "zzz"
        #expect(model.visibleSections.isEmpty)
        model.sidebarSearch = "  "
        #expect(model.visibleSections == sections)
    }

    @Test("Opening an item reuses an empty or item tab, leaves a SQL tab alone, and can force a new tab")
    func openItem() async {
        let model = model(FakeConnector(sections: sections))
        let orders = sections[0].items[0], customers = sections[0].items[2], view = sections[1].items[0]
        model.newTab(.empty)
        model.openItem(orders)
        #expect(model.tabs.map(\.title) == ["orders"])
        model.openItem(customers)
        #expect(model.tabs.map(\.title) == ["customers"])
        model.openItem(orders, inNewTab: true)
        #expect(model.tabs.map(\.title) == ["customers", "orders"])
        // Already open: its tab is shown, no second one.
        model.openItem(customers)
        #expect(model.tabs.count == 2)
        #expect(model.selectedTab?.title == "customers")
        // From a SQL editor tab: the editor stays, and a table tab that nothing waits in takes the item.
        model.newTab(.query)
        model.openItem(view)
        #expect(model.tabs.map(\.title) == ["customers", "SQL Query", "active_customers"])
        #expect(model.selectedTab?.title == "active_customers")
    }
}

@Suite("Quick Filter of a cell")
struct QuickFilterTests {
    @Test("A value gives TablePlus's five groups, in its order and wording")
    func value() {
        let groups = QuickFilter.choices(column: "name", value: .text("Ada"))
        #expect(groups.map { $0.map(\.title) } == [
            ["name = 'Ada'", "name <> 'Ada'", "name < 'Ada'", "name > 'Ada'", "name <= 'Ada'", "name >= 'Ada'"],
            ["name Contains 'Ada'", "name Not contains 'Ada'"],
            ["name Has prefix 'Ada'", "name Has suffix 'Ada'"],
            ["name IN (Ada)", "name NOT IN (Ada)"],
            ["name IS NULL", "name IS NOT NULL"],
        ])
        #expect(groups[0][0].op == .equal)
        #expect(groups[0][0].value == "Ada")
        #expect(groups[3][1].op == .notInList)
    }

    @Test("NULL, empty text and binary offer only the NULL tests")
    func noValue() {
        for value in [GridValue.null, .text(""), .binary(Data([1]))] {
            #expect(QuickFilter.choices(column: "notes", value: value).map { $0.map(\.title) } == [["notes IS NULL", "notes IS NOT NULL"]])
        }
        #expect(QuickFilter.choices(column: "notes", value: nil).count == 1)
    }
}

@Suite("Export files")
struct ExportWriterTests {
    private let columns = ["id", "name", "price", "note"]
    private let rows: [[GridValue?]] = [
        [.number("1"), .text("Ada \"the first\""), .number("9.50"), .null],
        [.number("2"), .text("two\nlines, one comma"), .number("10"), .text("")],
    ]

    private func file(_ options: ExportOptions) -> String {
        ExportWriter.start(columns: columns, options: options)
            + ExportWriter.rows(columns: columns, rows: rows, options: options, first: true)
            + ExportWriter.end(options: options, wroteRows: true)
    }

    @Test("CSV as it starts out: every field quoted, a header line, NULL bare")
    func csvDefault() {
        let expected = "\"id\",\"name\",\"price\",\"note\"\n"
            + "\"1\",\"Ada \"\"the first\"\"\",\"9.50\",NULL\n"
            + "\"2\",\"two\nlines, one comma\",\"10\",\"\"\n"
        #expect(file(ExportOptions()) == expected)
    }

    @Test("CSV options: semicolon, quotes when needed, decimal comma, NULL as empty, one line a row, no header")
    func csvOptions() {
        var options = ExportOptions()
        options.delimiter = .semicolon
        options.quote = .whenNeeded
        options.decimal = .comma
        options.nullAsEmpty = true
        options.lineBreakToSpace = true
        options.header = false
        options.lineBreak = .crlf
        #expect(file(options) == "1;\"Ada \"\"the first\"\"\";9,50;\r\n2;two lines, one comma;10;\r\n")
    }

    @Test("The delimiter and the decimal mark cannot be the same")
    func csvProblem() {
        var options = ExportOptions()
        options.decimal = .comma
        #expect(options.problem != nil)
        options.delimiter = .tab
        #expect(options.problem == nil)
        options.delimiter = .custom
        options.customDelimiter = ""
        #expect(options.problem != nil)
        options.format = .json
        #expect(options.problem == nil)
    }

    @Test("JSON pages join into one array")
    func json() throws {
        var options = ExportOptions()
        options.format = .json
        let text = ExportWriter.start(columns: columns, options: options)
            + ExportWriter.rows(columns: columns, rows: [rows[0]], options: options, first: true)
            + ExportWriter.rows(columns: columns, rows: [rows[1]], options: options, first: false)
            + ExportWriter.end(options: options, wroteRows: true)
        let parsed = try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [[String: Any]])
        #expect(parsed.count == 2)
        #expect(parsed[0]["name"] as? String == "Ada \"the first\"")
        #expect(parsed[0]["note"] is NSNull)
        #expect(parsed[1]["id"] as? Int == 2)
        let empty = ExportWriter.start(columns: columns, options: options) + ExportWriter.end(options: options, wroteRows: false)
        #expect(empty == "[\n]\n")
    }

    @Test("SQL: a comment block, then the statements, each ended")
    func sql() {
        var options = ExportOptions()
        options.format = .sql
        let text = ExportWriter.start(columns: columns, options: options, comment: "Table: t\nExported")
            + ExportWriter.rows(columns: columns, rows: rows, options: options, first: true, statements: ["INSERT 1", "INSERT 2;"])
        #expect(text == "-- Table: t\n-- Exported\n\nINSERT 1;\nINSERT 2;\n")
    }
}

@Suite("CSV import: reading the file and matching its columns")
struct CSVImportTests {
    private func all(_ text: String, delimiter: Character = ",", quote: Character? = "\"") -> (rows: [[CSVField]], cut: Bool) {
        var reader = CSVReader(text, delimiter: delimiter, quote: quote)
        let rows = reader.rows(limit: 1000)
        return (rows, reader.endedInsideQuote)
    }

    @Test("Quoted values keep delimiters, line breaks and doubled quotes; a quoted empty value is not NULL")
    func quoted() {
        let read = all("id,name,note\r\n1,\"Ada \"\"the first\"\"\",NULL\r\n2,\"two\nlines, one comma\",\"\"\n3,plain,\n")
        #expect(read.rows.count == 4)
        #expect(read.rows[1] == [CSVField("1"), CSVField("Ada \"the first\"", quoted: true), CSVField("NULL")])
        #expect(read.rows[2] == [CSVField("2"), CSVField("two\nlines, one comma", quoted: true), CSVField("", quoted: true)])
        #expect(read.rows[3] == [CSVField("3"), CSVField("plain"), CSVField("")])
        #expect(!read.cut)
        #expect(FileImportModel.value(read.rows[1][2]) == .null)
        #expect(FileImportModel.value(read.rows[2][2]) == .text(""))
        #expect(FileImportModel.value(read.rows[3][2]) == .null)
        #expect(FileImportModel.value(CSVField("NULL", quoted: true)) == .text("NULL"))
        #expect(FileImportModel.value(nil) == .null)
    }

    @Test("Other delimiters and quotes, old Mac line ends, empty lines, a byte order mark, no line end at the end")
    func shapes() {
        #expect(all("\u{FEFF}a;'x;y';c\r\rd;e;f", delimiter: ";", quote: "'").rows == [
            [CSVField("a"), CSVField("x;y", quoted: true), CSVField("c")],
            [CSVField("d"), CSVField("e"), CSVField("f")],
        ])
        #expect(all("a\tb\n\n\nc\td\n", delimiter: "\t").rows.map { $0.map(\.text) } == [["a", "b"], ["c", "d"]])
        // A quote in the middle of a bare value is part of the value.
        #expect(all("5\" disk,x").rows == [[CSVField("5\" disk"), CSVField("x")]])
        #expect(all("").rows.isEmpty)
    }

    @Test("A file that ends inside a quoted value says so")
    func cutOff() {
        let read = all("id,name\n1,\"never closed\n2,x\n")
        #expect(read.cut)
        #expect(read.rows.count == 2)
    }

    @Test("The five ways to match file columns to table columns")
    func matching() {
        let table = ["id", "name", "price", "note"]
        let file = ["ID", "price", "extra", "note"]
        #expect(CSVMatching.name.targets(file: file, table: table) == [nil, "price", nil, "note"])
        #expect(CSVMatching.nameAnyCase.targets(file: file, table: table) == ["id", "price", nil, "note"])
        #expect(CSVMatching.order.targets(file: file, table: table) == ["id", "name", "price", "note"])
        // By name first; what is left goes to the column at the same place if nothing took it.
        #expect(CSVMatching.nameAndOrder.targets(file: file, table: table) == ["id", "price", nil, "note"])
        #expect(CSVMatching.nameAndOrder.targets(file: ["a", "b"], table: table) == ["id", "name"])
        #expect(CSVMatching.nameAndOrderAnyCase.targets(file: ["NOTE", "x"], table: table) == ["note", "name"])
        // More file columns than table columns: the rest is not imported. No table column is used twice.
        #expect(CSVMatching.order.targets(file: ["1", "2", "3", "4", "5"], table: table) == ["id", "name", "price", "note", nil])
        #expect(CSVMatching.nameAnyCase.targets(file: ["id", "ID"], table: table) == ["id", nil])
    }
}

@Suite("JSON import: reading rows")
struct JSONRowsTests {
    @Test("Keys keep the file's order, numbers their digits, nested values stay JSON, missing keys are NULL")
    func array() throws {
        let file = try JSONRows.read("""
        [
          {"id": 1, "name": "Ada \\"the first\\"", "big": 12345678901234567890.123456, "ok": true, "meta": {"a": [1, "}"]}},
          {"name": "tab\\there \\u00e9 \\ud83d\\ude00", "id": 2, "note": null, "ok": false}
        ]
        """)
        #expect(file.columns == ["id", "name", "big", "ok", "meta", "note"])
        #expect(file.rows[0] == [.number("1"), .text("Ada \"the first\""), .number("12345678901234567890.123456"), .bool(true), .json("{\"a\": [1, \"}\"]}"), .null])
        #expect(file.rows[1] == [.number("2"), .text("tab\there é 😀"), .null, .bool(false), .null, .null])
    }

    @Test("Objects one after another, one object alone, an empty array, a byte order mark")
    func shapes() throws {
        #expect(try JSONRows.read("{\"a\": 1}\n{\"a\": 2, \"b\": \"x\"}\n").rows == [[.number("1"), .null], [.number("2"), .text("x")]])
        #expect(try JSONRows.read("\u{FEFF}{\"a\": -1.5e3}").rows == [[.number("-1.5e3")]])
        #expect(try JSONRows.read("[]").rows.isEmpty)
        #expect(try JSONRows.read("[{}]").columns.isEmpty)
    }

    @Test("What is not rows is refused with the reason")
    func refused() {
        func failure(_ text: String) -> String {
            do { _ = try JSONRows.read(text); return "read" } catch { return error.localizedDescription }
        }
        #expect(failure("") == "The file is empty.")
        #expect(failure("[1, 2]") == "Item 1 of the array is not an object. The file must hold one object per row.")
        #expect(failure("\"text\"").hasPrefix("The file must hold an array of objects"))
        #expect(failure("[{\"a\": 1},\n {\"a\": }]") == "The file is not valid JSON: a value is not understood in line 2.")
        #expect(failure("[{\"a\": 1}") == "The file is not valid JSON: the array is not closed in line 1.")
        #expect(failure("[{\"a\": \"open}]") == "The file is not valid JSON: a text is not closed in line 1.")
        #expect(failure("[{\"a\": 1}] x").contains("after the end of the array"))
    }
}

@Suite("SQL dump import: the statements of a file")
struct SQLDumpTests {
    @Test("Statements are split outside texts and comments; pg_dump's restrict lines are left out")
    func split() {
        let text = """
        \\restrict abc123
        -- a comment; with a semicolon
        CREATE TABLE t (id int);
        INSERT INTO t VALUES (1, 'semi; colon');
        /* block; comment */
        INSERT INTO t VALUES (2, 'it''s');
        \\unrestrict abc123
        """
        let statements = SQLDump.statements(in: text, mysql: false)
        #expect(statements.count == 3)
        #expect(SQLDump.body(of: statements[0]) == "CREATE TABLE t (id int)")
        #expect(statements[1].hasSuffix("VALUES (1, 'semi; colon')"))
        #expect(SQLDump.refusal(of: statements) == nil)
    }

    @Test("On MySQL a version comment standing alone is a statement")
    func mysqlComments() {
        let text = "/*!40101 SET NAMES utf8mb4 */;\n-- note\nINSERT INTO t /*!40000 hint */ VALUES (1);\n/*!40000 ALTER TABLE t ENABLE KEYS */;\n"
        let statements = SQLDump.statements(in: text, mysql: true)
        #expect(statements.count == 3)
        #expect(statements.first == "/*!40101 SET NAMES utf8mb4 */")
        // A comment in front of a statement stays with it.
        #expect(statements.dropFirst().first == "-- note\nINSERT INTO t /*!40000 hint */ VALUES (1)")
        #expect(statements.last == "/*!40000 ALTER TABLE t ENABLE KEYS */")
        #expect(SQLDump.statements(in: text, mysql: false).count == 1)
    }

    @Test("Commands of the command line tools are refused, also behind comments")
    func refusals() {
        #expect(SQLDump.refusal(of: ["-- header\n\\connect other\nSELECT 1"])?.contains("\\connect") == true)
        #expect(SQLDump.refusal(of: ["--\n-- Data for Name: t\n--\n\nCOPY public.t (id, name) FROM stdin"])?.contains("COPY ... FROM stdin") == true)
        #expect(SQLDump.refusal(of: ["delimiter //"])?.contains("DELIMITER") == true)
        #expect(SQLDump.refusal(of: ["COPY t FROM '/tmp/file.csv'", "INSERT INTO copy VALUES ('FROM stdin')"]) == nil)
        #expect(SQLDump.isClientCopy("copy (select 1) to stdout"))
        #expect(!SQLDump.isClientCopy("SELECT 'COPY t FROM stdin'"))
        #expect(SQLDump.body(of: "  # mysql comment\n/* a */ -- b\n SELECT 1") == "SELECT 1")
    }
}

@Suite("JSON tree")
struct JSONTreeTests {
    @Test("Reading and writing keeps key order, digits and escapes")
    func roundTrip() throws {
        let text = #"{"b":1,"a":[1.50,-2e10,12345678901234567890.123456,{"x":null}],"s":"Zoë \"q\" \\ \n \u00e9 \ud83d\ude00","t":true,"f":false,"e":{},"l":[]}"#
        let node = try JSONTree.parse(text)
        #expect(node.children.map(\.key) == ["b", "a", "s", "t", "f", "e", "l"])
        #expect(node.children[2].text == "Zoë \"q\" \\ \n é 😀")
        #expect(JSONTree.text(node, pretty: false) == #"{"b":1,"a":[1.50,-2e10,12345678901234567890.123456,{"x":null}],"s":"Zoë \"q\" \\ \n é 😀","t":true,"f":false,"e":{},"l":[]}"#)
        let pretty = JSONTree.text(try JSONTree.parse(#"{"a":[1,{"b":null}],"c":{}}"#), pretty: true)
        #expect(pretty == "{\n  \"a\": [\n    1,\n    {\n      \"b\": null\n    }\n  ],\n  \"c\": {}\n}")
        #expect(JSONTree.text(try JSONTree.parse(" 42 "), pretty: true) == "42")
    }

    @Test("Text that is not JSON is refused with the place", arguments: [
        ("", "There is no JSON here: the value is empty."),
        ("{\"a\": [1, 2", "Not valid JSON: the text ends inside an array at line 1, column 12."),
        ("{\"a\": 1}\n x", "Not valid JSON: text after the end of the value at line 2, column 2."),
        ("{a: 1}", "Not valid JSON: a key in quotes is missing at line 1, column 2."),
        ("[1 2]", "Not valid JSON: a comma or the closing bracket is missing at line 1, column 4."),
        ("[01]", "Not valid JSON: something that is not a value at line 1, column 2."),
        ("\"open", "Not valid JSON: a quote is not closed at line 1, column 6."),
    ])
    func refused(text: String, message: String) {
        #expect(throws: JSONTree.Failure(message: message)) { try JSONTree.parse(text) }
    }
}

@Suite("Quick Look")
@MainActor
struct QuickLookTests {
    private final class Written {
        var texts: [String] = []
    }

    private func look(_ value: GridValue?, type: String = "text", lock: String? = nil) -> (QuickLookModel, Written) {
        let written = Written()
        let model = QuickLookModel(column: "c", typeName: type, rowNumber: 1, value: value, lockReason: lock) { written.texts.append($0) }
        return (model, written)
    }

    @Test("The tabs fit the value")
    func tabs() {
        #expect(look(.text("plain")).0.tabs == [.text])
        #expect(look(.number("5"), type: "int4").0.tabs == [.text])
        #expect(look(.json("{}"), type: "jsonb").0.tabs == [.raw, .tree, .table])
        #expect(look(.text("{\"a\": 1}")).0.tabs == [.raw, .tree, .table])
        #expect(look(.text("{not json")).0.tabs == [.text])
        #expect(look(.null, type: "json").0.tabs == [.raw, .tree, .table])
        #expect(look(.binary(Data([0, 1, 2]))).0.tabs == [.bytes])
        #expect(look(.binary(Data("hello".utf8))).0.tabs == [.bytes, .text])
        #expect(look(.binary(Data("%PDF-1.4 x".utf8))).0.tabs == [.pdf, .bytes, .text])
        #expect(look(.binary(Data([0]))).0.lockReason == "Binary data is shown here but not edited.")
    }

    @Test("NULL, EMPTY and DEFAULT are named until something is typed, and opening changes nothing")
    func placeholders() {
        let (null, written) = look(.null)
        #expect(null.placeholder == "NULL" && null.text.isEmpty)
        #expect(look(.text("")).0.placeholder == "EMPTY")
        #expect(look(nil).0.placeholder == "DEFAULT")
        null.setText("")
        #expect(written.texts.isEmpty)
        null.setText("a")
        #expect(written.texts == ["a"] && null.placeholder == nil)
    }

    @Test("A locked value is shown and not written")
    func locked() {
        let (model, written) = look(.json("{\"a\":1}"), lock: "A view.")
        model.setText("x")
        model.pretty()
        #expect(model.text == "{\n  \"a\": 1\n}")
        model.show(.tree)
        model.add()
        if let first = model.root?.children.first { model.remove(first) }
        #expect(written.texts.isEmpty)
        #expect(model.root?.children.count == 1)
    }

    @Test("PRETTY and MINIFY rewrite the text, and say why they cannot")
    func reformat() {
        let (model, written) = look(.json("{\"a\": [1, 2]}"))
        model.minify()
        #expect(written.texts == ["{\"a\":[1,2]}"])
        model.pretty()
        #expect(model.text == "{\n  \"a\": [\n    1,\n    2\n  ]\n}")
        model.setText("{\"a\": ")
        model.pretty()
        #expect(model.problem == "Not valid JSON: the text ends where a value should be at line 1, column 7.")
        #expect(model.text == "{\"a\": ")
    }

    @Test("The tree's edits go back to the cell as text")
    func tree() throws {
        let (model, written) = look(.json("{\"n\": 1, \"list\": [true], \"s\": \"x\"}"))
        model.show(.tree)
        let root = try #require(model.root)
        #expect(model.lines.map(\.depth) == [0, 1, 1, 2, 1])
        let n = root.children[0], list = root.children[1], s = root.children[2]
        model.setValue("abc", of: n)
        #expect(model.problem == "\"abc\" is not a number. Change the type to String to keep it as text.")
        #expect(written.texts.isEmpty)
        model.setValue("2.5", of: n)
        #expect(written.texts.last == "{\n  \"n\": 2.5,\n  \"list\": [\n    true\n  ],\n  \"s\": \"x\"\n}")
        model.setKey("s", of: n)
        #expect(model.problem == "The object already has a key \"s\".")
        model.setKey("m", of: n)
        model.setKind(.string, of: n)
        model.setKind(.number, of: list.children[0])
        model.setKind(.null, of: s)
        #expect(JSONTree.text(root, pretty: false) == "{\"m\":\"2.5\",\"list\":[1],\"s\":null}")
        model.selectedNode = list.id
        model.add()
        #expect(list.children.count == 2 && list.children[1].kind == .string && list.children[1].key == nil)
        model.selectedNode = n.id
        model.add()
        #expect(root.children.map(\.key) == ["m", "key", "list", "s"])
        model.selectedNode = nil
        model.add()
        #expect(root.children.last?.key == "key2")
        model.remove(list)
        model.remove(root)
        #expect(model.problem == "The top value cannot be removed. Set the cell to NULL in the grid instead.")
        #expect(written.texts.last == "{\n  \"m\": \"2.5\",\n  \"key\": \"\",\n  \"s\": null,\n  \"key2\": \"\"\n}")
        model.toggle(root)
        #expect(model.lines.count == 1)
    }

    @Test("Bytes are listed sixteen to a line")
    func bytes() {
        let (model, _) = look(.binary(Data([0, 1, 2, 3, 0xFF, 0xFE, 0x41, 0x42, 0x43, 0x44])))
        #expect(model.bytesText == "00000000  00 01 02 03 FF FE 41 42 43 44                    ......ABCD")
        #expect(model.size == "10 bytes")
    }
}

@Suite("Item overview")
struct ItemOverviewTests {
    @Test("SQL engines have a statement that lists name and kind first; the others have none")
    func statements() {
        for driver in [Driver.postgres, .mysql, .mariadb, .sqlite] {
            let sql = ItemOverview.sql(for: driver) ?? ""
            #expect(sql.contains("AS name") && sql.contains("AS kind"), "\(driver)")
        }
        for driver in [Driver.redis, .valkey, .mongodb] {
            #expect(ItemOverview.sql(for: driver) == nil)
        }
    }

    @Test("The overview tab has its title, and is off while nothing is connected")
    @MainActor
    func tab() {
        #expect(WorkspaceTab(kind: .overview).title == "Item overview")
        let model = WorkspaceModel(connection: SavedConnection(driver: .postgres))
        #expect(!model.hasItemOverview)
        model.openItemOverview()
        #expect(!model.tabs.contains { $0.kind == .overview })
    }
}

@MainActor
@Suite("Item groups")
struct ItemGroupTests {
    private let sections = [
        SidebarSection(title: "Tables", items: ["orders", "order_items", "customers", "Order_Log"].map { SidebarItem(name: $0, kind: .table, group: "Tables") }),
        SidebarSection(title: "Views", items: [SidebarItem(name: "order_totals", kind: .view, group: "Views")]),
    ]
    private var items: [SidebarItem] { sections.flatMap(\.items) }

    @Test("Each rule kind, and a group needs every rule to pass")
    func rules() {
        func names(_ rules: [ItemGroup.Rule]) -> [String] {
            let group = ItemGroup(name: "g", mode: .rules, rules: rules)
            return items.filter { group.holds($0) }.map(\.name)
        }
        #expect(names([.init(kind: .contains, text: "order")]) == ["orders", "order_items", "order_totals"])
        #expect(names([.init(kind: .containsAnyCase, text: "ORDER")]) == ["orders", "order_items", "Order_Log", "order_totals"])
        #expect(names([.init(kind: .notContains, text: "order")]) == ["customers", "Order_Log"])
        #expect(names([.init(kind: .notContainsAnyCase, text: "order")]) == ["customers"])
        #expect(names([.init(kind: .prefix, text: "Order")]) == ["Order_Log"])
        #expect(names([.init(kind: .prefixAnyCase, text: "order_")]) == ["order_items", "Order_Log", "order_totals"])
        #expect(names([.init(kind: .suffix, text: "s")]) == ["orders", "order_items", "customers", "order_totals"])
        #expect(names([.init(kind: .suffixAnyCase, text: "LOG")]) == ["Order_Log"])
        #expect(names([.init(kind: .isView)]) == ["order_totals"])
        #expect(names([.init(kind: .prefix, text: "order"), .init(kind: .isTable)]) == ["orders", "order_items"])
        // A rule with nothing typed is passed over; rules that are all blank hold nothing.
        #expect(names([.init(kind: .prefix, text: "order"), .init(kind: .contains, text: "")]) == ["orders", "order_items", "order_totals"])
        #expect(names([.init(kind: .contains, text: "")]).isEmpty)
        #expect(ItemGroup(name: "g", items: ["customers", "gone"]).holds(items[2]))
    }

    @Test("The group window refuses no name, a taken name, an unknown item and blank rules")
    func editor() {
        let editor = ItemGroupEditor(group: nil, allItems: items, otherNames: ["Sales"])
        #expect(editor.finished() == nil && editor.problem == "Give the group a name.")
        editor.name = " sales "
        #expect(editor.finished() == nil && editor.problem?.contains("already a group") == true)
        editor.name = "Mine"
        editor.items = ["orders", " orders ", "nope", ""]
        #expect(editor.unknownItems == ["nope"])
        #expect(editor.finished() == nil && editor.problem?.contains("\"nope\"") == true)
        editor.items = ["orders", "customers"]
        #expect(editor.matchText == "2 items of this database are in the group")
        #expect(editor.finished()?.items == ["orders", "customers"])
        editor.mode = .rules
        #expect(editor.finished() == nil && editor.problem == "Fill in at least one rule.")
        editor.rules[0].text = "order"
        editor.cloneRule(at: 0)
        #expect(editor.rules.count == 2 && editor.rules[1].text == "order" && editor.rules[1].id != editor.rules[0].id)
        editor.removeRule(at: 1)
        editor.removeRule(at: 0)
        #expect(editor.rules.count == 1)
        #expect(editor.finished()?.mode == .rules)
    }

    @Test("Groups are kept per connection, list their items by name, follow the search, and deleting one leaves the items")
    func kept() async throws {
        let suite = "tableglass.tests.groups.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: testSuite(suite)))
        defer { defaults.removePersistentDomain(forName: testSuite(suite)) }
        let connection = SavedConnection(driver: .postgres)
        let model = WorkspaceModel(connection: connection, connector: FakeConnector(sections: sections))
        model.pinDefaults = defaults
        await model.connect()
        #expect(model.canGroupItems && model.itemGroups.isEmpty)
        model.newGroup()
        let editor = try #require(model.groupEditor)
        editor.name = "Sales"
        editor.items = ["orders", "customers"]
        model.saveGroup()
        #expect(model.groupEditor == nil)
        #expect(model.visibleGroups.map(\.group.name) == ["Sales"])
        #expect(model.visibleGroups[0].items.map(\.name) == ["customers", "orders"])
        model.sidebarSearch = "cust"
        #expect(model.visibleGroups[0].items.map(\.name) == ["customers"])
        model.sidebarSearch = "zzz"
        #expect(model.visibleGroups.isEmpty)
        model.sidebarSearch = ""

        let again = WorkspaceModel(connection: connection, connector: FakeConnector(sections: sections))
        again.pinDefaults = defaults
        await again.connect()
        #expect(again.itemGroups.map(\.name) == ["Sales"])
        let other = WorkspaceModel(connection: SavedConnection(driver: .postgres), connector: FakeConnector(sections: sections))
        other.pinDefaults = defaults
        await other.connect()
        #expect(other.itemGroups.isEmpty)

        again.editGroup(again.itemGroups[0])
        again.groupEditor?.name = "Selling"
        again.saveGroup()
        #expect(again.itemGroups.map(\.name) == ["Selling"])
        again.deleteGroup(again.itemGroups[0])
        #expect(again.itemGroups.isEmpty && again.sections == sections)
        #expect((defaults.dictionary(forKey: WorkspaceModel.groupsKey) ?? [:]).isEmpty)
    }
}

/// A table with a primary key "id" that refuses a second row with the same id, as a server would.
private final class KeyedTable: TableBrowsing, QueryRunning, @unchecked Sendable {
    var rows: [String: [String: GridValue]] = [:]
    var hasKey = true
    var ran: [String] = []
    var createFailure: String?

    func columnInfo(table: String, schema: String?) async throws -> [GridColumnInfo] {
        ["id", "name", "qty"].map { GridColumnInfo(name: $0, isPrimaryKey: hasKey && $0 == "id", isNullable: $0 != "id") }
    }
    func previewEdits(table: String, schema: String?, edits: GridEditSet) throws -> [String] { edits.edits.map { _ in "INSERT ..." } }
    func applyEdits(table: String, schema: String?, edits: GridEditSet) async throws {
        var copy = rows
        func id(_ cells: [GridCell]) -> String { (cells.first { $0.column == "id" } ?? cells.first).map { $0.value.display } ?? "" }
        for edit in edits.edits {
            switch edit {
            case .insert(let values):
                if copy[id(values)] != nil { throw ConnectionFailure("duplicate key") }
                copy[id(values)] = Dictionary(values.map { ($0.column, $0.value) }, uniquingKeysWith: { $1 })
            case .update(let key, let changes):
                guard copy[id(key)] != nil else { throw ConnectionFailure("matched no row") }
                for change in changes { copy[id(key)]?[change.column] = change.value }
            case .delete(let key):
                guard copy.removeValue(forKey: id(key)) != nil else { throw ConnectionFailure("matched no row") }
            }
        }
        rows = copy
    }
    func fetchPage(table: String, schema: String?, filters: [GridFilter], sorts: [GridSort], limit: Int, offset: Int) async throws -> GridPage { GridPage(columns: [], rows: []) }
    func countRows(table: String, schema: String?, filters: [GridFilter]) async throws -> Int { rows.count }

    func run(sql: String, maxRows: Int?) async -> QueryOutcome {
        ran.append(sql)
        return QueryOutcome(failure: createFailure)
    }
    func cancelQuery() async {}
    var usesBackslashEscapes: Bool { false }
}

@MainActor
@Suite("Import options")
struct ImportOptionTests {
    private func file(_ text: String, _ name: String = "rows.csv") throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("tg-\(UUID().uuidString)").appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private func wizard(_ table: KeyedTable, _ text: String, name: String = "rows.csv", driver: Driver = .postgres) async throws -> FileImportModel {
        let model = FileImportModel(
            file: try file(text, name), tables: [SidebarItem(name: "t", kind: .table, group: "Tables")], table: "t",
            browser: table, runner: table, driver: driver
        )
        for _ in 0..<200 where model.tableColumns.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        return model
    }

    private let csv = "id,name,qty\n1,one-new,10\n2,two,20\n"

    @Test("STOP ON ERROR stops at a row that is already there")
    func stop() async throws {
        let table = KeyedTable()
        table.rows = ["1": ["id": .text("1"), "name": .text("one"), "qty": .text("1"), "keep": .text("mine")]]
        let model = try await wizard(table, csv)
        await model.run()
        #expect(model.problem?.contains("stopped at row 2") == true)
        #expect(table.rows["1"]?["name"] == .text("one") && table.rows["2"] == nil)
    }

    @Test("UPDATE ON DUPLICATE changes the row that is there and keeps its other columns")
    func update() async throws {
        let table = KeyedTable()
        table.rows = ["1": ["id": .text("1"), "name": .text("one"), "qty": .text("1"), "keep": .text("mine")]]
        let model = try await wizard(table, csv)
        model.insertOption = .update
        await model.run()
        #expect(model.problem == nil)
        #expect(model.result == "Imported 2 rows into t. 1 of them updated a row that was already there.")
        #expect(table.rows["1"]?["name"] == .text("one-new") && table.rows["1"]?["keep"] == .text("mine"))
        #expect(table.rows["2"]?["name"] == .text("two"))
    }

    @Test("REPLACE deletes the row that is there and inserts the file's")
    func replace() async throws {
        let table = KeyedTable()
        table.rows = ["1": ["id": .text("1"), "name": .text("one"), "keep": .text("mine")]]
        let model = try await wizard(table, csv)
        model.insertOption = .replace
        await model.run()
        #expect(model.overwritten == 1 && model.imported == 2)
        #expect(table.rows["1"]?["name"] == .text("one-new") && table.rows["1"]?["keep"] == nil)
    }

    @Test("The two options need a primary key that the file fills")
    func needsKey() async throws {
        let keyless = KeyedTable()
        keyless.hasKey = false
        var model = try await wizard(keyless, csv)
        model.insertOption = .replace
        #expect(!model.check() && model.problem?.contains("no primary key") == true)
        model = try await wizard(KeyedTable(), csv)
        model.insertOption = .update
        model.setTarget(nil, for: 0)
        #expect(!model.check() && model.problem?.contains("Give id a column of the file") == true)
    }

    @Test("Create new table: name from the file, types from all rows, the statement per engine")
    func create() async throws {
        let table = KeyedTable()
        let text = "code,amount,price,note,amount\n007,1,1.5,hello,x\n008,-2,2,,\n"
        let model = try await wizard(table, text, name: "New Things 2026.csv")
        #expect(model.newTableName == "new_things_2026")
        model.createsTable = true
        #expect(model.newColumnNames == ["code", "amount", "price", "note", "amount_2"])
        #expect(model.newColumnKinds == [.text, .integer, .decimal, .text, .text])
        #expect(model.createStatement == "CREATE TABLE \"new_things_2026\" (\n    \"code\" TEXT,\n    \"amount\" BIGINT,\n    \"price\" DOUBLE PRECISION,\n    \"note\" TEXT,\n    \"amount_2\" TEXT\n)")
        model.newTableName = "T"
        #expect(!model.check() && model.problem?.contains("already a table named T") == true)
        model.newTableName = " "
        #expect(!model.check() && model.problem == "Give the new table a name.")
        model.newTableName = "fresh"
        var created = 0
        model.onTableCreated = { created += 1 }
        await model.run()
        #expect(table.ran.count == 1 && created == 1)
        #expect(model.result == "Imported 2 rows into the new table fresh.")
        #expect(!model.createsTable && model.table == "fresh" && model.tables.contains("fresh"))

        let mysql = try await wizard(KeyedTable(), "a`b,n\nx,1.50\n", driver: .mysql)
        mysql.createsTable = true
        #expect(mysql.createStatement == "CREATE TABLE `rows` (\n    `a``b` LONGTEXT,\n    `n` DOUBLE\n)")
        #expect(FileImportModel.tableName(from: URL(fileURLWithPath: "/x/2026 report.csv")) == "t_2026_report")
    }

    @Test("A table that cannot be made imports nothing")
    func createFails() async throws {
        let table = KeyedTable()
        table.createFailure = "permission denied"
        let model = try await wizard(table, csv)
        model.createsTable = true
        model.newTableName = "fresh"
        await model.run()
        #expect(model.problem == "The table fresh could not be made: permission denied Nothing was imported.")
        #expect(table.rows.isEmpty)
    }
}

/// Answers the diagram's two statements.
private final class DiagramRunner: QueryRunning, @unchecked Sendable {
    var columns: [[GridValue]] = []
    var keys: [[GridValue]] = []
    var failure: String?

    func run(sql: String, maxRows: Int?) async -> QueryOutcome {
        if let failure { return QueryOutcome(failure: failure) }
        let four = (0..<4).map { GridColumn(name: "c\($0)", typeName: "text") }
        return QueryOutcome(results: [QueryResult(columns: four, rows: sql.contains("from_table") ? keys : columns)])
    }
    func cancelQuery() async {}
    var usesBackslashEscapes: Bool { false }
}

@MainActor
@Suite("Diagram")
struct DiagramTests {
    private func column(_ table: String, _ name: String, key: GridValue = .bool(false)) -> [GridValue] {
        [.text(table), .text(name), .text("int"), key]
    }

    private func runner() -> DiagramRunner {
        let runner = DiagramRunner()
        runner.columns = [
            column("customers", "id", key: .bool(true)),
            column("orders", "id", key: .text("1")), column("orders", "customer_id"),
            column("order_items", "order_id", key: .number("1")), column("order_items", "note"),
            column("logs", "id", key: .text("t")), column("logs", "parent_id"),
            column("alone", "x", key: .number("0")),
        ]
        runner.keys = [
            [.text("orders"), .text("customer_id"), .text("customers"), .text("id")],
            [.text("order_items"), .text("order_id"), .text("orders"), .text("id")],
            [.text("logs"), .text("parent_id"), .text("logs"), .null],
            [.text("orders"), .text("customer_id"), .text("customers"), .text("id")],
            [.text("orders"), .text("x"), .text("gone_table"), .text("id")],
        ]
        return runner
    }

    private func model(_ runner: DiagramRunner, _ defaults: UserDefaults, place: String = "a/db") -> DiagramModel {
        DiagramModel(runner: runner, driver: .postgres, defaults: defaults, place: place, title: "db")
    }

    @Test("SQL engines have both statements; the others have none")
    func statements() {
        for driver in [Driver.postgres, .mysql, .mariadb, .sqlite] {
            #expect(Diagram.columnsSQL(for: driver)?.contains("table_name") == true)
            #expect(Diagram.linksSQL(for: driver)?.contains("from_table") == true)
        }
        #expect(Diagram.columnsSQL(for: .redis) == nil && Diagram.linksSQL(for: .mongodb) == nil)
    }

    @Test("Tables, keys and links are read; a link is kept once and only to a table that is drawn")
    func reads() async throws {
        let suite = "tableglass.tests.diagram.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: testSuite(suite)))
        defer { defaults.removePersistentDomain(forName: testSuite(suite)) }
        let model = model(runner(), defaults)
        await model.load()
        #expect(model.tables.map(\.name) == ["customers", "orders", "order_items", "logs", "alone"])
        #expect(model.tables[1].columns.map(\.isKey) == [true, false] && model.tables[1].columns.map(\.isForeign) == [false, true])
        #expect(model.tables[4].columns[0].isKey == false)
        #expect(model.links.count == 3)
        #expect(model.summary == "5 tables, 3 foreign key columns")
        #expect(Diagram.levels(model.tables, model.links) == ["customers": 0, "orders": 1, "order_items": 2, "logs": 0, "alone": 0])
        // Parents left of children; the table with no link after them all.
        let x = model.positions.mapValues(\.x)
        #expect(try #require(x["customers"]) < #require(x["orders"]) && #require(x["orders"]) < #require(x["order_items"]))
        #expect(try #require(x["alone"]) > #require(x["order_items"]))
        #expect(model.positions["customers"]?.x == model.positions["logs"]?.x)
        // No two boxes on top of each other.
        for a in model.tables {
            for b in model.tables where a.name < b.name {
                let first = CGRect(origin: try #require(model.positions[a.name]), size: Diagram.size(of: a))
                let second = CGRect(origin: try #require(model.positions[b.name]), size: Diagram.size(of: b))
                #expect(!first.intersects(second), "\(a.name) and \(b.name)")
            }
        }
        #expect(model.canvas.width > 900)
        #expect(model.ends(of: model.links[0]) != nil)
    }

    @Test("A moved table stays moved after a refresh and a reopen, per database, until Reset layout")
    func moves() async throws {
        let suite = "tableglass.tests.diagram.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: testSuite(suite)))
        defer { defaults.removePersistentDomain(forName: testSuite(suite)) }
        let first = model(runner(), defaults)
        await first.load()
        let start = try #require(first.positions["orders"])
        first.zoomOut()
        #expect(first.zoom == 0.75)
        first.drag("orders", translation: CGSize(width: 75, height: 30))
        first.drag("orders", translation: CGSize(width: 150, height: 60))
        first.endDrag()
        // On screen 150 points at 75% are 200 points of the diagram.
        #expect(first.positions["orders"] == CGPoint(x: start.x + 200, y: start.y + 80))
        first.drag("customers", translation: CGSize(width: -5000, height: -5000))
        first.endDrag()
        #expect(first.positions["customers"] == .zero)
        await first.load()
        #expect(first.positions["orders"] == CGPoint(x: start.x + 200, y: start.y + 80))

        let again = model(runner(), defaults)
        await again.load()
        #expect(again.positions["orders"] == CGPoint(x: start.x + 200, y: start.y + 80))
        let other = model(runner(), defaults, place: "b/db")
        await other.load()
        #expect(other.positions["orders"] == start)
        again.resetLayout()
        #expect(again.positions["orders"] == start)
        #expect((defaults.dictionary(forKey: DiagramModel.positionsKey) ?? [:]).isEmpty)
    }

    @Test("Zoom stops at its ends; a failure is shown; a long table counts what it leaves out")
    func edges() async throws {
        let suite = "tableglass.tests.diagram.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: testSuite(suite)))
        defer { defaults.removePersistentDomain(forName: testSuite(suite)) }
        let failing = runner()
        failing.failure = "permission denied"
        let model = model(failing, defaults)
        await model.load()
        #expect(model.problem == "permission denied" && model.hasLoaded)
        for _ in 0..<10 { model.zoomIn() }
        #expect(model.zoom == 2 && !model.canZoomIn)
        for _ in 0..<10 { model.zoomOut() }
        #expect(model.zoom == 0.25 && !model.canZoomOut)
        let long = DiagramTable(name: "t", columns: (0..<40).map { .init(name: "c\($0)", type: "int", isKey: false) })
        let short = DiagramTable(name: "s", columns: (0..<24).map { .init(name: "c\($0)", type: "int", isKey: false) })
        #expect(Diagram.size(of: long).height == Diagram.size(of: short).height + Diagram.rowHeight)
        // A circle of keys ends.
        let circle = [DiagramLink(fromTable: "a", fromColumn: "x", toTable: "b", toColumn: "y"), DiagramLink(fromTable: "b", fromColumn: "y", toTable: "a", toColumn: "x")]
        let two = [DiagramTable(name: "a", columns: []), DiagramTable(name: "b", columns: [])]
        #expect(Diagram.levels(two, circle).count == 2)
        #expect(WorkspaceTab(kind: .diagram).title == "Diagram")
    }
}

/// A database of three tables that answers a count slowly enough to be paused.
private final class SearchTable: TableBrowsing, @unchecked Sendable {
    var counts: [String: Int] = ["orders": 250, "customers": 0, "broken": 0]
    private(set) var conditions: [String: String] = [:]
    var delay: Duration = .zero

    func columnInfo(table: String, schema: String?) async throws -> [GridColumnInfo] {
        if table == "broken" { throw ConnectionFailure("permission denied") }
        return ["id", "note"].map { GridColumnInfo(name: $0, isPrimaryKey: $0 == "id", isNullable: true) }
    }
    func previewEdits(table: String, schema: String?, edits: GridEditSet) throws -> [String] { [] }
    func applyEdits(table: String, schema: String?, edits: GridEditSet) async throws {}
    func fetchPage(table: String, schema: String?, filters: [GridFilter], sorts: [GridSort], limit: Int, offset: Int) async throws -> GridPage { GridPage(columns: [], rows: []) }
    func countRows(table: String, schema: String?, filters: [GridFilter]) async throws -> Int {
        if case .rawSQL(let sql)? = filters.first?.condition { conditions[table] = sql }
        try await Task.sleep(for: delay)
        return counts[table] ?? 0
    }
}

@MainActor
@Suite("Search in Database, the task list, the SQL viewer")
struct SearchAndTaskTests {
    private let items = ["orders", "customers", "broken"].map { SidebarItem(name: $0, kind: .table, group: "Tables", schema: "public") }
        + [SidebarItem(name: "f", kind: .function, group: "Functions")]

    private func settle(_ search: DatabaseSearchModel) async throws {
        for _ in 0..<12_000 where search.phase == .running { try await Task.sleep(for: .milliseconds(5)) }
    }

    @Test("The condition per engine, with the typed %, _ and quote as plain characters")
    func conditions() {
        func condition(_ driver: Driver, _ match: DatabaseSearchModel.Match, _ text: String) -> String {
            let search = DatabaseSearchModel(items: [], browser: SearchTable(), driver: driver)
            search.text = text
            search.match = match
            return search.condition(columns: ["id", "a\"b"])
        }
        #expect(condition(.postgres, .contains, "50%_o'k") == "(COALESCE(CAST(\"id\" AS TEXT), '') ILIKE '%50!%!_o''k%' ESCAPE '!' OR COALESCE(CAST(\"a\"\"b\" AS TEXT), '') ILIKE '%50!%!_o''k%' ESCAPE '!')")
        #expect(condition(.mysql, .hasPrefix, "a\\b").hasPrefix("(COALESCE(CAST(`id` AS CHAR), '') LIKE 'a\\\\b%' ESCAPE '!'"))
        #expect(condition(.sqlite, .hasSuffix, "x!").contains("LIKE '%x!!' ESCAPE '!'"))
        #expect(condition(.postgres, .notContains, "x").hasPrefix("NOT (COALESCE("))
        #expect(condition(.postgres, .equals, "Ab%") == "(LOWER(COALESCE(CAST(\"id\" AS TEXT), '')) = LOWER('Ab%') OR LOWER(COALESCE(CAST(\"a\"\"b\" AS TEXT), '')) = LOWER('Ab%'))")
        #expect(condition(.mysql, .equals, "x") == "(COALESCE(CAST(`id` AS CHAR), '') = 'x' OR COALESCE(CAST(`a\"b` AS CHAR), '') = 'x')")
    }

    @Test("A search counts the rows of each table, lists the ones with rows, and says which it could not read")
    func runs() async throws {
        let table = SearchTable()
        let search = DatabaseSearchModel(items: items, browser: table, driver: .postgres)
        #expect(search.items.count == 3 && search.buttonTitle == "Start Search")
        search.toggle()
        #expect(search.problem == "Type the text to search for." && search.phase == .idle)
        search.text = "ship"
        #expect(search.problem == nil)
        search.toggle()
        try await settle(search)
        #expect(search.phase == .finished && search.searched == 3 && search.total == 3)
        #expect(search.hits.map(\.item.name) == ["orders"] && search.hits[0].rows == 250)
        #expect(search.hits[0].condition == table.conditions["orders"])
        #expect(search.failures.map(\.name) == ["broken"])
        #expect(search.progressText == "250 rows in 1 of 3 tables")
        #expect(search.groups.count == 1 && search.groups[0].schema == "public")

        search.scope = .chosen
        #expect(search.phase == .idle)
        search.toggle()
        #expect(search.problem?.contains("Add the items to search") == true)
        search.chosen = ["customers", "nope"]
        search.toggle()
        #expect(search.problem == "No item is named \"nope\".")
        search.chosen = ["customers"]
        search.toggle()
        try await settle(search)
        #expect(search.total == 1 && search.hits.isEmpty && search.progressText == "No row matches in 1 table.")
    }

    @Test("Pause keeps what was found and Resume goes on with the next table")
    func pauses() async throws {
        let table = SearchTable()
        table.delay = .milliseconds(300)
        let search = DatabaseSearchModel(items: items, browser: table, driver: .postgres)
        search.text = "x"
        search.toggle()
        #expect(search.phase == .running && search.buttonTitle == "Pause")
        // The first table is being read.
        for _ in 0..<30_000 where table.conditions.isEmpty { try await Task.sleep(for: .milliseconds(2)) }
        search.toggle()
        #expect(search.phase == .paused && search.buttonTitle == "Resume")
        for _ in 0..<12_000 where search.searched == 0 { try await Task.sleep(for: .milliseconds(5)) }
        try await Task.sleep(for: .milliseconds(200))
        // The table that was being read still counts; no other table was started.
        #expect(search.searched == 1 && search.hits.count == 1)
        search.toggle()
        try await settle(search)
        #expect(search.phase == .finished && search.searched == 3)
        // Leaving in the middle of a run stops it.
        search.toggle()
        search.close()
        try await Task.sleep(for: .milliseconds(150))
        #expect(search.phase == .idle && search.searched <= 1)
    }

    @Test("Resume while the table of before the pause is still being read")
    func resumesAtOnce() async throws {
        let table = SearchTable()
        table.delay = .milliseconds(100)
        let search = DatabaseSearchModel(items: items, browser: table, driver: .postgres)
        search.text = "x"
        search.toggle()
        for _ in 0..<30_000 where table.conditions.isEmpty { try await Task.sleep(for: .milliseconds(2)) }
        search.toggle()
        search.toggle()
        #expect(search.phase == .running)
        try await settle(search)
        #expect(search.phase == .finished && search.searched == 3 && search.hits.count == 1)
    }

    @Test("The task list: running, completed, failed, stopped, Open Folder only for what completed, clear")
    func tasks() {
        let tasks = BackgroundTasks()
        var stopped = 0
        let a = tasks.begin(.export, "Export a", progress: { "5 rows" }, stop: { stopped += 1 })
        let b = tasks.begin(.import, "Import b")
        let c = tasks.begin(.export, "Export c")
        #expect(tasks.entries.map(\.title) == ["Export c", "Import b", "Export a"] && tasks.runningCount == 3 && !tasks.hasFinished)
        #expect(tasks.progress(of: tasks.entries[2]) == "5 rows")
        tasks.stop(a)
        #expect(stopped == 1)
        let folder = URL(fileURLWithPath: "/tmp/x")
        tasks.end(a, result: nil, problem: "The export was stopped. No file was kept.", stopped: true, folder: folder)
        tasks.end(b, result: nil, problem: "duplicate key", stopped: false)
        tasks.end(c, result: "Exported 3 rows.", problem: nil, stopped: false, folder: folder)
        #expect(tasks.entries.map(\.state) == [.completed, .failed, .stopped])
        #expect(tasks.entries.map(\.folder) == [folder, nil, nil])
        #expect(tasks.entries[1].detail == "duplicate key" && tasks.entries[0].ended != nil)
        tasks.stop(a)
        #expect(stopped == 1)
        let d = tasks.begin(.import, "Import d")
        tasks.clearFinished()
        #expect(tasks.entries.map(\.id) == [d])
    }

    @Test("The viewer reads a file, counts its lines, and says so when it cannot")
    func viewer() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("tg-\(UUID().uuidString).sql")
        try "select 1;\nselect 2;\n".write(to: url, atomically: true, encoding: .utf8)
        let model = SQLViewerModel(file: url)
        #expect(model.problem == nil && model.text == "select 1;\nselect 2;\n" && model.summary.hasPrefix("2 lines · "))
        try "select 1".write(to: url, atomically: true, encoding: .utf8)
        #expect(SQLViewerModel(file: url).summary.hasPrefix("1 line · "))
        let missing = SQLViewerModel(file: URL(fileURLWithPath: "/nonexistent/tg.sql"))
        #expect(missing.problem == "The file cannot be read." && missing.summary.hasPrefix("0 lines"))
    }
}
