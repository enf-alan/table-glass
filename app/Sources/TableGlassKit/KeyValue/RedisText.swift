import Foundation

/// What a Redis or Valkey command answered.
public indirect enum RedisValue: Equatable, Sendable {
    case null
    case int(Int64)
    case double(Double)
    case bool(Bool)
    /// A status line such as "OK".
    case status(String)
    case text(String)
    case bytes(Data)
    case array([RedisValue])
}

/// A key as a scan lists it.
public struct RedisKey: Equatable, Sendable {
    public var name: String
    /// "string", "hash", "list", "set", "zset", "stream", "ReJSON-RL".
    public var type: String
    /// Seconds until the key expires; `nil` when it never does.
    public var ttl: Int?

    public init(name: String, type: String, ttl: Int? = nil) {
        self.name = name
        self.type = type
        self.ttl = ttl
    }
}

/// A key with its value as the grid last showed it; edits are worked out against it.
public struct RedisRow: Equatable, Sendable {
    public var type: String
    /// The text of the value cell.
    public var value: String
    public var ttl: Int?

    public init(type: String, value: String, ttl: Int? = nil) {
        self.type = type
        self.value = value
        self.ttl = ttl
    }
}

/// What a server is asked, one command at a time.
public protocol RedisCommanding: Sendable {
    func send(_ words: [String]) async throws -> RedisValue
    /// One step of a key scan; `next` is 0 when the scan is complete.
    func scan(cursor: UInt64, pattern: String?, type: String?) async throws -> (keys: [RedisKey], next: UInt64)
    /// Runs the commands as one transaction: all of them or none.
    func transact(_ commands: [[String]]) async throws -> [RedisValue]
    func cancel()
}

/// Which keys a grid shows.
public struct RedisKeyQuery: Sendable {
    /// The glob the server matches; `nil` for every key.
    public var pattern: String?
    /// The one type the server keeps; `nil` for every type.
    public var type: String?
    /// What is checked here, after the scan.
    public var keep: @Sendable (RedisKey) -> Bool
    /// Tells two queries apart.
    public var id: String
}

/// The commands Commit sends, and the keys that must not exist before.
public struct RedisPlan: Equatable, Sendable {
    public var commands: [[String]] = []
    public var mustNotExist: [String] = []
}

/// Redis and Valkey without a server: text, filters, and edits as commands.
public enum RedisText {
    public static let columns = ["key", "value", "type", "ttl"]
    public static let allKeys = "All keys"
    public static let jsonType = "ReJSON-RL"

    // MARK: Command lines

    /// A word as it is typed on a command line.
    public static func quote(_ word: String) -> String {
        let plain = !word.isEmpty && word.unicodeScalars.allSatisfy { $0.value > 0x20 && $0.value != 0x7F && $0 != "\"" && $0 != "'" && $0 != "\\" }
        guard !plain else { return word }
        var out = "\""
        for character in word {
            switch character {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default: out.append(character)
            }
        }
        return out + "\""
    }

    public static func line(_ words: [String]) -> String {
        words.map(quote).joined(separator: " ")
    }

    /// The commands of an editor's text: one a line; empty lines and comments (#, --, //) are left out.
    public static func commandLines(in text: String) -> [String] {
        text.components(separatedBy: .newlines).compactMap(commandLine)
    }

    /// The command of the line the caret is on.
    public static func commandLine(at location: Int, in text: String) -> String? {
        let whole = text as NSString
        let range = whole.lineRange(for: NSRange(location: min(max(location, 0), whole.length), length: 0))
        return commandLine(whole.substring(with: range))
    }

    private static func commandLine(_ line: String) -> String? {
        var text = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasSuffix(";") { text = String(text.dropLast()).trimmingCharacters(in: .whitespaces) }
        guard !text.isEmpty, !text.hasPrefix("#"), !text.hasPrefix("--"), !text.hasPrefix("//") else { return nil }
        return text
    }

    // MARK: JSON

    public static func json(_ text: String) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: text, options: [.fragmentsAllowed, .withoutEscapingSlashes])) ?? Data()
        return String(data: data, encoding: .utf8) ?? "\"\""
    }

    /// A number as JSON writes it; anything else as a JSON string.
    static func jsonScalar(_ text: String) -> String {
        if let number = Double(text), number.isFinite, text.first != "+", !text.hasPrefix("0x"), text == text.trimmingCharacters(in: .whitespaces),
           !(text.count > 1 && text.hasPrefix("0") && !text.hasPrefix("0.")), !text.hasPrefix("-0") || text.hasPrefix("-0.") || text == "-0", !text.hasSuffix(".") {
            return text
        }
        return json(text)
    }

    static func jsonArray(_ items: [String]) -> String { "[" + items.joined(separator: ", ") + "]" }

    static func jsonObject(_ pairs: [(String, String)]) -> String {
        "{" + pairs.map { json($0.0) + ": " + $0.1 }.joined(separator: ", ") + "}"
    }

    /// An answer as JSON text, for a cell that holds a whole list.
    public static func jsonText(_ value: RedisValue) -> String {
        switch value {
        case .null: "null"
        case .int(let number): String(number)
        case .double(let number): GridValue.plain(number)
        case .bool(let flag): flag ? "true" : "false"
        case .status(let text), .text(let text): json(text)
        case .bytes(let data): json("0x" + data.map { String(format: "%02X", $0) }.joined())
        case .array(let items): jsonArray(items.map(jsonText))
        }
    }

    static func word(_ value: RedisValue) -> String {
        switch value {
        case .null: ""
        case .int(let number): String(number)
        case .double(let number): GridValue.plain(number)
        case .bool(let flag): flag ? "1" : "0"
        case .status(let text), .text(let text): text
        case .bytes(let data): String(decoding: data, as: UTF8.self)
        case .array(let items): jsonArray(items.map(jsonText))
        }
    }

    static func pairs(_ value: RedisValue) -> [(String, RedisValue)] {
        guard case .array(let items) = value else { return [] }
        // A map comes flat (field, value, ...) or, for sorted sets on newer servers, as pairs.
        if !items.isEmpty, items.allSatisfy({ if case .array(let pair) = $0 { pair.count == 2 } else { false } }) {
            return items.compactMap { if case .array(let pair) = $0 { (word(pair[0]), pair[1]) } else { nil } }
        }
        return stride(from: 0, to: items.count - 1, by: 2).map { (word(items[$0]), items[$0 + 1]) }
    }

    /// The command that reads the whole value of a key of this type; `nil` for a type that is not read.
    public static func readCommand(key: String, type: String) -> [String]? {
        switch type {
        case "string": ["GET", key]
        case "hash": ["HGETALL", key]
        case "list": ["LRANGE", key, "0", "-1"]
        case "set": ["SMEMBERS", key]
        case "zset": ["ZRANGE", key, "0", "-1", "WITHSCORES"]
        case "stream": ["XRANGE", key, "-", "+"]
        case jsonType: ["JSON.GET", key]
        default: nil
        }
    }

    /// The value cell of a key, from the answer to its read command.
    public static func cell(type: String, answer: RedisValue) -> GridValue {
        switch type {
        case "string":
            switch answer {
            case .null: return .null
            case .bytes(let data): return .binary(data)
            default: return .text(word(answer))
            }
        case "hash":
            return .json(jsonObject(pairs(answer).map { ($0.0, jsonScalar(word($0.1))) }))
        case "list":
            guard case .array(let items) = answer else { return .null }
            return .json(jsonArray(items.map { jsonScalar(word($0)) }))
        case "set":
            guard case .array(let items) = answer else { return .null }
            return .json(jsonArray(items.map(word).sorted { $0.localizedStandardCompare($1) == .orderedAscending }.map(jsonScalar)))
        case "zset":
            return .json(jsonObject(pairs(answer).map { ($0.0, jsonScalar(word($0.1))) }))
        case "stream":
            guard case .array(let entries) = answer else { return .null }
            let texts = entries.map { entry -> String in
                guard case .array(let parts) = entry, parts.count == 2 else { return jsonText(entry) }
                return jsonObject([("id", json(word(parts[0])))] + pairs(parts[1]).map { ($0.0, jsonScalar(word($0.1))) })
            }
            return .json(jsonArray(texts))
        case jsonType:
            if case .null = answer { return .null }
            return .json(word(answer))
        default:
            return .null
        }
    }

    // MARK: Editor answers

    private static func scalarCell(_ value: RedisValue) -> GridValue {
        switch value {
        case .null: .null
        case .int(let number): .number(String(number))
        case .double(let number): .number(GridValue.plain(number))
        case .bool(let flag): .bool(flag)
        case .status(let text), .text(let text): .text(text)
        case .bytes(let data): .binary(data)
        case .array: .json(jsonText(value))
        }
    }

    /// The answer to a command as the rows of a result grid.
    public static func result(of value: RedisValue, command: String) -> (columns: [GridColumn], rows: [[GridValue]]) {
        let words = command.uppercased().split(whereSeparator: \.isWhitespace).map(String.init)
        guard case .array(let items) = value else {
            return ([GridColumn(name: "result", typeName: "")], [[scalarCell(value)]])
        }
        let name = words.first ?? ""
        let scored = words.contains("WITHSCORES")
        let paired = ["HGETALL", "CONFIG", "HRANDFIELD"].contains(name) && (name != "HRANDFIELD" || words.contains("WITHVALUES")) || scored
        if paired, !items.isEmpty {
            let fields = pairs(value)
            if !fields.isEmpty {
                let titles = scored ? ["member", "score"] : ["field", "value"]
                return (titles.map { GridColumn(name: $0, typeName: "") }, fields.map { [.text($0.0), scalarCell($0.1)] })
            }
        }
        return (
            [GridColumn(name: "#", typeName: ""), GridColumn(name: "value", typeName: "")],
            items.enumerated().map { [.number(String($0.offset + 1)), scalarCell($0.element)] }
        )
    }

    // MARK: Which keys

    static func glob(_ text: String) -> String {
        var out = ""
        for character in text {
            if "*?[]\\".contains(character) { out.append("\\") }
            out.append(character)
        }
        return out
    }

    /// Whether a name matches a glob the way the server matches it (*, ?, [abc], \x).
    public static func matches(_ name: String, glob: String) -> Bool {
        var pattern = "^"
        var characters = Array(glob)[...]
        while let character = characters.popFirst() {
            switch character {
            case "*": pattern += ".*"
            case "?": pattern += "."
            case "\\":
                if let next = characters.popFirst() { pattern += NSRegularExpression.escapedPattern(for: String(next)) }
            case "[":
                if let end = characters.firstIndex(of: "]") {
                    var inside = String(characters[..<end])
                    if inside.hasPrefix("^") { inside = "^" + NSRegularExpression.escapedPattern(for: String(inside.dropFirst())).replacingOccurrences(of: "\\-", with: "-") }
                    pattern += "[" + inside + "]"
                    characters = characters[(end + 1)...]
                } else {
                    pattern += "\\["
                }
            default: pattern += NSRegularExpression.escapedPattern(for: String(character))
            }
        }
        pattern += "$"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else { return false }
        return regex.firstMatch(in: name, range: NSRange(location: 0, length: (name as NSString).length)) != nil
    }

    private static func like(_ pattern: String) -> String {
        var out = ""
        for character in pattern {
            switch character {
            case "%": out += "*"
            case "_": out += "?"
            default: out += glob(String(character))
            }
        }
        return out
    }

    private static func list(_ text: String) -> [String] {
        text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "'\"")) }
    }

    /// The keys of a sidebar item with the filter bar's conditions. Keys are found by key and by type.
    public static func query(table: String, filters: [GridFilter]) throws -> RedisKeyQuery {
        let base = table == allKeys ? nil : table
        var globs: [(String, Bool)] = []
        var types: [(Set<String>, Bool)] = []
        if filters.contains(where: \.orPrevious) {
            throw ConnectionFailure("Keys are found by all conditions together. Joining them with OR is not possible here.")
        }
        for filter in filters {
            switch filter.condition {
            case .rawSQL(let text):
                // A condition written by hand is a match pattern, such as user:*.
                let pattern = text.trimmingCharacters(in: .whitespaces)
                if !pattern.isEmpty { globs.append((pattern, true)) }
            case .anyColumn:
                throw ConnectionFailure("Keys are found by key and by type, not by any column.")
            case .compare(let column, let op, let values):
                let value = values.first ?? ""
                switch (column.lowercased(), op) {
                case ("key", .equal): globs.append((glob(value), true))
                case ("key", .notEqual): globs.append((glob(value), false))
                case ("key", .like): globs.append((like(value), true))
                case ("key", .notLike): globs.append((like(value), false))
                case ("key", .contains): globs.append(("*" + glob(value) + "*", true))
                case ("key", .notContains): globs.append(("*" + glob(value) + "*", false))
                case ("key", .hasPrefix): globs.append((glob(value) + "*", true))
                case ("key", .hasSuffix): globs.append(("*" + glob(value), true))
                case ("type", .equal): types.append(([value.lowercased()], true))
                case ("type", .notEqual): types.append(([value.lowercased()], false))
                case ("type", .inList): types.append((Set(list(value).map { $0.lowercased() }), true))
                case ("type", .notInList): types.append((Set(list(value).map { $0.lowercased() }), false))
                case ("key", _), ("type", _):
                    throw ConnectionFailure("Keys are not found with \(op.rawValue). Use =, <>, LIKE, Contains, Has prefix or Has suffix on the key, and =, <> or IN on the type.")
                default:
                    throw ConnectionFailure("Keys are found by key and by type. A filter on \(column) is not possible: the server does not search values.")
                }
            }
        }
        // The server takes one pattern and one type; the rest is checked here.
        let wanted = globs.filter(\.1).map(\.0)
        let pattern = base ?? wanted.first
        var typeName: String?
        if types.count == 1, let only = types.first, only.1, only.0.count == 1, let name = only.0.first, name != jsonType.lowercased() { typeName = name }
        let checks = globs, kinds = types
        return RedisKeyQuery(
            pattern: pattern, type: typeName,
            keep: { key in
                checks.allSatisfy { matches(key.name, glob: $0.0) == $0.1 } && kinds.allSatisfy { $0.0.contains(key.type.lowercased()) == $0.1 }
            },
            id: ([base ?? "*"] + globs.map { ($0.1 ? "+" : "-") + $0.0 } + types.map { ($0.1 ? "+" : "-") + $0.0.sorted().joined(separator: ",") }).joined(separator: "\u{1}")
        )
    }

    /// Orders keys as the grid's headers ask; by key when nothing is asked.
    public static func sorted(_ keys: [RedisKey], by sorts: [GridSort]) -> [RedisKey] {
        let wanted = sorts.filter { ["key", "type", "ttl"].contains($0.column.lowercased()) }
        let order = wanted.isEmpty ? [GridSort(column: "key", descending: false)] : wanted
        return keys.sorted { a, b in
            for sort in order {
                let result: ComparisonResult
                switch sort.column.lowercased() {
                case "type": result = a.type.compare(b.type)
                case "ttl":
                    let x = a.ttl ?? -1, y = b.ttl ?? -1
                    result = x == y ? .orderedSame : x < y ? .orderedAscending : .orderedDescending
                default: result = a.name.localizedStandardCompare(b.name)
                }
                if result != .orderedSame { return sort.descending ? result == .orderedDescending : result == .orderedAscending }
            }
            return a.name < b.name
        }
    }

    /// The sidebar: every key, then one entry per prefix (the part before the first colon) that several keys share.
    public static func groups(of names: [String]) -> [String] {
        var counts: [String: Int] = [:]
        for name in names {
            guard let colon = name.firstIndex(of: ":"), colon != name.startIndex else { continue }
            counts[String(name[..<colon]), default: 0] += 1
        }
        let prefixes = counts.filter { $0.value > 1 }.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        return [allKeys] + prefixes.map { glob($0) + ":*" }
    }

    // MARK: Edits

    private static func parsed(_ text: String) -> Any? {
        guard let data = text.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
    }

    private static func scalar(_ value: Any, _ what: String) throws -> String {
        if let text = value as? String { return text }
        if let number = value as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return number.boolValue ? "true" : "false" }
            return number.stringValue
        }
        throw ConnectionFailure("\(what) holds text or a number, not a list or an object.")
    }

    private static func fields(_ text: String, _ type: String) throws -> [String: String] {
        guard let object = parsed(text) as? [String: Any] else {
            throw ConnectionFailure(type == "zset" ? "A sorted set is written as a JSON object of member and score: {\"alice\": 10}." : "A hash is written as a JSON object: {\"field\": \"value\"}.")
        }
        var out: [String: String] = [:]
        for (field, value) in object {
            let text = try scalar(value, type == "zset" ? "A score" : "A hash field")
            if type == "zset", Double(text) == nil { throw ConnectionFailure("The score of \"\(field)\" must be a number.") }
            out[field] = text
        }
        return out
    }

    private static func items(_ text: String, _ type: String) throws -> [String] {
        guard let array = parsed(text) as? [Any] else {
            throw ConnectionFailure("A \(type) is written as a JSON array: [\"a\", \"b\"].")
        }
        return try array.map { try scalar($0, type == "list" ? "A list element" : "A set member") }
    }

    private static func ordered(_ fields: [String: String]) -> [(String, String)] {
        fields.sorted { $0.key.localizedStandardCompare($1.key) == .orderedAscending }
    }

    /// The commands that give a key a new value, changing as little as possible so that its time to live stays.
    static func valueCommands(key: String, type: String, new: String, old: RedisRow?) throws -> [[String]] {
        let empty = ConnectionFailure("A \(type == "zset" ? "sorted set" : type) cannot be empty. Delete the key instead.")
        // When the old value is not known the key is written anew, and its time to live put back.
        func anew(_ write: [String]) -> [[String]] {
            [["DEL", key], write] + ((old?.ttl).map { [["EXPIRE", key, String($0)]] } ?? [])
        }
        switch type {
        case "string":
            return [["SET", key, new, "KEEPTTL"]]
        case jsonType:
            guard parsed(new) != nil else { throw ConnectionFailure("The value is not valid JSON.") }
            return [["JSON.SET", key, "$", new]]
        case "hash", "zset":
            let wanted = try fields(new, type)
            guard !wanted.isEmpty else { throw empty }
            let write: (String, String) -> [String] = { type == "hash" ? [$0, $1] : [$1, $0] }
            let add = type == "hash" ? "HSET" : "ZADD", remove = type == "hash" ? "HDEL" : "ZREM"
            guard let before = old.flatMap({ try? fields($0.value, type) }) else {
                return anew([add, key] + ordered(wanted).flatMap(write))
            }
            var out: [[String]] = []
            let changed = ordered(wanted.filter { before[$0.key] != $0.value })
            if !changed.isEmpty { out.append([add, key] + changed.flatMap(write)) }
            let gone = before.keys.filter { wanted[$0] == nil }.sorted()
            if !gone.isEmpty { out.append([remove, key] + gone) }
            return out
        case "set":
            let wanted = try items(new, type)
            guard !wanted.isEmpty else { throw empty }
            guard let before = old.flatMap({ try? items($0.value, type) }) else { return anew(["SADD", key] + wanted) }
            var out: [[String]] = []
            let added = wanted.filter { !before.contains($0) }
            if !added.isEmpty { out.append(["SADD", key] + added) }
            let gone = before.filter { !wanted.contains($0) }
            if !gone.isEmpty { out.append(["SREM", key] + gone) }
            return out
        case "list":
            let wanted = try items(new, type)
            guard !wanted.isEmpty else { throw empty }
            guard let before = old.flatMap({ try? items($0.value, type) }) else { return anew(["RPUSH", key] + wanted) }
            if wanted.count >= before.count {
                // Same elements in place, more at the tail.
                var out = zip(before, wanted).enumerated().filter { $0.element.0 != $0.element.1 }.map { ["LSET", key, String($0.offset), $0.element.1] }
                if wanted.count > before.count { out.append(["RPUSH", key] + wanted[before.count...]) }
                return out
            }
            return anew(["RPUSH", key] + wanted)
        case "stream":
            throw ConnectionFailure("The entries of a stream are not changed here. Use XADD and XDEL in a query tab.")
        default:
            throw ConnectionFailure("A value of the type \(type) cannot be changed here.")
        }
    }

    private static func ttlCommand(key: String, _ value: GridValue) throws -> [String] {
        let text = value.isPlaceholder ? "-1" : value.copyText.trimmingCharacters(in: .whitespaces)
        guard let seconds = Int(text), seconds == -1 || seconds > 0 else {
            throw ConnectionFailure("The ttl is a number of seconds, or -1 for a key that never expires.")
        }
        return seconds == -1 ? ["PERSIST", key] : ["EXPIRE", key, String(seconds)]
    }

    private static func text(_ cells: [GridCell], _ column: String) -> GridValue? {
        cells.first { $0.column.lowercased() == column }?.value
    }

    /// The changes of a grid as commands. `known` is what the grid showed of each key.
    public static func plan(for edits: GridEditSet, known: [String: RedisRow]) throws -> RedisPlan {
        var plan = RedisPlan()
        for edit in edits.edits {
            switch edit {
            case .delete(let key):
                guard let name = text(key, "key")?.copyText else { continue }
                plan.commands.append(["DEL", name])
            case .insert(let values):
                guard let name = text(values, "key").flatMap({ $0.isPlaceholder ? nil : $0.copyText }), !name.isEmpty else {
                    throw ConnectionFailure("A new key needs a name in the key column.")
                }
                var type = text(values, "type").flatMap { $0.isPlaceholder ? nil : $0.copyText.trimmingCharacters(in: .whitespaces) } ?? "string"
                switch type.lowercased() {
                case "json", jsonType.lowercased(): type = jsonType
                case "sorted set", "sortedset": type = "zset"
                default: type = type.lowercased()
                }
                guard ["string", "hash", "list", "set", "zset", jsonType].contains(type) else {
                    throw ConnectionFailure("The type of a new key is string, hash, list, set, zset or json\(type == "stream" ? "; a stream is made with XADD in a query tab" : "").")
                }
                let value = text(values, "value").flatMap { $0.isPlaceholder ? nil : $0.copyText } ?? ""
                if type != "string", value.isEmpty {
                    throw ConnectionFailure("The new key \"\(name)\" needs a value: a key of the type \(type) cannot be empty.")
                }
                plan.mustNotExist.append(name)
                switch type {
                case "string": plan.commands.append(["SET", name, value])
                default: plan.commands += try valueCommands(key: name, type: type, new: value, old: nil).filter { $0.first != "DEL" }
                }
                if let ttl = text(values, "ttl"), !ttl.isPlaceholder, ttl.copyText.trimmingCharacters(in: .whitespaces) != "-1" {
                    plan.commands.append(try ttlCommand(key: name, ttl))
                }
            case .update(let key, let changes):
                guard let name = text(key, "key")?.copyText else { continue }
                if text(changes, "type") != nil {
                    throw ConnectionFailure("The type of a key cannot be changed. Delete the key and add it again.")
                }
                if let value = text(changes, "value") {
                    guard let row = known[name] else {
                        throw ConnectionFailure("The key \"\(name)\" is not in the rows that were read. Reload and change it again.")
                    }
                    if case .null = value { throw ConnectionFailure("A key cannot hold NULL. Delete the key instead.") }
                    plan.commands += try valueCommands(key: name, type: row.type, new: value.copyText, old: row)
                }
                if let ttl = text(changes, "ttl") { plan.commands.append(try ttlCommand(key: name, ttl)) }
                if let renamed = text(changes, "key") {
                    let new = renamed.isPlaceholder ? "" : renamed.copyText
                    guard !new.isEmpty else { throw ConnectionFailure("A key needs a name.") }
                    plan.mustNotExist.append(new)
                    plan.commands.append(["RENAMENX", name, new])
                }
            }
        }
        return plan
    }
}
