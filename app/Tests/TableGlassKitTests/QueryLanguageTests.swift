import Foundation
import Testing
@testable import TableGlassKit

private struct NoServer: MongoCommanding {
    let databaseName = "shop"
    func find(collection: String, filter: String?, projection: String?, sort: String?, skip: Int, limit: Int) async throws -> [String] { [] }
    func count(collection: String, filter: String?) async throws -> Int { 0 }
    func command(_ json: String, admin: Bool) async throws -> String { "{}" }
    func collectionNames() async throws -> [String] { [] }
    func databaseNames() async throws -> [String] { [] }
    func cancel() {}
}

@Suite("Query tabs on Redis and MongoDB")
struct QueryLanguageTests {
    @Test("Safe mode tells a MongoDB read from a change")
    func mongoReads() {
        for text in [
            "db.customers.find({a: 1}).limit(3)", "db.customers.countDocuments()", "show collections", "db.customers.distinct('country')",
            "db.orders.aggregate([{$group: {_id: '$status'}}])", "db.customers.getIndexes()", "{ping: 1}", "db.stats()",
        ] {
            #expect(SafeGate.isReadOnly(text, language: .mongo), "\(text)")
        }
        for text in [
            "db.customers.insertOne({a: 1})", "db.customers.updateMany({}, {$set: {a: 1}})", "db.customers.deleteOne({a: 1})", "db.customers.drop()",
            "db.orders.aggregate([{$match: {}}, {$out: 'copy'}])", "db.customers.createIndex({a: 1})", "{dropDatabase: 1}", "db.customers.fly()", "select 1",
        ] {
            #expect(!SafeGate.isReadOnly(text, language: .mongo), "\(text)")
        }
        #expect(SafeGate.asks(.alert2, for: ["db.a.find()", "db.a.drop()"], language: .mongo))
        #expect(!SafeGate.asks(.safe2, for: ["db.a.find()", "show dbs"], language: .mongo))
        #expect(SafeGate.asks(.alert1, for: ["db.a.find()"], language: .mongo))
        #expect(!SafeGate.asks(.silent, for: ["db.a.drop()"], language: .mongo))
    }

    @Test("Safe mode tells a Redis read from a change")
    func redisReads() {
        for text in ["GET a", "hgetall user:1", "  SCAN 0 MATCH x*", "ttl a", "INFO", "JSON.GET doc"] {
            #expect(SafeGate.isReadOnly(text, language: .redis), "\(text)")
        }
        for text in ["SET a 1", "DEL a", "expire a 10", "FLUSHDB", "GETDEL a", ""] {
            #expect(!SafeGate.isReadOnly(text, language: .redis), "\(text)")
        }
        // SQL words mean nothing here, and the other way round.
        #expect(!SafeGate.isReadOnly("select 1", language: .redis))
        #expect(SafeGate.asks(.alert2, for: ["GET a"]))
        #expect(!SafeGate.asks(.alert2, for: ["GET a"], language: .redis))
    }

    @Test("A statement that changes everything is found in each language")
    func sweeps() {
        #expect(SafeGate.sweeps("delete from t", language: .sql) && !SafeGate.sweeps("delete from t where a = 1", language: .sql))
        #expect(SafeGate.sweeps("db.a.deleteMany({})", language: .mongo))
        #expect(SafeGate.sweeps("db.a.updateMany({}, {$set: {x: 1}})", language: .mongo))
        #expect(SafeGate.sweeps("db.a.remove({})", language: .mongo))
        #expect(!SafeGate.sweeps("db.a.deleteMany({x: 1})", language: .mongo))
        #expect(!SafeGate.sweeps("db.a.deleteOne({})", language: .mongo))
        #expect(!SafeGate.sweeps("db.a.updateOne({}, {$set: {x: 1}})", language: .mongo))
        #expect(!SafeGate.sweeps("db.a.find({})", language: .mongo))
        #expect(!SafeGate.sweeps("delete from t", language: .mongo))
        #expect(SafeGate.sweeps("FLUSHDB", language: .redis) && SafeGate.sweeps("flushall async", language: .redis))
        #expect(!SafeGate.sweeps("DEL a", language: .redis))
    }

    @Test("The warning speaks of rows, documents or keys")
    func words() {
        var prompt = SafePrompt(purpose: .send, statements: ["db.a.deleteMany({})"], needsPassword: false)
        prompt.withoutWhere = 1
        prompt.language = .mongo
        #expect(SafeWords.title(.mongo) == "Empty filter: every document is changed")
        #expect(SafeWords.warning(prompt) == "Its filter is empty: it changes or deletes every document of its collection.")
        #expect(SafeWords.question(prompt, connection: "Shop").contains("every document of its collection in Shop"))
        prompt.language = .redis
        #expect(SafeWords.title(.redis) == "Every key is deleted" && SafeWords.warning(prompt) == "It deletes every key.")
        prompt.language = .sql
        #expect(SafeWords.title(.sql) == "No WHERE: every row is changed" && SafeWords.warning(prompt).contains("no WHERE"))
    }

    @Test("Beautify leaves text that is not SQL alone")
    @MainActor func beautify() {
        let mongo = QueryTabModel(runner: MongoRunner(link: NoServer()))
        mongo.text = "db.orders.find({status: 'paid'})"
        #expect(!mongo.isSQL && !mongo.canExplain)
        #expect(mongo.placeholder.contains("db.orders.find") && QueryTabModel(runner: nil).placeholder.hasPrefix("Type SQL here"))
        mongo.perform(.beautify)
        mongo.perform(.uglify)
        #expect(mongo.editRequest == nil && mongo.text == "db.orders.find({status: 'paid'})")
        let sql = QueryTabModel(runner: nil)
        sql.text = "select a from t where b = 1"
        #expect(sql.isSQL)
        sql.perform(.beautify)
        #expect(sql.editRequest != nil)
    }
}
