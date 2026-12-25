import Foundation
import Testing
@testable import TableGlassKit

private final class Server: MongoCommanding, @unchecked Sendable {
    var documents: [String] = []
    var indexes = #"{"v": 2, "key": {"_id": 1}, "name": "_id_"}"#
    var commands: [String] = []
    var refuse: (String) -> String? = { _ in nil }
    let databaseName = "shop"

    func find(collection: String, filter: String?, projection: String?, sort: String?, skip: Int, limit: Int) async throws -> [String] { documents }
    func count(collection: String, filter: String?) async throws -> Int { documents.count }
    func command(_ json: String, admin: Bool) async throws -> String {
        if json.contains("listIndexes") { return #"{"cursor": {"firstBatch": [\#(indexes)]}, "ok": 1}"# }
        if let why = refuse(json) { throw ConnectionFailure(why) }
        commands.append((admin ? "admin " : "") + json)
        return #"{"n": 1, "ok": 1}"#
    }
    func collectionNames() async throws -> [String] { ["people", "orders"] }
    func databaseNames() async throws -> [String] { ["shop"] }
    func cancel() {}
}

@Suite("MongoDB structure")
@MainActor
struct MongoStructureTests {
    private static let indexes = [
        #"{"v": 2, "key": {"_id": 1}, "name": "_id_"}"#,
        #"{"v": 2, "key": {"email": 1, "born": -1}, "name": "mail", "unique": true, "sparse": true}"#,
        #"{"v": 2, "key": {"_fts": "text", "_ftsx": 1}, "name": "words", "weights": {"bio": 1, "title": 5}, "default_language": "english", "textIndexVersion": 3}"#,
        #"{"v": 2, "key": {"at": 1}, "name": "old", "expireAfterSeconds": 3600}"#,
    ].joined(separator: ", ")

    private func model() async -> (Server, StructureModel) {
        let server = Server()
        server.documents = [
            #"{"name": "Ada", "_id": 1, "age": 36}"#, #"{"_id": 2, "name": "Bob", "age": "old", "tags": []}"#, #"{"_id": 3, "name": null, "age": 5}"#,
        ]
        server.indexes = Self.indexes
        let model = StructureModel(table: "people", schema: nil, backend: MongoStructure(link: server))
        await model.load()
        return (server, model)
    }

    @Test("Fields come from the documents, with their types and how many have them")
    func fields() async {
        let (_, model) = await model()
        #expect(model.columnsAreFields && model.columnWord == "field" && model.error == nil)
        #expect(model.columns.map(\.name) == ["_id", "name", "age", "tags"])
        #expect(model.columns.map(\.dataType) == ["Number", "String", "Number, String", "Array"])
        #expect(model.columns.map(\.isNullable) == [false, true, false, true])
        #expect(model.columns.map { $0.original?.extra } == ["3 of 3", "3 of 3", "3 of 3", "1 of 3"])
        #expect(model.indexes.map(\.columnsText) == ["_id", "email,born DESC", "bio text,title text", "at"])
        #expect(model.indexes.map { $0.original?.method } == ["btree", "btree, sparse", "text", "btree, ttl 3600"])
        #expect(model.indexes[0].isPrimary && model.indexes[1].isUnique)
    }

    @Test("Fields are renamed, added and deleted in every document")
    func changeFields() async {
        let (server, model) = await model()
        model.columns[1].name = "full name"
        model.delete(model.columns[3])
        model.add()
        model.columns[4].name = "level"
        model.columns[4].dataType = "Number"
        model.columns[4].defaultText = "1"
        model.tableName = "persons"
        model.showPreview()
        let expected = [
            #"db.people.updateMany({"name": {"$exists": true}}, {"$rename": {"name": "full name"}})"#,
            #"db.people.updateMany({"level": {"$exists": false}}, {"$set": {"level": 1}})"#,
            #"db.people.updateMany({"tags": {"$exists": true}}, {"$unset": {"tags": ""}})"#,
            #"db.people.renameCollection("persons")"#,
        ]
        #expect(model.preview == expected)
        await model.commit()
        #expect(server.commands.count == 4 && server.commands[3] == #"admin {"renameCollection": "shop.people", "to": "shop.persons"}"#)
        #expect(server.commands[0].contains(#""multi": true"#))
    }

    @Test("What a collection cannot do is refused with a reason")
    func refusals() async {
        let (server, model) = await model()
        model.delete(model.columns[0])
        model.showPreview()
        #expect(model.preview == nil && model.problem?.contains("_id cannot be deleted") == true)
        model.discard()
        for (name, why) in [("a.b", "no dots"), ("$x", "no $"), ("", "needs a name")] {
            model.columns[1].name = name
            await model.commit()
            #expect(model.problem?.contains(why) == true, "\(name)")
        }
        model.discard()
        model.tableName = "system.x"
        model.showPreview()
        #expect(model.problem?.contains("not system.") == true && server.commands.isEmpty)
    }

    @Test("Indexes read and write directions, kinds and what else they had")
    func changeIndexes() async {
        let (server, model) = await model()
        model.section = .indexes
        model.indexes[1].columnsText = "email DESC, place 2dsphere"
        model.indexes[2].name = "text words"
        model.delete(model.indexes[3])
        model.add()
        #expect(model.indexes[4].name == "people_index")
        model.indexes[4].columnsText = "first name, age desc"
        model.showPreview()
        #expect(model.preview == [
            #"db.people.dropIndex("old")"#,
            #"db.people.dropIndex("mail")"#,
            #"db.people.createIndex({"email": -1, "place": "2dsphere"}, {"name": "mail", "unique": true, "sparse": true})"#,
            #"db.people.dropIndex("words")"#,
            #"db.people.createIndex({"bio": "text", "title": "text"}, {"name": "text words", "weights": {"bio": 1, "title": 5}, "default_language": "english"})"#,
            #"db.people.createIndex({"first name": 1, "age": -1}, {"name": "people_index"})"#,
        ])
        model.indexes[4].columnsText = ""
        model.preview = nil
        model.showPreview()
        #expect(model.preview == nil && model.problem?.contains("needs a field") == true && server.commands.isEmpty)
    }

    @Test("When the new form of an index is refused, the old one comes back")
    func indexUndo() async {
        let (server, model) = await model()
        model.section = .indexes
        model.indexes[1].columnsText = "age"
        server.refuse = { $0.contains(#""key": {"age": 1}"#) ? "duplicate key" : nil }
        await model.commit()
        #expect(model.problem?.contains("The old index is back") == true, "\(model.problem ?? "")")
        #expect(server.commands.count == 2 && server.commands[1].contains(#""key": {"email": 1, "born": -1}, "name": "mail", "unique": true, "sparse": true"#))
    }

    @Test("A collection is made with its indexes; it has no fields to add")
    func newCollection() async {
        let server = Server()
        let model = StructureModel(newTableIn: nil, backend: MongoStructure(link: server))
        model.add()
        #expect(model.columns.isEmpty && !model.canAdd)
        model.tableName = "log entries"
        model.section = .indexes
        model.add()
        model.indexes[0].columnsText = "at"
        model.showPreview()
        #expect(model.preview == [#"db.createCollection("log entries")"#, #"db.getCollection("log entries").createIndex({"at": 1}, {"name": "log entries_index"})"#])
        await model.commit()
        #expect(server.commands.first == #"{"create": "log entries"}"#)
    }

    @Test("Collections are dropped, emptied and copied")
    func items() async throws {
        let server = Server()
        server.indexes = Self.indexes
        let structure = MongoStructure(link: server)
        let item = SidebarItem(name: "people", kind: .table, group: "Collections")
        func request(_ action: ItemAction) -> ItemOperationRequest { ItemOperationRequest(item: item, action: action) }
        #expect(try structure.previewItemOperations([
            request(.delete(cascade: false, ignoreForeignKeys: false)), request(.truncate(cascade: false, restartIdentity: false)), request(.clone(name: "copy", withRows: true)),
        ]) == ["db.people.drop()", "db.people.deleteMany({})", #"db.people.aggregate([{"$match": {}}, {"$out": "copy"}])"#])
        await #expect(throws: ConnectionFailure.self) { try await structure.applyItemOperations([request(.clone(name: "orders", withRows: true))]) }
        #expect(server.commands.isEmpty)
        try await structure.applyItemOperations([request(.clone(name: "copy", withRows: false))])
        #expect(server.commands.count == 4 && server.commands[0] == #"{"create": "copy"}"# && server.commands[3].contains(#""expireAfterSeconds": 3600"#))
        #expect(structure.selectStatement(for: item) == "db.people.find({}).limit(100)")
    }

    // MARK: The shell

    private func command(_ statement: String) throws -> String {
        guard case .command(let json, _) = try MongoText.request(statement, database: "shop", rowLimit: 10) else { return "not a command" }
        return json
    }

    @Test("explain and hint")
    func plans() throws {
        #expect(try command("db.a.find({x: 1}).sort({x: -1}).limit(5).explain('executionStats')")
            == #"{"explain": {"find": "a", "filter": {"x": 1}, "sort": {"x": -1}, "limit": 5}, "verbosity": "executionStats"}"#)
        #expect(try command("db.a.explain().find({})") == #"{"explain": {"find": "a", "filter": {}}, "verbosity": "queryPlanner"}"#)
        #expect(try command("db.a.find({x: 1}).hint('x_1')") == #"{"find": "a", "filter": {"x": 1}, "hint": "x_1", "batchSize": 11}"#)
        #expect(try command("db.a.aggregate([{$match: {}}]).explain()") == #"{"explain": {"aggregate": "a", "pipeline": [{"$match": {}}], "cursor": {}}, "verbosity": "queryPlanner"}"#)
        #expect(try command("db.a.aggregate([], {allowDiskUse: true})") == #"{"aggregate": "a", "pipeline": [], "cursor": {"batchSize": 11}, "allowDiskUse": true}"#)
        #expect(try command("db.a.explain(true).deleteMany({x: 1})").contains("allPlansExecution"))
        #expect(throws: ConnectionFailure.self) { try MongoText.request("db.a.explain().drop()", database: "shop", rowLimit: nil) }
        #expect(throws: ConnectionFailure.self) { try MongoText.request("db.a.find().explain('fast')", database: "shop", rowLimit: nil) }
    }

    @Test("Users, indexes and the small helpers")
    func helpers() throws {
        #expect(try command("db.createUser({user: 'ada', pwd: 'x', roles: ['read']})") == #"{"createUser": "ada", "pwd": "x", "roles": ["read"]}"#)
        #expect(try command("db.dropUser('ada')") == #"{"dropUser": "ada"}"#)
        #expect(try command("db.a.createIndexes([{x: 1}, {y: -1}])") == #"{"createIndexes": "a", "indexes": [{"key": {"x": 1}, "name": "x_1"}, {"key": {"y": -1}, "name": "y_-1"}]}"#)
        #expect(try command("db.a.dropIndexes()") == #"{"dropIndexes": "a", "index": "*"}"#)
        #expect(try MongoText.request("use other;", database: "shop", rowLimit: nil) == .use("other"))
        #expect(try MongoText.request("print('a', 1)", database: "shop", rowLimit: nil) == .output("a 1"))
        #expect(try MongoText.request("printjson({a: 1})", database: "shop", rowLimit: nil) == .output("{\n  \"a\": 1\n}"))
    }

    @Test("bulkWrite sends its entries one after the other")
    func bulk() async throws {
        let server = Server()
        let text = "db.a.bulkWrite([{insertOne: {document: {x: 1}}}, {updateMany: {filter: {}, update: {$set: {y: 2}}}}, {replaceOne: {filter: {x: 1}, replacement: {x: 3}, upsert: true}}, {deleteOne: {filter: {x: 3}}}])"
        let outcome = await MongoRunner(link: server).run(sql: text, maxRows: nil)
        #expect(outcome.failure == nil && outcome.results.first?.rowsAffected == 4 && server.commands.count == 4)
        // Safe mode takes it as the write it is.
        #expect(!SafeGate.isReadOnly(text, language: .mongo) && SafeGate.sweeps(text, language: .mongo))
        #expect(SafeGate.isReadOnly("db.a.find().explain()", language: .mongo) && SafeGate.isReadOnly("use x", language: .mongo))
        server.refuse = { $0.contains("delete") ? "not allowed" : nil }
        #expect(await MongoRunner(link: server).run(sql: text, maxRows: nil).failure?.contains("Entry 4 of 4: not allowed The 3 before it were made") == true)
        for wrong in ["db.a.bulkWrite([])", "db.a.bulkWrite([{fly: {}}])", "db.a.bulkWrite([{updateOne: {filter: {}, update: {x: 1}}}])", "db.a.bulkWrite([{deleteMany: {}}])"] {
            #expect(throws: ConnectionFailure.self, "\(wrong)") { try MongoText.request(wrong, database: "shop", rowLimit: nil) }
        }
    }
}
