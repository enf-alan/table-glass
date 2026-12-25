import AppKit
import Foundation
import Testing
@testable import TableGlassKit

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

private final class FakeRedis: RedisCommanding, @unchecked Sendable {
    var keys: [RedisKey]
    var answers: [String: RedisValue] = [:]
    var sent: [[String]] = []
    var transactions: [[[String]]] = []
    var existing: Set<String> = []
    var scans = 0
    var cancelled = false

    init(_ keys: [RedisKey]) {
        self.keys = keys
    }

    func send(_ words: [String]) async throws -> RedisValue {
        sent.append(words)
        if words.first == "EXISTS" { return .int(existing.contains(words[1]) ? 1 : 0) }
        if words.first == "NOPE" { throw ConnectionFailure("ERR unknown command 'NOPE'") }
        return answers[words.joined(separator: " ")] ?? .null
    }

    func scan(cursor: UInt64, pattern: String?, type: String?) async throws -> (keys: [RedisKey], next: UInt64) {
        scans += 1
        // Two steps, to see that the browser goes on until the cursor is 0.
        let matching = keys.filter { key in
            (pattern.map { RedisText.matches(key.name, glob: $0) } ?? true) && (type.map { $0 == key.type } ?? true)
        }
        let half = (matching.count + 1) / 2
        return cursor == 0 ? (Array(matching.prefix(half)), matching.count > half ? 7 : 0) : (Array(matching.dropFirst(half)), 0)
    }

    func transact(_ commands: [[String]]) async throws -> [RedisValue] {
        transactions.append(commands)
        return commands.map { $0.first == "RENAMENX" && existing.contains($0[2]) ? .int(0) : .status("OK") }
    }

    func cancel() {
        cancelled = true
    }
}

@Suite("Json and Tree views")
@MainActor
struct DocumentViewTests {
    typealias Place = DocumentViewModel.Place

    private func people(_ documents: [String] = [
        #"{"_id": {"$oid": "c00000000000000000000001"}, "name": "Ada", "age": {"$numberLong": "36"}, "tags": ["a", "b"], "home": {"city": "London"}}"#,
        #"{"_id": {"$oid": "c00000000000000000000002"}, "name": "Bob", "nick": null}"#,
    ]) async throws -> (FakeMongo, TableGridModel, DocumentViewModel) {
        let server = FakeMongo()
        server.documents = documents
        let grid = TableGridModel(table: "people", schema: nil, browser: MongoBrowser(link: server))
        await grid.load()
        let view = try #require(grid.documentView)
        view.pause = .seconds(60)
        return (server, grid, view)
    }

    private func statements(_ grid: TableGridModel) -> [String] {
        grid.preview = nil
        grid.previewChanges()
        return grid.preview ?? []
    }

    @Test("Values are found and changed by their path")
    func paths() throws {
        let value = try JSONValue(parsing: #"{"a": [1, {"b": 2}], "c": {}}"#)
        #expect(value[[.key("a"), .place(1), .key("b")]] == .number("2"))
        #expect(value[[.key("a"), .place(9)]] == nil && value[[.key("c"), .place(0)]] == nil)
        #expect(value.changing([.key("a"), .place(1), .key("b")]) { _ in .null }?.text == #"{"a": [1, {"b": null}], "c": {}}"#)
        #expect(value.changing([.key("a"), .place(0)]) { _ in nil }?.text == #"{"a": [{"b": 2}], "c": {}}"#)
        #expect(value.changing([.key("x")]) { _ in nil } == value)
        #expect(value.prettyText == "{\n  \"a\": [\n    1,\n    {\n      \"b\": 2\n    }\n  ],\n  \"c\": {}\n}")
        #expect(try JSONValue(parsing: #"{"_id": {"$oid": "c00000000000000000000001"}}"#).prettyText == "{\n  \"_id\": {\"$oid\": \"c00000000000000000000001\"}\n}")
    }

    @Test("The special values of MongoDB are one value each")
    func wrappers() throws {
        let value = try JSONValue(parsing: #"{"b": BinData(0, "AQID"), "r": /^a/i, "t": Timestamp(5, 1), "u": UUID("3b241101-e2bb-4255-8caf-4136c566a962"), "n": NumberLong(5), "d": ISODate("2026-01-31T09:00:00Z"), "o": {"$x": 1}}"#)
        #expect(value.prettyText.components(separatedBy: "\n").count == 11)
        #expect(value.fields?.map { DocumentViewModel.kindName($0.value) } == ["Binary", "Regex", "Timestamp", "UUID", "Long", "Date", "Object"])
        #expect(value["o"]?.leafText == nil && value["n"]?.leafText == "5")
    }

    @Test("A changed document becomes the smallest change of its row")
    func editing() async throws {
        let (server, grid, view) = try await people()
        view.show(.json)
        #expect(view.text(row: 1).contains("\"nick\": null") && !view.text(row: 1).contains("age"))
        view.type(#"{"_id": ObjectId("c00000000000000000000001"), "name": "Ada L.", "age": 37, "tags": ["a"], "born": 1815}"#, row: 0)
        // It counts as a change at once, and Commit does not wait for the pause.
        #expect(grid.hasChanges && grid.changeCount == 1 && grid.changedCells.isEmpty)
        #expect(statements(grid) == [
            #"db.people.updateOne({"_id": {"$oid": "c00000000000000000000001"}}, {"$set": {"name": "Ada L.", "age": 37, "tags": ["a"], "born": 1815}, "$unset": {"home": ""}})"#,
        ])
        #expect(grid.columns.map(\.name) == ["_id", "name", "age", "tags", "home", "nick", "born"])
        // The text stays as it was typed; undo brings the old document back.
        #expect(view.text(row: 0).hasPrefix(#"{"_id": ObjectId("#))
        grid.undo()
        #expect(!grid.hasChanges && view.text(row: 0).contains("London"))
        grid.redo()
        await grid.commitChanges()
        #expect(server.commands.count == 1 && !grid.hasChanges)
        #expect(grid.columns.map(\.name) == ["_id", "name", "age", "tags", "home", "nick"])
    }

    @Test("A field that is NULL is another thing than one that is not there, and a number another than its text")
    func exactValues() async throws {
        let (_, grid, view) = try await people()
        view.show(.json)
        view.type(#"{"_id": ObjectId("c00000000000000000000002"), "name": 5, "age": null}"#, row: 1)
        #expect(statements(grid) == [#"db.people.updateOne({"_id": {"$oid": "c00000000000000000000002"}}, {"$set": {"name": 5, "age": null}, "$unset": {"nick": ""}})"#])
        view.type(#"{"_id": ObjectId("c00000000000000000000002"), "name": "Bob", "nick": null}"#, row: 1)
        #expect(statements(grid).isEmpty && !grid.hasChanges)
    }

    @Test("A text that is no document marks its box and is not committed")
    func refusals() async throws {
        let (server, grid, view) = try await people()
        view.show(.json)
        for (text, why) in [
            (#"{"name": "#, "text ends"), ("[1]", "object"), (#"{"_id": 1, "name": "x"}"#, "_id"),
            (#"{"_id": ObjectId("c00000000000000000000001"), "a": 1, "a": 2}"#, "twice"), (#"{"_id": ObjectId("c00000000000000000000001"), "a.b": 1}"#, "a.b"),
        ] {
            view.type(text, row: 0)
            await grid.commitChanges()
            #expect(view.problem(row: 0)?.contains(why) == true, "\(text): \(view.problem(row: 0) ?? "nil")")
            #expect(grid.editProblem?.hasPrefix("Row 1 is not saved") == true)
            #expect(view.text(row: 0) == text && grid.changedCells.isEmpty && grid.hasChanges)
        }
        #expect(server.commands.isEmpty)
        grid.discardChanges()
        #expect(!grid.hasChanges && view.problem(row: 0) == nil && view.text(row: 0).contains("London"))
    }

    @Test("The row takes the text a moment after the last key")
    func pausing() async throws {
        let (_, grid, view) = try await people()
        view.pause = .milliseconds(20)
        view.show(.json)
        view.type(#"{"_id": ObjectId("c00000000000000000000002")"#, row: 1)
        view.type(#"{"_id": ObjectId("c00000000000000000000002"), "name": "Rob", "nick": null}"#, row: 1)
        for _ in 0..<100 where grid.changedCells.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        #expect(grid.changedCells == [1: [1: .text("Rob")]] && view.problem(row: 1) == nil)
    }

    @Test("Documents are added, copied and deleted")
    func rows() async throws {
        let (_, grid, view) = try await people()
        view.show(.json)
        view.addRow()
        #expect(view.text(row: 2) == "{}" && view.caretRequest?.row == 2)
        view.type(#"{"name": "Cy", "score": 1.5}"#, row: 2)
        #expect(statements(grid) == [#"db.people.insertOne({"name": "Cy", "score": 1.5})"#])
        grid.selectedRows = [1, 2]
        #expect(grid.documentsText(rows: [1, 2]).hasPrefix("[\n  {\n    \"_id\""))
        // A copy has no fields the document does not have.
        grid.selectedRows = [1]
        grid.duplicateSelectedRows()
        #expect(statements(grid).last == #"db.people.insertOne({"name": "Bob", "nick": null})"#)
        grid.selectedRows = [2, 3]
        view.deleteSelectedRows()
        grid.selectedRows = [0]
        view.deleteSelectedRows()
        #expect(statements(grid) == [#"db.people.deleteOne({"_id": {"$oid": "c00000000000000000000001"}})"#])
    }

    @Test("The tree opens, moves, changes, adds and takes away")
    func tree() async throws {
        let (_, grid, view) = try await people()
        view.show(.tree)
        #expect(view.lines.map(\.name) == ["1", "2"] && !view.allOpen)
        view.move(.down)
        view.move(.right)
        #expect(view.lines.map(\.name) == ["1", "_id", "name", "age", "tags", "home", "2"])
        view.setAllOpen(true)
        #expect(view.lines.count == 13 && view.allOpen)
        let city = Place(row: 0, path: [.key("home"), .key("city")])
        view.selection = city
        view.typeValue("Paris", at: city)
        let age = Place(row: 0, path: [.key("age")])
        #expect(view.setText("old", at: age)?.contains("whole number") == true && view.setText("40", at: age) == nil)
        #expect(view.rename(city, to: "town") == nil && view.selection == Place(row: 0, path: [.key("home"), .key("town")]))
        view.add(at: Place(row: 0, path: [.key("tags")]))
        #expect(view.selection == Place(row: 0, path: [.key("tags"), .place(2)]))
        view.setKind(.bool, at: view.selection!)
        view.remove(Place(row: 0, path: [.key("name")]))
        #expect(statements(grid) == [
            #"db.people.updateOne({"_id": {"$oid": "c00000000000000000000001"}}, {"$set": {"age": {"$numberLong": "40"}, "tags": ["a", "b", false], "home": {"town": "Paris"}}, "$unset": {"name": ""}})"#,
        ])
        // The _id stays, and a name that is taken is refused.
        view.remove(Place(row: 0, path: [.key("_id")]))
        #expect(grid.editProblem?.contains("_id") == true)
        view.add(at: Place(row: 1, path: []))
        #expect(view.rename(Place(row: 1, path: [.key("field")]), to: "name")?.contains("already") == true)
        view.selection = Place(row: 1, path: [])
        view.deleteSelection()
        #expect(grid.rowState(1) == .deleted)
    }

    @Test("Search finds names and values, and opens the tree there")
    func searching() async throws {
        let (_, grid, view) = try await people()
        view.show(.tree)
        view.find.text = "lond"
        #expect(view.matches.map(\.place) == [Place(row: 0, path: [.key("home"), .key("city")])])
        #expect(view.selection == view.matches[0].place && view.lines.contains { $0.name == "city" })
        view.find.text = "name"
        #expect(view.matches.count == 2)
        view.step(by: 1)
        #expect(grid.selectedRows == [1] && view.current == 1)
        view.step(by: 1)
        #expect(view.current == 0)
        view.show(.json)
        #expect(view.matches.count == 2 && (view.text(row: 0) as NSString).substring(with: view.matches[0].range) == "name")
        view.find.text = "nothing here"
        #expect(view.matches.isEmpty)
    }

    @Test("A Redis row keeps its fields")
    func redis() async throws {
        let server = FakeRedis([RedisKey(name: "h", type: "hash", ttl: 60), RedisKey(name: "s", type: "string")])
        server.answers["HGETALL h"] = .array([.text("a"), .text("1"), .text("b"), .text("x")])
        server.answers["GET s"] = .text("one")
        let grid = TableGridModel(table: "All keys", schema: nil, browser: RedisBrowser(link: server))
        await grid.load()
        let view = try #require(grid.documentView)
        view.pause = .seconds(60)
        view.show(.json)
        #expect(grid.document(row: 0)?.text == #"{"key": "h", "value": {"a": 1, "b": "x"}, "type": "hash", "ttl": 60}"#)
        view.type(#"{"key": "h", "value": {"a": 1}, "type": "hash"}"#, row: 0)
        #expect(statements(grid).isEmpty && view.problem(row: 0)?.contains("None can be added or taken away") == true)
        view.type(#"{"key": "h", "value": {"a": 2}, "type": "hash", "ttl": 60}"#, row: 0)
        let sent = statements(grid)
        #expect(sent.count == 2 && sent.contains { $0.contains("HDEL") } && sent.contains { $0.contains("HSET") }, "\(sent)")
        view.show(.tree)
        view.remove(Place(row: 1, path: [.key("ttl")]))
        #expect(grid.editProblem?.contains("fixed") == true && !view.canAdd(at: Place(row: 1, path: [])))
        #expect(view.canAdd(at: Place(row: 0, path: [.key("value")])) && !view.kinds.contains(.objectId))
        view.addRow()
        let new = 2
        #expect(view.setText("n", at: Place(row: new, path: [.key("key")])) == nil && view.setText("5", at: Place(row: new, path: [.key("value")])) == nil)
        #expect(statements(grid).contains("SET n 5"))
    }

    @Test("A table of a SQL database has no such views")
    func tables() {
        let grid = TableGridModel(table: "t", schema: nil, browser: ResultRows(columns: [], rows: []))
        #expect(grid.documentView == nil && grid.shownRows == .data)
    }
}
