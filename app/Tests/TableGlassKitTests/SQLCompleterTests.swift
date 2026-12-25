import Foundation
import Testing
@testable import TableGlassKit

@Suite("SQL editor: suggestions")
struct SQLCompleterTests {
    private let catalog = CompletionCatalog(
        tables: ["customers", "orders", "order_items", "Weird Table"],
        functions: ["customer_order_count"],
        columns: [
            "customers": ["id", "name", "country", "created_at"],
            "orders": ["id", "customer_id", "status", "total"],
        ]
    )

    /// The suggestions with the caret at the end of the text, or where `|` stands.
    private func suggest(_ text: String, options: CompletionOptions = CompletionOptions(), forced: Bool = false) -> [String]? {
        var text = text
        var caret = (text as NSString).length
        if let mark = text.range(of: "|") {
            caret = (String(text[..<mark.lowerBound]) as NSString).length
            text.removeSubrange(mark)
        }
        return SQLCompleter.suggestions(text: text, caret: caret, catalog: catalog, options: options, forced: forced)?.items
    }

    @Test("After FROM, JOIN, INTO and UPDATE only tables are suggested")
    func tables() {
        #expect(suggest("select * from or") == ["orders", "order_items"])
        #expect(suggest("select * from orders o join cu") == ["customers"])
        #expect(suggest("insert into c") == ["customers"])
        #expect(suggest("update ord") == ["orders", "order_items"])
        #expect(suggest("select * from zz") == nil)
    }

    @Test("After a table name or an alias and a dot, its columns are suggested")
    func columnsAfterDot() {
        #expect(suggest("select o.| from orders o") == ["id", "customer_id", "status", "total"])
        #expect(suggest("select o.st| from orders o") == ["status"])
        #expect(suggest("select orders.c| from orders") == ["customer_id"])
        #expect(suggest("select c.na| from orders o join customers as c on c.id = o.customer_id") == ["name"])
        // A table the statement does not name still gives its columns by its own name.
        #expect(suggest("select customers.co") == ["country"])
        #expect(suggest("select x.| from orders o") == nil)
    }

    @Test("Elsewhere: columns of the statement's tables first, then tables, functions, keywords")
    func general() {
        #expect(suggest("select c| from orders")?.prefix(4) == ["customer_id", "customers", "customer_order_count", "cast"])
        #expect(suggest("select * from orders where st|") == ["status"])
        #expect(suggest("sel") == ["select"])
        #expect(suggest("SEL") == ["SELECT"])
        // Each statement has its own tables.
        #expect(suggest("select * from customers; select tot| from orders") == ["total"])
        #expect(suggest("select * from customers; select countr| from orders") == nil)
    }

    @Test("Without a table in the statement, the columns of the table the user is on come first, where a column can stand")
    func activeTable() {
        var catalog = catalog
        catalog.active = ["id", "name", "from_date", "price"]
        func suggest(_ text: String, forced: Bool = false) -> [String] {
            SQLCompleter.suggestions(text: text, caret: (text as NSString).length, catalog: catalog, forced: forced)?.items ?? []
        }
        for text in ["select na", "select id,na", "select id, na", "select distinct na", "select count(na", "select max(id) + na", "select id\nwhere na", "select price * na"] {
            #expect(suggest(text).first == "name", "\(text)")
        }
        #expect(suggest("select ", forced: true).prefix(4) == ["id", "name", "from_date", "price"])
        // Where a column cannot stand, FROM is not pushed down by one that starts like it.
        for text in ["fr", "select * fr", "select id fr", "select count(*) fr", "select id, * fr", "select `id` fr", "select 5 fr", "select id as fr", "select 1; fr"] {
            #expect(!suggest(text).contains("from_date"), "\(text)")
        }
        #expect(suggest("select * from na").isEmpty)
        // Nor by a table.
        catalog.tables = ["freight", "from_backend", "selections"]
        #expect(suggest("select * fr") == ["from", "freight", "from_backend"])
        #expect(suggest("sel") == ["select", "selections"])
        #expect(suggest("SEL").first == "SELECT")
        // A statement that names its table gets only the columns of that one.
        #expect(suggest("select from_d").first == "from_date")
        #expect(SQLCompleter.suggestions(text: "select pri from orders", caret: 10, catalog: catalog)?.items.contains("price") != true)
    }

    @Test("The tables of the statement at the caret")
    func tablesNamed() {
        let text = "select * from Orders o join `customers` c on 1 = 1; select 1 from x.notes"
        #expect(SQLCompleter.tablesNamed(in: text, at: 10) == ["orders", "customers"])
        #expect(SQLCompleter.tablesNamed(in: text, at: 60) == ["notes"])
        #expect(SQLCompleter.tablesNamed(in: "", at: 0).isEmpty)
    }

    @Test("Nothing is suggested for a finished word, a number, or inside a string or comment")
    func quiet() {
        #expect(suggest("select") == nil)
        #expect(suggest("select 12") == nil)
        #expect(suggest("select 'sel") == nil)
        #expect(suggest("select 'a' -- sel") == nil)
        #expect(suggest("select /* sel| */ 1") == nil)
        #expect(suggest("select 'x' sel") == ["select"])
        #expect(suggest("select ") == nil)
        // Asked for by hand, the list also opens with nothing typed.
        #expect(suggest("select * from ", forced: true) == ["customers", "orders", "order_items", "Weird Table"])
    }

    @Test("The options choose what is suggested")
    func options() {
        #expect(suggest("select c| from orders", options: CompletionOptions(tables: false)) == ["customer_order_count", "cast", "coalesce", "concat", "count", "call", "cascade", "case", "check", "column", "commit", "constraint", "create", "cross", "current_date", "current_time", "current_timestamp"])
        #expect(suggest("select cou| from orders", options: CompletionOptions(tables: true, functions: false, keywords: false)) == nil)
        #expect(suggest("sel", options: CompletionOptions(tables: false, functions: false, keywords: false)) == nil)
        #expect(suggest("select * from or", options: CompletionOptions(tables: false)) == nil)
    }

    @Test("The suggestion replaces the part of the word typed so far")
    func range() {
        let found = SQLCompleter.suggestions(text: "select o.st from orders o", caret: 11, catalog: catalog)
        #expect(found?.range == NSRange(location: 9, length: 2))
    }

    @Test("Aliases: with and without AS, lists with commas, schema names, quoted names")
    func aliases() {
        #expect(SQLCompleter.aliases(in: "select * from orders o, customers as c join public.order_items oi on true")
            == ["orders": "orders", "o": "orders", "customers": "customers", "c": "customers", "order_items": "order_items", "oi": "order_items"])
        #expect(SQLCompleter.aliases(in: "select * from \"Weird Table\" w where x") == ["weird table": "weird table", "w": "weird table"])
        #expect(SQLCompleter.aliases(in: "update orders set a = 1") == ["orders": "orders"])
        #expect(SQLCompleter.aliases(in: "select 1") == [:])
    }
}
