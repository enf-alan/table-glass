import Foundation
import Testing
@testable import TableGlassKit

/// A server in memory: it answers with what a test put in and remembers what it was asked.
private final class FakeMongo: MongoCommanding, @unchecked Sendable {
    var documents: [String] = []
    var replies: [String] = []
    var finds: [(collection: String, filter: String?, projection: String?, sort: String?, skip: Int, limit: Int)] = []
    var counts: [String?] = []
    var commands: [(json: String, admin: Bool)] = []
    var cancelled = false
    let databaseName = "shop"

    func find(collection: String, filter: String?, projection: String?, sort: String?, skip: Int, limit: Int) async throws -> [String] {
        finds.append((collection, filter, projection, sort, skip, limit))
        return limit > 0 ? Array(documents.prefix(limit)) : documents
    }

    func count(collection: String, filter: String?) async throws -> Int {
        counts.append(filter)
        return documents.count
    }

    func command(_ json: String, admin: Bool) async throws -> String {
        commands.append((json, admin))
        if json.contains("noSuchCommand") { throw ConnectionFailure("no such command: 'noSuchCommand'") }
        return replies.isEmpty ? #"{"n": 1, "ok": 1.0}"# : replies.removeFirst()
    }

    func collectionNames() async throws -> [String] { ["customers", "orders"] }
    func databaseNames() async throws -> [String] { ["admin", "shop"] }
    func cancel() { cancelled = true }
}

@Suite("MongoDB")
struct MongoTests {
    private func refusal(_ work: () throws -> Void) -> String {
        do {
            try work()
            return ""
        } catch {
            return error.localizedDescription
        }
    }

    @Test("JSON is read in order, with what a shell accepts on top of it")
    func reading() throws {
        let strict = try JSONValue(parsing: #"{"b": 1, "a": [true, null, "x\n\u00e9\ud83d\ude00"], "n": -1.50e3}"#)
        #expect(strict.fields?.map(\.name) == ["b", "a", "n"])
        #expect(strict.text == #"{"b": 1, "a": [true, null, "x\né😀"], "n": -1.50e3}"#)
        let shell = try JSONValue(parsing: """
            { name: 'Ada', "address.city": "Leeds", $or: [{a: 1}, {b: {$gt: 2,},},], // trailing commas
              _id: ObjectId("665f1c2ab7e4a1d2c3f4a5b6"), at: new Date("2026-01-31T09:00:00Z"), big: NumberLong(42), small: NumberInt("7"),
              price: NumberDecimal("9.99"), re: /^ab+c$/i, gone: undefined /* a comment */ }
            """)
        #expect(shell.text == #"{"name": "Ada", "address.city": "Leeds", "$or": [{"a": 1}, {"b": {"$gt": 2}}], "_id": {"$oid": "665f1c2ab7e4a1d2c3f4a5b6"}, "at": {"$date": "2026-01-31T09:00:00Z"}, "big": {"$numberLong": "42"}, "small": {"$numberInt": "7"}, "price": {"$numberDecimal": "9.99"}, "re": {"$regularExpression": {"pattern": "^ab+c$", "options": "i"}}, "gone": null}"#)
        #expect(try JSONValue(parsing: "Timestamp(5, 1)").text == #"{"$timestamp": {"t": 5, "i": 1}}"#)
        #expect(try JSONValue(parsing: "BinData(0, 'AQID')").text == #"{"$binary": {"base64": "AQID", "subType": "00"}}"#)
        #expect(try JSONValue.list(parsing: #"{a: 1}, "x", 3"#).map(\.text) == [#"{"a": 1}"#, #""x""#, "3"])
        #expect(try JSONValue.list(parsing: "  ").isEmpty)
        #expect(refusal { _ = try JSONValue(parsing: "{a: }") }.contains("A value was expected"))
        #expect(refusal { _ = try JSONValue(parsing: "{a: hello}") }.contains("text goes in quotes"))
        #expect(refusal { _ = try JSONValue(parsing: "{a: 1} x") }.contains("Nothing more"))
        #expect(refusal { _ = try JSONValue(parsing: "{a: 'open") }.contains("quotes"))
        #expect(refusal { _ = try JSONValue(parsing: "Sum(1)") }.contains("is not known here"))
        #expect(refusal { _ = try JSONValue(parsing: "ObjectId()") }.contains("takes one value"))
        #expect(JSONValue.string("a\"b\\c\u{1}").text == #""a\"b\\c\u0001""#)
    }

    @Test("Documents show as rows: one column per top level field, _id first, each value in its own form")
    func rows() throws {
        let documents = try [
            #"{"name": "Ada", "_id": {"$oid": "c00000000000000000000001"}, "age": 36, "at": {"$date": "2026-01-01T09:00:00Z"}, "price": {"$numberDecimal": "9.50"}, "tags": ["a"], "address": {"city": "London"}, "on": true, "note": null}"#,
            #"{"_id": {"$oid": "c00000000000000000000002"}, "name": "", "extra": {"$numberLong": "5"}}"#,
        ].map { try JSONValue(parsing: $0) }
        let columns = MongoText.columns(of: documents)
        #expect(columns == ["_id", "name", "age", "at", "price", "tags", "address", "on", "note", "extra"])
        let rows = MongoText.rows(of: documents, columns: columns)
        #expect(rows[0] == [.text("c00000000000000000000001"), .text("Ada"), .number("36"), .moment("2026-01-01T09:00:00Z"), .number("9.50"), .json(#"["a"]"#), .json(#"{"city": "London"}"#), .bool(true), .null, .null])
        #expect(rows[1] == [.text("c00000000000000000000002"), .text(""), .null, .null, .null, .null, .null, .null, .null, .number("5")])
        let kinds = MongoText.kinds(of: documents)
        #expect(kinds["_id"] == .objectId && kinds["age"] == .number && kinds["at"] == .date && kinds["price"] == .decimal && kinds["tags"] == .document)
        #expect(kinds["address"] == .document && kinds["on"] == .bool && kinds["name"] == .string && kinds["extra"] == .long && kinds["note"] == nil)
        #expect(MongoText.columns(of: []).isEmpty)
        let result = MongoText.result(of: documents)
        #expect(result.columns.first == GridColumn(name: "_id", typeName: "ObjectId") && result.rows.count == 2)
    }

    @Test("What is typed is read as the kind of value its field holds")
    func typing() throws {
        #expect(try MongoText.value("C00000000000000000000001", as: .objectId, field: "_id").text == #"{"$oid": "c00000000000000000000001"}"#)
        #expect(try MongoText.value("2026-01-31", as: .date, field: "at").text == #"{"$date": "2026-01-31T00:00:00Z"}"#)
        #expect(try MongoText.value("2026-01-31 09:30", as: .date, field: "at").text == #"{"$date": "2026-01-31T09:30:00Z"}"#)
        #expect(try MongoText.value("2026-01-31T09:30:15.250+0200", as: .date, field: "at").text == #"{"$date": "2026-01-31T09:30:15.250+02:00"}"#)
        #expect(try MongoText.value("10.25", as: .decimal, field: "p").text == #"{"$numberDecimal": "10.25"}"#)
        #expect(try MongoText.value("42", as: .long, field: "n").text == #"{"$numberLong": "42"}"#)
        #expect(try MongoText.value(" 37 ", as: .number, field: "age") == .number("37"))
        #expect(try MongoText.value("yes", as: .bool, field: "on") == .bool(true))
        #expect(try MongoText.value(" 12 ", as: .string, field: "zip") == .string(" 12 "))
        #expect(try MongoText.value("{city: 'Leeds'}", as: .document, field: "a").text == #"{"city": "Leeds"}"#)
        // A field nothing is known about: the text is read as what it looks like.
        #expect(try MongoText.value("true", as: .unknown, field: "x") == .bool(true))
        #expect(try MongoText.value("-3.5", as: .unknown, field: "x") == .number("-3.5"))
        #expect(try MongoText.value("[1, 2]", as: .unknown, field: "x").text == "[1, 2]")
        #expect(try MongoText.value("12 apples", as: .unknown, field: "x") == .string("12 apples"))
        #expect(try MongoText.value("c00000000000000000000001", as: .unknown, field: "_id").text == #"{"$oid": "c00000000000000000000001"}"#)
        #expect(try MongoText.value("c00000000000000000000001", as: .unknown, field: "ref") == .string("c00000000000000000000001"))
        for (text, kind, words) in [
            ("xyz", MongoKind.objectId, "24 characters"), ("next week", .date, "holds a date"), ("ten", .decimal, "holds a number"), ("1.5", .long, "whole number"),
            ("old", .number, "holds a number"), ("maybe", .bool, "true or false"), ("{city: ", .document, "written as JSON"),
        ] {
            #expect(refusal { _ = try MongoText.value(text, as: kind, field: "f") }.contains(words), "\(text)")
        }
    }

    @Test("The filter bar's conditions become one filter document")
    func filters() throws {
        let kinds: [String: MongoKind] = ["_id": .objectId, "age": .number, "at": .date, "on": .bool, "name": .string, "zip": .string]
        func one(_ column: String, _ op: GridFilterOperator, _ values: String...) throws -> String? {
            try MongoText.filter([GridFilter(.compare(column: column, op, values: values))], kinds: kinds)
        }
        #expect(try MongoText.filter([], kinds: kinds) == nil)
        #expect(try one("name", .equal, "Ada") == #"{"name": "Ada"}"#)
        #expect(try one("zip", .equal, "10001") == #"{"zip": "10001"}"#)
        #expect(try one("age", .equal, "36") == #"{"age": 36}"#)
        #expect(try one("age", .notEqual, "36") == #"{"age": {"$ne": 36}}"#)
        #expect(try one("age", .greaterOrEqual, "30") == #"{"age": {"$gte": 30}}"#)
        #expect(try one("age", .less, "30") == #"{"age": {"$lt": 30}}"#)
        #expect(try one("age", .between, "30", "40") == #"{"age": {"$gte": 30, "$lte": 40}}"#)
        #expect(try one("age", .notBetween, "30", "40") == #"{"age": {"$not": {"$gte": 30, "$lte": 40}}}"#)
        #expect(try one("age", .inList, "30, 40") == #"{"age": {"$in": [30, 40]}}"#)
        #expect(try one("name", .notInList, "'Ada', Bob") == #"{"name": {"$nin": ["Ada", "Bob"]}}"#)
        #expect(try one("name", .isNull) == #"{"name": null}"#)
        #expect(try one("name", .isNotNull) == #"{"name": {"$ne": null}}"#)
        #expect(try one("name", .contains, "a.b") == #"{"name": {"$regex": "a\\.b", "$options": "i"}}"#)
        #expect(try one("name", .hasPrefix, "Ad") == #"{"name": {"$regex": "^Ad", "$options": "i"}}"#)
        #expect(try one("name", .hasSuffix, "da") == #"{"name": {"$regex": "da$", "$options": "i"}}"#)
        #expect(try one("name", .like, "A_a%") == #"{"name": {"$regex": "^A.a.*$", "$options": "i"}}"#)
        #expect(try one("name", .notContains, "x") == #"{"name": {"$not": {"$regex": "x", "$options": "i"}}}"#)
        #expect(try one("on", .equal, "false") == #"{"on": false}"#)
        #expect(try one("at", .greater, "2026-01-09") == #"{"at": {"$gt": {"$date": "2026-01-09T00:00:00Z"}}}"#)
        #expect(try one("_id", .equal, "c00000000000000000000003") == #"{"_id": {"$oid": "c00000000000000000000003"}}"#)
        #expect(try one("other", .equal, "5") == #"{"other": 5}"#)
        let two = try MongoText.filter([GridFilter(.compare(column: "age", .greater, values: ["30"])), GridFilter(.rawSQL(#"country: "JP""#))], kinds: kinds)
        #expect(two == #"{"$and": [{"age": {"$gt": 30}}, {"country": "JP"}]}"#)
        #expect(try MongoText.filter([GridFilter(.rawSQL(#" {"address.city": "Leeds", n: {$lt: 3}} "#))], kinds: kinds) == #"{"address.city": "Leeds", "n": {"$lt": 3}}"#)
        #expect(try MongoText.filter([GridFilter(.rawSQL("  "))], kinds: kinds) == nil)
        #expect(refusal { _ = try MongoText.filter([GridFilter(.rawSQL("{country: "))], kinds: kinds) }.contains("filter document"))
        #expect(refusal { _ = try one("age", .greater, "old") }.contains("holds a number"))
        #expect(MongoText.sort([GridSort(column: "name", descending: true), GridSort(column: "age", descending: false)]) == #"{"name": -1, "age": 1}"#)
        #expect(MongoText.sort([]) == nil)
    }

    @Test("Edits become commands, and read as shell statements in the preview")
    func writes() throws {
        let id = JSONValue.object(["$oid": .string("c00000000000000000000001")])
        let ids = ["c00000000000000000000001": id, "7": JSONValue.number("7")]
        let kinds: [String: MongoKind] = ["_id": .objectId, "age": .number, "tags": .document, "name": .string]
        let key = [GridCell("_id", .text("c00000000000000000000001"))]
        func plan(_ edit: GridEdit, collection: String = "customers") throws -> [MongoWrite] {
            try MongoText.writes(collection: collection, edits: GridEditSet(keyIsPrimary: true, edits: [edit]), ids: ids, kinds: kinds)
        }
        let update = try plan(.update(key: key, changes: [GridCell("name", .text("Ada L.")), GridCell("age", .text("37")), GridCell("tags", .text("['a']")), GridCell("note", .null)]))
        #expect(update[0].shell == #"db.customers.updateOne({"_id": {"$oid": "c00000000000000000000001"}}, {"$set": {"name": "Ada L.", "age": 37, "tags": ["a"], "note": null}})"#)
        #expect(update[0].command == #"{"update": "customers", "updates": [{"q": {"_id": {"$oid": "c00000000000000000000001"}}, "u": {"$set": {"name": "Ada L.", "age": 37, "tags": ["a"], "note": null}}}]}"#)
        #expect(update[0].needsMatch)
        let numbered = try plan(.delete(key: [GridCell("_id", .number("7"))]), collection: "my-things")
        #expect(numbered[0].shell == #"db.getCollection("my-things").deleteOne({"_id": 7})"#)
        #expect(numbered[0].command == #"{"delete": "my-things", "deletes": [{"q": {"_id": 7}, "limit": 1}]}"#)
        let insert = try plan(.insert(values: [GridCell("_id", .null), GridCell("name", .text("Dee")), GridCell("age", .text("50")), GridCell("flag", .text("true"))]))
        #expect(insert[0].shell == #"db.customers.insertOne({"name": "Dee", "age": 50, "flag": true})"# && !insert[0].needsMatch)
        let withId = try plan(.insert(values: [GridCell("_id", .text("c00000000000000000000009")), GridCell("name", .text("Eve"))]))
        #expect(withId[0].command == #"{"insert": "customers", "documents": [{"_id": {"$oid": "c00000000000000000000009"}, "name": "Eve"}]}"#)
        #expect(refusal { _ = try plan(.update(key: key, changes: [GridCell("_id", .text("c00000000000000000000002"))])) }.contains("cannot be changed"))
        #expect(refusal { _ = try plan(.update(key: [GridCell("_id", .text("unseen"))], changes: [GridCell("name", .text("x"))])) }.contains("Reload"))
        #expect(refusal { _ = try plan(.update(key: key, changes: [GridCell("age", .text("old"))])) }.contains("holds a number"))

        #expect(MongoText.refusal(in: try JSONValue(parsing: #"{"n": 1, "ok": 1.0}"#), needsMatch: true) == nil)
        #expect(MongoText.refusal(in: try JSONValue(parsing: #"{"n": 0, "ok": 1.0}"#), needsMatch: true)?.contains("no longer there") == true)
        #expect(MongoText.refusal(in: try JSONValue(parsing: #"{"n": 0, "ok": 1.0}"#), needsMatch: false) == nil)
        #expect(MongoText.refusal(in: try JSONValue(parsing: #"{"n": 0, "writeErrors": [{"index": 0, "code": 11000, "errmsg": "E11000 duplicate key"}], "ok": 1.0}"#), needsMatch: false) == "E11000 duplicate key")
    }

    @Test("An editor's text splits into statements at semicolons and line ends, not inside brackets or before a dot")
    func splitting() {
        let text = """
            db.a.find({x: ";"}); db.b.countDocuments()
            // a note; with a semicolon
            db.c.aggregate([
              {$match: {n: 1}}
            ])
            db.d.find()
              .sort({n: -1})
              .limit(2)

            show collections
            """
        let parts = MongoText.statements(in: text).map { (text as NSString).substring(with: $0) }
        #expect(parts == [
            #"db.a.find({x: ";"})"#, "db.b.countDocuments()", "db.c.aggregate([\n  {$match: {n: 1}}\n])",
            "db.d.find()\n  .sort({n: -1})\n  .limit(2)", "show collections",
        ])
        #expect(MongoText.statements(in: " \n// only a note\n").isEmpty)
    }

    @Test("Shell statements and command documents become requests")
    func requests() throws {
        func request(_ text: String, limit: Int? = 1000) throws -> MongoRequest { try MongoText.request(text, database: "shop", rowLimit: limit) }
        func command(_ text: String) throws -> String {
            guard case .command(let json, _) = try request(text) else { return "not a command" }
            return json
        }
        #expect(try request("db.customers.find()") == .find(collection: "customers", filter: nil, projection: nil, sort: nil, skip: 0, limit: nil))
        #expect(try request(#"db.customers.find({country: "JP"}, {name: 1}).sort({name: -1}).skip(5).limit(3).pretty();"#)
            == .find(collection: "customers", filter: #"{"country": "JP"}"#, projection: #"{"name": 1}"#, sort: #"{"name": -1}"#, skip: 5, limit: 3))
        #expect(try request("db.customers.findOne({})") == .find(collection: "customers", filter: nil, projection: nil, sort: nil, skip: 0, limit: 1))
        #expect(try request("db.system.users.find()") == .find(collection: "system.users", filter: nil, projection: nil, sort: nil, skip: 0, limit: nil))
        #expect(try request(#"db.getCollection("my-things").find({a: 1})"#) == .find(collection: "my-things", filter: #"{"a": 1}"#, projection: nil, sort: nil, skip: 0, limit: nil))
        #expect(try request("db.customers.find({a: 1}).count()") == .count(collection: "customers", filter: #"{"a": 1}"#))
        #expect(try request("db.customers.countDocuments({on: true})") == .count(collection: "customers", filter: #"{"on": true}"#))
        #expect(try request("db.customers.estimatedDocumentCount()") == .count(collection: "customers", filter: nil))
        #expect(try request("show collections") == .collections && request("db.getCollectionNames()") == .collections && request("SHOW dbs") == .databases)
        #expect(try request("{ping: 1}") == .command(#"{"ping": 1}"#, admin: false))
        #expect(try request("db.runCommand({dbStats: 1})") == .command(#"{"dbStats": 1}"#, admin: false))
        #expect(try request("db.adminCommand({listDatabases: 1})") == .command(#"{"listDatabases": 1}"#, admin: true))
        #expect(try command(#"db.orders.aggregate([{$group: {_id: "$status", n: {$sum: 1}}}])"#)
            == #"{"aggregate": "orders", "pipeline": [{"$group": {"_id": "$status", "n": {"$sum": 1}}}], "cursor": {"batchSize": 1001}}"#)
        #expect(try command(#"db.customers.distinct("country", {on: true})"#) == #"{"distinct": "customers", "key": "country", "query": {"on": true}}"#)
        #expect(try command("db.a.insertOne({n: 1})") == #"{"insert": "a", "documents": [{"n": 1}]}"#)
        #expect(try command("db.a.insertMany([{n: 1}, {n: 2}])") == #"{"insert": "a", "documents": [{"n": 1}, {"n": 2}]}"#)
        #expect(try command("db.a.updateOne({n: 1}, {$set: {x: 2}})") == #"{"update": "a", "updates": [{"q": {"n": 1}, "u": {"$set": {"x": 2}}}]}"#)
        #expect(try command("db.a.updateMany({}, {$inc: {x: 1}}, {upsert: true})") == #"{"update": "a", "updates": [{"q": {}, "u": {"$inc": {"x": 1}}, "multi": true, "upsert": true}]}"#)
        #expect(try command("db.a.replaceOne({n: 1}, {n: 1, x: 3})") == #"{"update": "a", "updates": [{"q": {"n": 1}, "u": {"n": 1, "x": 3}}]}"#)
        #expect(try command("db.a.deleteOne({n: 1})") == #"{"delete": "a", "deletes": [{"q": {"n": 1}, "limit": 1}]}"#)
        #expect(try command("db.a.deleteMany({})") == #"{"delete": "a", "deletes": [{"q": {}, "limit": 0}]}"#)
        #expect(try command("db.a.drop()") == #"{"drop": "a"}"#)
        #expect(try command("db.a.createIndex({email: 1, n: -1}, {unique: true})") == #"{"createIndexes": "a", "indexes": [{"key": {"email": 1, "n": -1}, "name": "email_1_n_-1", "unique": true}]}"#)
        #expect(try command(#"db.a.dropIndex("email_1")"#) == #"{"dropIndexes": "a", "index": "email_1"}"#)
        #expect(try command("db.a.getIndexes()") == #"{"listIndexes": "a"}"#)
        #expect(try request(#"db.a.renameCollection("b")"#) == .command(#"{"renameCollection": "shop.a", "to": "shop.b"}"#, admin: true))
        #expect(try command(#"db.createCollection("logs", {capped: true, size: 1000})"#) == #"{"create": "logs", "capped": true, "size": 1000}"#)
        for (text, words) in [
            ("db.a.fly()", "is not known here"), ("db.a.find({x: )", "closing bracket"), ("use other", "⌘K"), ("select 1", "db.collection.method"),
            ("db.a.updateOne({n: 1}, {x: 2})", "replaceOne"), ("db.a.replaceOne({n: 1}, {$set: {x: 2}})", "not operators"), ("db.a.find().explain()", "not known after find"),
            ("db.a", "method is missing"), ("db.a.deleteMany()", "takes a filter"), ("db.a.insertMany([])", "no document"), ("db.a.find(5)", "must be a document"),
            ("db.a.find().limit('x')", "takes a number"), ("show me", "collections or dbs"), ("db.a.aggregate({})", "list of stages"), ("db.fly()", "is not known here"),
            ("db.a.drop().x()", "cannot follow"),
        ] {
            #expect(refusal { _ = try request(text) }.contains(words), "\(text): \(refusal { _ = try request(text) })")
        }
    }

    @Test("A command's reply shows as documents, values, a count of changes, or its own fields")
    func replies() throws {
        let cursor = try MongoText.result(ofReply: #"{"cursor": {"firstBatch": [{"_id": "paid", "n": 2}, {"_id": "new", "n": 1}], "id": 0, "ns": "shop.orders"}, "ok": 1.0}"#)
        #expect(cursor.columns.map(\.name) == ["_id", "n"] && cursor.rows == [[.text("paid"), .number("2")], [.text("new"), .number("1")]])
        let values = try MongoText.result(ofReply: #"{"values": ["DE", "JP"], "ok": 1.0}"#)
        #expect(values.columns.map(\.name) == ["value"] && values.rows == [[.text("DE")], [.text("JP")]])
        #expect(try MongoText.result(ofReply: #"{"n": 3, "ok": 1.0}"#).rowsAffected == 3)
        #expect(try MongoText.result(ofReply: #"{"n": 3, "nModified": 2, "ok": 1.0}"#).rowsAffected == 2)
        let plain = try MongoText.result(ofReply: #"{"db": "shop", "collections": 4, "ok": 1.0, "operationTime": {"$timestamp": {"t": 1, "i": 1}}}"#)
        #expect(plain.columns.map(\.name) == ["db", "collections", "ok"] && plain.rows == [[.text("shop"), .number("4"), .number("1.0")]])
        #expect(refusal { _ = try MongoText.result(ofReply: #"{"n": 0, "writeErrors": [{"errmsg": "E11000 duplicate key"}], "ok": 1.0}"#) } == "E11000 duplicate key")
    }

    @Test("The grid reads a page with the filter and order asked, and remembers how to read each field")
    func browsing() async throws {
        let server = FakeMongo()
        server.documents = [
            #"{"_id": {"$oid": "c00000000000000000000001"}, "name": "Ada", "age": 36}"#,
            #"{"_id": {"$oid": "c00000000000000000000002"}, "name": "Bob", "joined": {"$date": "2026-01-02T09:00:00Z"}}"#,
        ]
        let browser = MongoBrowser(link: server)
        #expect(try await browser.columnInfo(table: "customers", schema: nil).map(\.name) == ["_id"])
        let page = try await browser.fetchPage(table: "customers", schema: nil, filters: [], sorts: [GridSort(column: "name", descending: true)], limit: 50, offset: 100)
        #expect(page.columns.map(\.name) == ["_id", "name", "age", "joined"] && page.columns.map(\.typeName) == ["ObjectId", "String", "Number", "Date"])
        #expect(page.rows[1] == [.text("c00000000000000000000002"), .text("Bob"), .null, .moment("2026-01-02T09:00:00Z")])
        #expect(server.finds[0].sort == #"{"name": -1}"# && server.finds[0].skip == 100 && server.finds[0].limit == 50 && server.finds[0].filter == nil)
        // The kinds seen in the page say how a filter's text is read.
        let filters = [GridFilter(.compare(column: "age", .greater, values: ["30"])), GridFilter(.compare(column: "joined", .less, values: ["2026-02-01"]))]
        #expect(try await browser.countRows(table: "customers", schema: nil, filters: filters) == 2)
        #expect(server.counts == [#"{"$and": [{"age": {"$gt": 30}}, {"joined": {"$lt": {"$date": "2026-02-01T00:00:00Z"}}}]}"#])
        #expect(try await browser.columnInfo(table: "customers", schema: nil).map(\.name) == ["_id", "age", "joined", "name"])
        server.documents = []
        let empty = try await browser.fetchPage(table: "customers", schema: nil, filters: [], sorts: [], limit: 50, offset: 0)
        #expect(empty.columns.map(\.name) == ["_id"] && empty.rows.isEmpty)
    }

    @Test("Commit sends the changes one after the other and says how far it came when one is refused")
    func committing() async throws {
        let server = FakeMongo()
        server.documents = [#"{"_id": 1, "name": "Ada"}"#, #"{"_id": 2, "name": "Bob"}"#]
        let browser = MongoBrowser(link: server)
        _ = try await browser.fetchPage(table: "people", schema: nil, filters: [], sorts: [], limit: 50, offset: 0)
        let edits = GridEditSet(keyIsPrimary: true, edits: [
            .update(key: [GridCell("_id", .number("1"))], changes: [GridCell("name", .text("Ada L."))]),
            .delete(key: [GridCell("_id", .number("2"))]),
            .insert(values: [GridCell("name", .text("Cy"))]),
        ])
        #expect(try browser.previewEdits(table: "people", schema: nil, edits: edits) == [
            #"db.people.updateOne({"_id": 1}, {"$set": {"name": "Ada L."}})"#, #"db.people.deleteOne({"_id": 2})"#, #"db.people.insertOne({"name": "Cy"})"#,
        ])
        try await browser.applyEdits(table: "people", schema: nil, edits: edits)
        #expect(server.commands.count == 3 && server.commands.allSatisfy { !$0.admin })
        // The second change finds no document: the first was made, the third is not sent.
        server.commands = []
        server.replies = [#"{"n": 1, "ok": 1.0}"#, #"{"n": 0, "ok": 1.0}"#]
        do {
            try await browser.applyEdits(table: "people", schema: nil, edits: edits)
            Issue.record("the commit went through")
        } catch {
            #expect(error.localizedDescription.contains("no longer there") && error.localizedDescription.contains("1 of the 3 changes were made"))
        }
        #expect(server.commands.count == 2)
    }

    @Test("The editor runs finds, counts, commands and the show helpers")
    func running() async {
        let server = FakeMongo()
        server.documents = (1...5).map { #"{"_id": \#($0), "n": \#($0)}"# }
        let runner = MongoRunner(link: server)
        let found = await runner.run(sql: "db.things.find({n: {$gt: 0}}).limit(4)", maxRows: 3)
        #expect(found.results[0].rows.count == 3 && found.results[0].truncated && server.finds[0].limit == 4)
        let all = await runner.run(sql: "db.things.find()", maxRows: 3)
        #expect(all.results[0].truncated && server.finds[1].limit == 4)
        let count = await runner.run(sql: "db.things.countDocuments()", maxRows: nil)
        #expect(count.results[0].columns.map(\.name) == ["count"] && count.results[0].rows == [[.number("5")]])
        let renamed = await runner.run(sql: #"db.things.renameCollection("stuff")"#, maxRows: nil)
        #expect(renamed.failure == nil && server.commands.last?.admin == true && server.commands.last?.json == #"{"renameCollection": "shop.things", "to": "shop.stuff"}"#)
        let written = await runner.run(sql: "db.things.insertOne({n: 9})", maxRows: nil)
        #expect(written.results[0].rowsAffected == 1)
        let names = await runner.run(sql: "show collections", maxRows: nil)
        #expect(names.results[0].rows == [[.text("customers")], [.text("orders")]])
        let databases = await runner.run(sql: "show dbs", maxRows: nil)
        #expect(databases.results[0].rows.count == 2)
        #expect(await runner.run(sql: "{noSuchCommand: 1}", maxRows: nil).failure == "no such command: 'noSuchCommand'")
        #expect(await runner.run(sql: "select 1", maxRows: nil).failure?.contains("db.collection.method") == true)
        await runner.cancelQuery()
        #expect(server.cancelled && runner.statementRanges(in: "db.a.find()\ndb.b.find()")?.count == 2)
    }

    @Test("In an editor on MongoDB, the current statement is the one the caret is in")
    @MainActor func editorStatements() {
        let model = QueryTabModel(runner: MongoRunner(link: FakeMongo()))
        model.text = "db.a.find()\ndb.b.aggregate([\n  {$limit: 1}\n])\n\ndb.c.find();"
        #expect(model.statements(for: .all).count == 3)
        model.selection = NSRange(location: 3, length: 0)
        #expect(model.statements(for: .current) == ["db.a.find()"])
        model.selection = NSRange(location: 32, length: 0)
        #expect(model.statements(for: .current) == ["db.b.aggregate([\n  {$limit: 1}\n])"])
        model.selection = NSRange(location: (model.text as NSString).length, length: 0)
        #expect(model.statements(for: .current) == ["db.c.find()"])
        model.selection = NSRange(location: 0, length: 11)
        #expect(model.statements(for: .current) == ["db.a.find()"])
    }
}
