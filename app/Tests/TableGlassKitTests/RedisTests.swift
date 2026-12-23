import Foundation
import Testing
@testable import TableGlassKit

/// A server in memory: enough of Redis for the key grid.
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

@Suite("Redis and Valkey")
struct RedisTests {
    private func compare(_ column: String, _ op: GridFilterOperator, _ value: String) -> GridFilter {
        GridFilter(.compare(column: column, op, values: [value]))
    }

    private func update(_ key: String, _ changes: [GridCell]) -> GridEdit {
        .update(key: [GridCell("key", .text(key))], changes: changes)
    }

    @Test("A command line quotes the words that need it")
    func lines() {
        #expect(RedisText.line(["SET", "user:1", "Ada"]) == "SET user:1 Ada")
        #expect(RedisText.line(["SET", "k", "two words"]) == "SET k \"two words\"")
        #expect(RedisText.line(["SET", "k", ""]) == "SET k \"\"")
        #expect(RedisText.line(["SET", "k", "say \"hi\"\n\\"]) == "SET k \"say \\\"hi\\\"\\n\\\\\"")
        let text = "# setup\nSET a 1;\n\n  -- note\nGET a\n// done\n"
        #expect(RedisText.commandLines(in: text) == ["SET a 1", "GET a"])
        #expect(RedisText.commandLine(at: 10, in: text) == "SET a 1")
        #expect(RedisText.commandLine(at: 2, in: text) == nil)
        #expect(RedisText.commandLine(at: 999, in: "PING") == "PING")
    }

    @Test("The value cell shows each type: text, or JSON for the kinds that hold many")
    func cells() {
        #expect(RedisText.cell(type: "string", answer: .text("hello")) == .text("hello"))
        #expect(RedisText.cell(type: "string", answer: .bytes(Data([0, 255]))) == .binary(Data([0, 255])))
        let hash = RedisValue.array([.text("name"), .text("Ada"), .text("visits"), .text("17"), .text("zip"), .text("0123")])
        #expect(RedisText.cell(type: "hash", answer: hash) == .json(#"{"name": "Ada", "visits": 17, "zip": "0123"}"#))
        #expect(RedisText.cell(type: "list", answer: .array([.text("b"), .text("a"), .text("1.5")])) == .json(#"["b", "a", 1.5]"#))
        #expect(RedisText.cell(type: "set", answer: .array([.text("b"), .text("a")])) == .json(#"["a", "b"]"#))
        // Sorted sets come flat from older servers and as pairs from newer ones.
        let flat = RedisValue.array([.text("dave"), .text("-1"), .text("bob"), .text("85.5")])
        let pairs = RedisValue.array([.array([.text("dave"), .double(-1)]), .array([.text("bob"), .double(85.5)])])
        #expect(RedisText.cell(type: "zset", answer: flat) == .json(#"{"dave": -1, "bob": 85.5}"#))
        #expect(RedisText.cell(type: "zset", answer: pairs) == .json(#"{"dave": -1, "bob": 85.5}"#))
        let stream = RedisValue.array([.array([.text("1-0"), .array([.text("type"), .text("signup"), .text("user"), .text("1")])])])
        #expect(RedisText.cell(type: "stream", answer: stream) == .json(#"[{"id": "1-0", "type": "signup", "user": 1}]"#))
        #expect(RedisText.cell(type: RedisText.jsonType, answer: .text(#"{"a":1}"#)) == .json(#"{"a":1}"#))
        #expect(RedisText.cell(type: "unknown", answer: .text("x")) == .null)
        #expect(RedisText.readCommand(key: "k", type: "zset") == ["ZRANGE", "k", "0", "-1", "WITHSCORES"])
        #expect(RedisText.readCommand(key: "k", type: "none") == nil)
    }

    @Test("An answer in the editor is laid out by its shape")
    func answers() {
        let one = RedisText.result(of: .status("PONG"), command: "PING")
        #expect(one.columns.map(\.name) == ["result"] && one.rows == [[.text("PONG")]])
        #expect(RedisText.result(of: .null, command: "GET x").rows == [[.null]])
        #expect(RedisText.result(of: .int(3), command: "DEL a b c").rows == [[.number("3")]])
        let hash = RedisText.result(of: .array([.text("a"), .text("1"), .text("b"), .text("2")]), command: "hgetall h")
        #expect(hash.columns.map(\.name) == ["field", "value"] && hash.rows == [[.text("a"), .text("1")], [.text("b"), .text("2")]])
        let scores = RedisText.result(of: .array([.text("a"), .text("1")]), command: "ZRANGE z 0 -1 WITHSCORES")
        #expect(scores.columns.map(\.name) == ["member", "score"])
        let list = RedisText.result(of: .array([.text("a"), .null, .array([.int(1), .text("x")])]), command: "LRANGE l 0 -1")
        #expect(list.columns.map(\.name) == ["#", "value"])
        #expect(list.rows == [[.number("1"), .text("a")], [.number("2"), .null], [.number("3"), .json(#"[1, "x"]"#)]])
        #expect(RedisText.result(of: .array([]), command: "KEYS nothing*").rows.isEmpty)
    }

    @Test("Keys are found by key and by type; other filters are refused with the reason")
    func queries() throws {
        let keys = [RedisKey(name: "user:1", type: "hash"), RedisKey(name: "user:2", type: "string"), RedisKey(name: "job[1]", type: "list")]
        func found(_ table: String, _ filters: [GridFilter]) throws -> [String] {
            let query = try RedisText.query(table: table, filters: filters)
            return keys.filter { key in (query.pattern.map { RedisText.matches(key.name, glob: $0) } ?? true) && query.keep(key) }.map(\.name)
        }
        #expect(try RedisText.query(table: RedisText.allKeys, filters: []).pattern == nil)
        #expect(try RedisText.query(table: "user:*", filters: []).pattern == "user:*")
        #expect(try found("user:*", []) == ["user:1", "user:2"])
        #expect(try found(RedisText.allKeys, [compare("key", .equal, "job[1]")]) == ["job[1]"])
        #expect(try RedisText.query(table: RedisText.allKeys, filters: [compare("key", .equal, "job[1]")]).pattern == "job\\[1\\]")
        #expect(try found(RedisText.allKeys, [compare("key", .notEqual, "user:1")]) == ["user:2", "job[1]"])
        #expect(try found(RedisText.allKeys, [compare("key", .contains, "ser")]) == ["user:1", "user:2"])
        #expect(try found(RedisText.allKeys, [compare("key", .hasPrefix, "job")]) == ["job[1]"])
        #expect(try found(RedisText.allKeys, [compare("key", .hasSuffix, ":2")]) == ["user:2"])
        #expect(try found(RedisText.allKeys, [compare("key", .like, "user:_")]) == ["user:1", "user:2"])
        #expect(try found(RedisText.allKeys, [compare("key", .like, "%:2")]) == ["user:2"])
        #expect(try found("user:*", [compare("type", .equal, "HASH")]) == ["user:1"])
        #expect(try RedisText.query(table: "user:*", filters: [compare("type", .equal, "hash")]).type == "hash")
        #expect(try found(RedisText.allKeys, [compare("type", .inList, "hash, 'list'")]) == ["user:1", "job[1]"])
        #expect(try found(RedisText.allKeys, [compare("type", .notEqual, "hash"), compare("key", .contains, "user")]) == ["user:2"])
        #expect(try found(RedisText.allKeys, [GridFilter(.rawSQL(" user:? "))]) == ["user:1", "user:2"])
        #expect(throws: ConnectionFailure.self) { try RedisText.query(table: "user:*", filters: [self.compare("value", .equal, "x")]) }
        #expect(throws: ConnectionFailure.self) { try RedisText.query(table: "user:*", filters: [self.compare("key", .greater, "x")]) }
        #expect(try RedisText.query(table: "a", filters: []).id != RedisText.query(table: "a", filters: [compare("type", .equal, "set")]).id)
        #expect(RedisText.matches("a-c", glob: "a[^b]c") && !RedisText.matches("abc", glob: "a[^b]c") && RedisText.matches("a*c", glob: "a\\*c") && !RedisText.matches("abc", glob: "a\\*c"))
    }

    @Test("The sidebar lists every key and the prefixes that several keys share; keys sort as asked")
    func groupsAndOrder() {
        #expect(RedisText.groups(of: ["user:1", "user:2", "greeting", "job:1", ":odd", "bulk:1", "bulk:2", "a*b:1", "a*b:2"]) == ["All keys", "a\\*b:*", "bulk:*", "user:*"])
        #expect(RedisText.groups(of: []) == ["All keys"])
        let keys = [RedisKey(name: "b10", type: "string", ttl: 50), RedisKey(name: "b2", type: "hash"), RedisKey(name: "a", type: "string", ttl: 9)]
        #expect(RedisText.sorted(keys, by: []).map(\.name) == ["a", "b2", "b10"])
        #expect(RedisText.sorted(keys, by: [GridSort(column: "ttl", descending: true)]).map(\.name) == ["b10", "a", "b2"])
        #expect(RedisText.sorted(keys, by: [GridSort(column: "type", descending: false), GridSort(column: "key", descending: true)]).map(\.name) == ["b2", "b10", "a"])
        // A sort on the value is not possible and leaves the keys in key order.
        #expect(RedisText.sorted(keys, by: [GridSort(column: "value", descending: true)]).map(\.name) == ["a", "b2", "b10"])
    }

    @Test("Edits become commands that change as little as possible")
    func plans() throws {
        let known = [
            "s": RedisRow(type: "string", value: "one", ttl: 90),
            "h": RedisRow(type: "hash", value: #"{"a": 1, "b": 2}"#),
            "l": RedisRow(type: "list", value: #"["x", "y"]"#, ttl: 60),
            "set": RedisRow(type: "set", value: #"["m1", "m2"]"#),
            "z": RedisRow(type: "zset", value: #"{"a": 1, "b": 2}"#),
            "j": RedisRow(type: RedisText.jsonType, value: #"{"a":1}"#),
            "x": RedisRow(type: "stream", value: "[]"),
        ]
        func commands(_ edit: GridEdit) throws -> [String] {
            try RedisText.plan(for: GridEditSet(keyIsPrimary: true, edits: [edit]), known: known).commands.map(RedisText.line)
        }
        func value(_ key: String, _ text: String) -> GridEdit { update(key, [GridCell("value", .text(text))]) }
        #expect(try commands(value("s", "two words")) == [#"SET s "two words" KEEPTTL"#])
        #expect(try commands(value("h", #"{"a": 1, "c": "new"}"#)) == ["HSET h c new", "HDEL h b"])
        #expect(try commands(value("h", #"{"a": 1, "b": 2}"#)).isEmpty)
        #expect(try commands(value("l", #"["x", "Y", "z"]"#)) == ["LSET l 1 Y", "RPUSH l z"])
        // A shorter list is written anew, and its time to live put back.
        #expect(try commands(value("l", #"["y"]"#)) == ["DEL l", "RPUSH l y", "EXPIRE l 60"])
        #expect(try commands(value("set", #"["m1", "m3"]"#)) == ["SADD set m3", "SREM set m2"])
        #expect(try commands(value("z", #"{"a": 5, "b": 2}"#)) == ["ZADD z 5 a"])
        #expect(try commands(value("z", #"{"b": 2}"#)) == ["ZREM z a"])
        #expect(try commands(value("j", #"{"a": 2}"#)) == [#"JSON.SET j $ "{\"a\": 2}""#])
        #expect(try commands(update("s", [GridCell("ttl", .number("600"))])) == ["EXPIRE s 600"])
        #expect(try commands(update("s", [GridCell("ttl", .number("-1"))])) == ["PERSIST s"])
        #expect(try commands(update("s", [GridCell("ttl", .null)])) == ["PERSIST s"])
        // The rename comes last, after the changes to the old name.
        #expect(try commands(update("s", [GridCell("key", .text("s2")), GridCell("value", .text("v"))])) == ["SET s v KEEPTTL", "RENAMENX s s2"])
        #expect(try commands(.delete(key: [GridCell("key", .text("h"))])) == ["DEL h"])

        for (edit, words) in [
            (value("h", "not json"), "JSON object"), (value("h", "{}"), "cannot be empty"), (value("h", #"{"a": [1]}"#), "text or a number"),
            (value("z", #"{"a": "high"}"#), "must be a number"), (value("set", "{}"), "JSON array"), (value("j", "{"), "not valid JSON"),
            (value("x", "[]"), "XADD"), (value("gone", "v"), "Reload"), (update("s", [GridCell("value", .null)]), "NULL"),
            (update("s", [GridCell("type", .text("hash"))]), "cannot be changed"), (update("s", [GridCell("ttl", .text("soon"))]), "number of seconds"),
            (update("s", [GridCell("ttl", .number("0"))]), "number of seconds"), (update("s", [GridCell("key", .text(""))]), "needs a name"),
        ] {
            do {
                _ = try commands(edit)
                Issue.record("no refusal for \(edit)")
            } catch {
                #expect(error.localizedDescription.contains(words), "\(error.localizedDescription)")
            }
        }
    }

    @Test("A new key takes its type from the type column, a string when none is given")
    func inserts() throws {
        func plan(_ cells: [GridCell]) throws -> RedisPlan {
            try RedisText.plan(for: GridEditSet(keyIsPrimary: true, edits: [.insert(values: cells)]), known: [:])
        }
        let plain = try plan([GridCell("key", .text("k")), GridCell("value", .text("v"))])
        #expect(plain.commands == [["SET", "k", "v"]] && plain.mustNotExist == ["k"])
        #expect(try plan([GridCell("key", .text("k"))]).commands == [["SET", "k", ""]])
        let hash = try plan([GridCell("key", .text("h")), GridCell("type", .text("Hash")), GridCell("value", .text(#"{"b": 2, "a": "x y"}"#)), GridCell("ttl", .number("300"))])
        #expect(hash.commands == [["HSET", "h", "a", "x y", "b", "2"], ["EXPIRE", "h", "300"]])
        #expect(try plan([GridCell("key", .text("l")), GridCell("type", .text("list")), GridCell("value", .text("[1, \"a\"]"))]).commands == [["RPUSH", "l", "1", "a"]])
        #expect(try plan([GridCell("key", .text("s")), GridCell("type", .text("set")), GridCell("value", .text("[\"a\"]")), GridCell("ttl", .number("-1"))]).commands == [["SADD", "s", "a"]])
        #expect(try plan([GridCell("key", .text("z")), GridCell("type", .text("sorted set")), GridCell("value", .text("{\"a\": 1.5}"))]).commands == [["ZADD", "z", "1.5", "a"]])
        #expect(try plan([GridCell("key", .text("j")), GridCell("type", .text("json")), GridCell("value", .text("[1]"))]).commands == [["JSON.SET", "j", "$", "[1]"]])
        for (cells, words) in [
            ([GridCell("value", .text("v"))], "needs a name"), ([GridCell("key", .text(""))], "needs a name"),
            ([GridCell("key", .text("k")), GridCell("type", .text("stream"))], "XADD"), ([GridCell("key", .text("k")), GridCell("type", .text("tree"))], "string, hash"),
            ([GridCell("key", .text("k")), GridCell("type", .text("hash"))], "cannot be empty"),
        ] {
            do {
                _ = try plan(cells)
                Issue.record("no refusal for \(cells)")
            } catch {
                #expect(error.localizedDescription.contains(words), "\(error.localizedDescription)")
            }
        }
    }

    @Test("The grid reads the keys step by step, a page of values at a time, and counts from the same scan")
    func browsing() async throws {
        let server = FakeRedis((1...7).map { RedisKey(name: "user:\($0)", type: $0 == 3 ? "hash" : "string", ttl: $0 == 2 ? 120 : nil) } + [RedisKey(name: "other", type: "string")])
        for n in 1...7 where n != 3 { server.answers["GET user:\(n)"] = .text("value \(n)") }
        server.answers["HGETALL user:3"] = .array([.text("a"), .text("1")])
        let browser = RedisBrowser(link: server)
        let page = try await browser.fetchPage(table: "user:*", schema: nil, filters: [], sorts: [], limit: 3, offset: 0)
        #expect(page.columns.map(\.name) == ["key", "value", "type", "ttl"])
        #expect(page.rows == [
            [.text("user:1"), .text("value 1"), .text("string"), .number("-1")],
            [.text("user:2"), .text("value 2"), .text("string"), .number("120")],
            [.text("user:3"), .json(#"{"a": 1}"#), .text("hash"), .number("-1")],
        ])
        #expect(server.scans == 2)
        #expect(try await browser.countRows(table: "user:*", schema: nil, filters: []) == 7)
        // The next page and the count go on in the list that was read.
        let next = try await browser.fetchPage(table: "user:*", schema: nil, filters: [], sorts: [], limit: 3, offset: 6)
        #expect(next.rows.map { $0[0] } == [.text("user:7")] && server.scans == 2)
        // The first page reads the keys anew.
        _ = try await browser.fetchPage(table: "user:*", schema: nil, filters: [], sorts: [GridSort(column: "key", descending: true)], limit: 1, offset: 0)
        #expect(server.scans == 4)
        #expect(try await browser.countRows(table: "All keys", schema: nil, filters: [GridFilter(.compare(column: "type", .equal, values: ["hash"]))]) == 1)
        #expect(try await browser.allNames().count == 8)
        #expect(try await browser.columnInfo(table: "x", schema: nil).filter(\.isPrimaryKey).map(\.name) == ["key"])
    }

    @Test("Commit checks that new names are free, then sends one transaction")
    func committing() async throws {
        let server = FakeRedis([RedisKey(name: "s", type: "string")])
        server.answers["GET s"] = .text("one")
        let browser = RedisBrowser(link: server)
        _ = try await browser.fetchPage(table: "All keys", schema: nil, filters: [], sorts: [], limit: 10, offset: 0)
        let edits = GridEditSet(keyIsPrimary: true, edits: [
            update("s", [GridCell("value", .text("two")), GridCell("key", .text("s2"))]),
            .insert(values: [GridCell("key", .text("new")), GridCell("value", .text("v"))]),
        ])
        #expect(try browser.previewEdits(table: "All keys", schema: nil, edits: edits) == ["SET s two KEEPTTL", "RENAMENX s s2", "SET new v"])
        try await browser.applyEdits(table: "All keys", schema: nil, edits: edits)
        #expect(server.transactions == [[["SET", "s", "two", "KEEPTTL"], ["RENAMENX", "s", "s2"], ["SET", "new", "v"]]])
        #expect(server.sent.filter { $0.first == "EXISTS" } == [["EXISTS", "s2"], ["EXISTS", "new"]])
        // A name that is taken stops the commit before anything is sent.
        server.existing = ["new"]
        server.transactions = []
        await #expect(throws: ConnectionFailure.self) { try await browser.applyEdits(table: "All keys", schema: nil, edits: edits) }
        #expect(server.transactions.isEmpty)
        // Nothing to send: no transaction.
        try await browser.applyEdits(table: "All keys", schema: nil, edits: GridEditSet(keyIsPrimary: true, edits: []))
        #expect(server.transactions.isEmpty)
    }

    @Test("The editor runs one command a line and stops at the first that fails")
    func running() async {
        let server = FakeRedis([])
        let runner = RedisRunner(link: server) { line in try await server.send(line.split(separator: " ").map(String.init)) }
        server.answers["LRANGE l 0 -1"] = .array([.text("a"), .text("b"), .text("c")])
        server.answers["PING"] = .status("PONG")
        let outcome = await runner.run(sql: "PING\n# note\nLRANGE l 0 -1\nNOPE x\nPING", maxRows: 2)
        #expect(outcome.results.count == 2 && outcome.failure == "ERR unknown command 'NOPE'")
        #expect(outcome.results[1].rows.count == 2 && outcome.results[1].truncated)
        #expect(runner.splitsByLine && runner.explainPrefix == nil)
        await runner.cancelQuery()
        #expect(server.cancelled)
    }

    @Test("In an editor on Redis, the current statement is the caret's line")
    @MainActor func editorLines() {
        let server = FakeRedis([])
        let model = QueryTabModel(runner: RedisRunner(link: server) { _ in .null })
        model.text = "GET a\nGET b\n\nGET c;"
        model.selection = NSRange(location: 8, length: 0)
        #expect(model.statements(for: .current) == ["GET b"])
        #expect(model.statements(for: .all) == ["GET a", "GET b", "GET c"])
        model.selection = NSRange(location: 0, length: 11)
        #expect(model.statements(for: .current) == ["GET a", "GET b"])
        model.selection = NSRange(location: 12, length: 0)
        #expect(model.statements(for: .current).isEmpty)
    }
}
