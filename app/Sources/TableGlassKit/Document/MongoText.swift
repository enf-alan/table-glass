import Foundation

/// What a MongoDB server is asked.
public protocol MongoCommanding: Sendable {
    /// Documents as extended JSON, one text each. `limit` 0 is no limit.
    func find(collection: String, filter: String?, projection: String?, sort: String?, skip: Int, limit: Int) async throws -> [String]
    func count(collection: String, filter: String?) async throws -> Int
    /// Runs a database command written as JSON and answers its reply; `admin` runs it on the admin database.
    func command(_ json: String, admin: Bool) async throws -> String
    func collectionNames() async throws -> [String]
    func databaseNames() async throws -> [String]
    /// The database this connection works on.
    var databaseName: String { get }
    func cancel()
}

/// What kind of value a field holds, to read what is typed into its cell.
public enum MongoKind: Equatable, Sendable {
    case objectId, date, decimal, long, number, bool, string, document, unknown

    public init(_ value: JSONValue) {
        switch value {
        case .null: self = .unknown
        case .bool: self = .bool
        case .number: self = .number
        case .string: self = .string
        case .array: self = .document
        case .object(let fields):
            switch fields.count == 1 ? fields[0].name : "" {
            case "$oid": self = .objectId
            case "$date": self = .date
            case "$numberDecimal": self = .decimal
            case "$numberLong": self = .long
            default: self = .document
            }
        }
    }
}

/// One statement of the editor, as the server takes it.
public enum MongoRequest: Equatable, Sendable {
    case find(collection: String, filter: String?, projection: String?, sort: String?, skip: Int, limit: Int?)
    case count(collection: String, filter: String?)
    case command(String, admin: Bool)
    /// Several commands of one statement, one after the other; what they changed is added up.
    case commands([String])
    case collections
    case databases
    /// `use name`: go on with another database.
    case use(String)
    /// print and printjson.
    case output(String)
}

/// One change of the grid: the command that makes it, and how it reads in a shell.
public struct MongoWrite: Equatable, Sendable {
    public var command: String
    public var shell: String
    /// True when the server must find a document for it.
    public var needsMatch: Bool
}

/// MongoDB without a server: documents as rows, filters, edits and shell statements.
public enum MongoText {
    // MARK: Documents as rows

    /// A value as its cell shows it.
    public static func cell(_ value: JSONValue?) -> GridValue {
        guard let value else { return .null }
        switch value {
        case .null: return .null
        case .bool(let flag): return .bool(flag)
        case .number(let text): return .number(text)
        case .string(let text): return .text(text)
        case .array: return .json(value.text)
        case .object(let fields):
            if fields.count == 1, let inner = fields[0].value.stringValue {
                switch fields[0].name {
                case "$oid", "$uuid": return .text(inner)
                case "$date": return .moment(inner)
                case "$numberDecimal", "$numberLong", "$numberInt", "$numberDouble": return .number(inner)
                default: break
                }
            }
            return .json(value.text)
        }
    }

    /// The columns of a set of documents: every top level field, in the order it is first seen, `_id` first.
    public static func columns(of documents: [JSONValue]) -> [String] {
        var names: [String] = []
        var seen = Set<String>()
        for document in documents {
            for field in document.fields ?? [] where seen.insert(field.name).inserted { names.append(field.name) }
        }
        if let id = names.firstIndex(of: "_id"), id != 0 {
            names.remove(at: id)
            names.insert("_id", at: 0)
        }
        return names
    }

    public static func rows(of documents: [JSONValue], columns: [String]) -> [[GridValue]] {
        documents.map { document in columns.map { cell(document[$0]) } }
    }

    static func typeName(_ kind: MongoKind) -> String {
        switch kind {
        case .objectId: "ObjectId"
        case .date: "Date"
        case .decimal: "Decimal128"
        case .long: "Long"
        case .number: "Number"
        case .bool: "Boolean"
        case .string: "String"
        case .document: "Object"
        case .unknown: ""
        }
    }

    /// The kind of each column: that of its first value that is not null.
    public static func kinds(of documents: [JSONValue]) -> [String: MongoKind] {
        var kinds: [String: MongoKind] = [:]
        for document in documents {
            for field in document.fields ?? [] where kinds[field.name] == nil {
                let kind = MongoKind(field.value)
                if kind != .unknown { kinds[field.name] = kind }
            }
        }
        return kinds
    }

    // MARK: Typed text as values

    static let hex24 = try! NSRegularExpression(pattern: "^[0-9a-fA-F]{24}$")

    static func isObjectId(_ text: String) -> Bool {
        hex24.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) != nil
    }

    static let datePattern = try! NSRegularExpression(pattern: #"^(\d{4}-\d{2}-\d{2})(?:[T ](\d{2}:\d{2})(:\d{2}(?:\.\d+)?)?(Z|[+-]\d{2}:?\d{2})?)?$"#)

    /// A typed date as the server reads it: a day alone is its midnight, a time with no zone is UTC.
    static func date(_ text: String) -> String? {
        let whole = text as NSString
        guard let match = datePattern.firstMatch(in: text, range: NSRange(location: 0, length: whole.length)) else { return nil }
        func part(_ index: Int) -> String? { match.range(at: index).location == NSNotFound ? nil : whole.substring(with: match.range(at: index)) }
        guard let day = part(1) else { return nil }
        var zone = part(4) ?? "Z"
        if zone.count == 5 { zone.insert(":", at: zone.index(zone.startIndex, offsetBy: 3)) }
        return day + "T" + (part(2) ?? "00:00") + (part(3) ?? ":00") + zone
    }

    /// What is typed into a cell or a filter, as a value of the field's kind.
    public static func value(_ typed: String, as kind: MongoKind, field: String) throws -> JSONValue {
        let text = typed.trimmingCharacters(in: .whitespaces)
        switch kind {
        case .objectId:
            guard isObjectId(text) else { throw ConnectionFailure("\"\(field)\" holds an ObjectId: 24 characters from 0-9 and a-f.") }
            return .object(["$oid": .string(text.lowercased())])
        case .date:
            guard let date = date(text) else { throw ConnectionFailure("\"\(field)\" holds a date, such as 2026-01-31 or 2026-01-31T09:00:00Z.") }
            return .object(["$date": .string(date)])
        case .decimal:
            guard Decimal(string: text) != nil, Double(text) != nil else { throw ConnectionFailure("\"\(field)\" holds a number.") }
            return .object(["$numberDecimal": .string(text)])
        case .long:
            guard Int64(text) != nil else { throw ConnectionFailure("\"\(field)\" holds a whole number.") }
            return .object(["$numberLong": .string(text)])
        case .number:
            guard Double(text) != nil, let parsed = try? JSONValue(parsing: text), case .number = parsed else { throw ConnectionFailure("\"\(field)\" holds a number.") }
            return parsed
        case .bool:
            switch text.lowercased() {
            case "true", "1", "yes": return .bool(true)
            case "false", "0", "no": return .bool(false)
            default: throw ConnectionFailure("\"\(field)\" holds true or false.")
            }
        case .string:
            return .string(typed)
        case .document:
            do {
                return try JSONValue(parsing: text)
            } catch {
                throw ConnectionFailure("\"\(field)\" holds a document or a list, written as JSON. \(error.localizedDescription)")
            }
        case .unknown:
            // Nothing is known about the field: read the text as what it looks like.
            if field == "_id", isObjectId(text) { return .object(["$oid": .string(text.lowercased())]) }
            if ["true", "false"].contains(text) { return .bool(text == "true") }
            if let first = text.first, first == "{" || first == "[" || first.isNumber || first == "-", let parsed = try? JSONValue(parsing: text) {
                if case .string = parsed {} else { return parsed }
            }
            return .string(typed)
        }
    }

    static func value(_ cell: GridValue, as kind: MongoKind, field: String) throws -> JSONValue {
        if case .null = cell { return .null }
        if case .bool(let flag) = cell { return .bool(flag) }
        // JSON says itself what kind of value it is.
        if case .json(let text) = cell {
            do {
                return try JSONValue(parsing: text)
            } catch {
                throw ConnectionFailure("\"\(field)\" is not valid JSON. \(error.localizedDescription)")
            }
        }
        return try value(cell.copyText, as: kind, field: field)
    }

    // MARK: Filters and sorts

    private static func escaped(_ text: String) -> String { NSRegularExpression.escapedPattern(for: text) }

    private static func regex(_ pattern: String) -> JSONValue {
        .object(["$regex": .string(pattern), "$options": .string("i")])
    }

    private static func like(_ pattern: String) -> String {
        "^" + pattern.map { $0 == "%" ? ".*" : $0 == "_" ? "." : escaped(String($0)) }.joined() + "$"
    }

    private static func listItems(_ text: String) -> [String] {
        text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "'\"")) }
    }

    /// The filter bar's conditions as one filter document; `nil` when there are none.
    public static func filter(_ filters: [GridFilter], kinds: [String: MongoKind]) throws -> String? {
        var parts: [JSONValue] = []
        for filter in filters {
            switch filter.condition {
            case .rawSQL(let text):
                // A condition written by hand is a filter document, such as {country: "JP"}.
                let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !typed.isEmpty else { continue }
                let parsed: JSONValue
                do {
                    parsed = try JSONValue(parsing: typed.hasPrefix("{") ? typed : "{" + typed + "}")
                } catch {
                    throw ConnectionFailure("A filter written by hand is a filter document, such as {country: \"JP\", visits: {$gt: 3}}. \(error.localizedDescription)")
                }
                parts.append(parsed)
            case .anyColumn:
                throw ConnectionFailure("\"Any column\" is for SQL databases. Choose a field, or write the filter document in a Raw line.")
            case .compare(let column, let op, let values):
                let kind = kinds[column] ?? .unknown
                func typed(_ index: Int) throws -> JSONValue { try value(index < values.count ? values[index] : "", as: kind, field: column) }
                let text = values.first ?? ""
                let condition: JSONValue
                switch op {
                case .equal: condition = try typed(0)
                case .notEqual: condition = .object(["$ne": try typed(0)])
                case .less: condition = .object(["$lt": try typed(0)])
                case .greater: condition = .object(["$gt": try typed(0)])
                case .lessOrEqual: condition = .object(["$lte": try typed(0)])
                case .greaterOrEqual: condition = .object(["$gte": try typed(0)])
                case .inList: condition = .object(["$in": .array(try listItems(text).map { try value($0, as: kind, field: column) })])
                case .notInList: condition = .object(["$nin": .array(try listItems(text).map { try value($0, as: kind, field: column) })])
                case .isNull: condition = .null
                case .isNotNull: condition = .object(["$ne": .null])
                case .between: condition = .object(["$gte": try typed(0), "$lte": try typed(1)])
                case .notBetween: condition = .object(["$not": .object(["$gte": try typed(0), "$lte": try typed(1)])])
                case .like, .iLike: condition = regex(like(text))
                case .notLike, .notILike: condition = .object(["$not": regex(like(text))])
                case .contains, .iContains: condition = regex(escaped(text))
                case .notContains, .notIContains: condition = .object(["$not": regex(escaped(text))])
                case .hasPrefix, .hasIPrefix: condition = regex("^" + escaped(text))
                case .hasSuffix, .hasISuffix: condition = regex(escaped(text) + "$")
                }
                parts.append(.object([JSONField(column, condition)]))
            }
        }
        switch parts.count {
        case 0: return nil
        case 1: return parts[0].text
        default: return JSONValue.object([filters.contains(where: \.orPrevious) ? "$or" : "$and": .array(parts)]).text
        }
    }

    public static func sort(_ sorts: [GridSort]) -> String? {
        sorts.isEmpty ? nil : JSONValue.object(sorts.map { JSONField($0.column, .number($0.descending ? "-1" : "1")) }).text
    }

    // MARK: Edits

    static func reference(_ collection: String) -> String {
        let plain = collection.range(of: "^[A-Za-z_][A-Za-z0-9_]*$", options: .regularExpression) != nil
        return plain ? "db.\(collection)" : "db.getCollection(\(JSONValue.quoted(collection)))"
    }

    /// The changes of a grid as commands. `ids` gives the `_id` of each row by the text its cell shows.
    public static func writes(collection: String, edits: GridEditSet, ids: [String: JSONValue], kinds: [String: MongoKind]) throws -> [MongoWrite] {
        func id(_ key: [GridCell]) throws -> JSONValue {
            guard let shown = key.first(where: { $0.column == "_id" })?.value.copyText, let id = ids[shown] else {
                throw ConnectionFailure("A row is not among the documents that were read. Reload and change it again.")
            }
            return id
        }
        let name = JSONValue.string(collection)
        return try edits.edits.map { edit in
            switch edit {
            case .update(let key, let changes):
                if changes.contains(where: { $0.column == "_id" }) {
                    throw ConnectionFailure("The _id of a document cannot be changed. Add a new document and delete this one.")
                }
                let query = JSONValue.object(["_id": try id(key)])
                let set = try changes.filter { $0.value != .absent }.map { JSONField($0.column, try value($0.value, as: kinds[$0.column] ?? .unknown, field: $0.column)) }
                let unset = changes.filter { $0.value == .absent }.map { JSONField($0.column, .string("")) }
                let update = JSONValue.object((set.isEmpty ? [] : [JSONField("$set", .object(set))]) + (unset.isEmpty ? [] : [JSONField("$unset", .object(unset))]))
                return MongoWrite(
                    command: JSONValue.object(["update": name, "updates": .array([.object(["q": query, "u": update])])]).text,
                    shell: "\(reference(collection)).updateOne(\(query.text), \(update.text))", needsMatch: true
                )
            case .insert(let values):
                let fields = try values.compactMap { cell -> JSONField? in
                    // An empty _id is left to the server.
                    if cell.value == .absent || (cell.column == "_id" && cell.value.isPlaceholder) { return nil }
                    return JSONField(cell.column, try value(cell.value, as: kinds[cell.column] ?? .unknown, field: cell.column))
                }
                let document = JSONValue.object(fields)
                return MongoWrite(
                    command: JSONValue.object(["insert": name, "documents": .array([document])]).text,
                    shell: "\(reference(collection)).insertOne(\(document.text))", needsMatch: false
                )
            case .delete(let key):
                let query = JSONValue.object(["_id": try id(key)])
                return MongoWrite(
                    command: JSONValue.object(["delete": name, "deletes": .array([.object(["q": query, "limit": .number("1")])])]).text,
                    shell: "\(reference(collection)).deleteOne(\(query.text))", needsMatch: true
                )
            }
        }
    }

    /// Why the server did not make a write; `nil` when it did. `reply` is the command's answer.
    public static func refusal(in reply: JSONValue, needsMatch: Bool) -> String? {
        if let message = reply["writeErrors"]?.items?.first?["errmsg"]?.stringValue { return message }
        if let message = reply["writeConcernError"]?["errmsg"]?.stringValue { return message }
        if needsMatch, reply["n"]?.intValue == 0 { return "The document is no longer there: it was changed or deleted in the meantime. Reload to see what is there now." }
        return nil
    }

    // MARK: Editor statements

    /// The statements of an editor's text: ended by a semicolon, or by a line end outside brackets
    /// unless the next line goes on with a dot. Comments (//) are left out.
    public static func statements(in text: String) -> [NSRange] {
        let units = Array(text.utf16)
        var ranges: [NSRange] = []
        var start: Int?
        var end = 0
        var depth = 0
        var quote: UInt16?
        var index = 0
        func isSpace(_ unit: UInt16) -> Bool { unit == 32 || unit == 9 || unit == 10 || unit == 13 }
        func close() {
            if let from = start, end > from { ranges.append(NSRange(location: from, length: end - from)) }
            start = nil
        }
        while index < units.count {
            let unit = units[index]
            if let open = quote {
                if unit == 92 { index += 1 } else if unit == open { quote = nil }
                end = index + 1
            } else if unit == 47, index + 1 < units.count, units[index + 1] == 47 {
                while index < units.count, units[index] != 10 { index += 1 }
                continue
            } else if unit == 34 || unit == 39 {
                quote = unit
                if start == nil { start = index }
                end = index + 1
            } else if unit == 59, depth == 0 {
                close()
            } else if unit == 10, depth == 0 {
                var next = index + 1
                while next < units.count, isSpace(units[next]) { next += 1 }
                if !(next < units.count && units[next] == 46) { close() }
            } else if !isSpace(unit) {
                if unit == 40 || unit == 91 || unit == 123 { depth += 1 }
                if unit == 41 || unit == 93 || unit == 125 { depth = max(0, depth - 1) }
                if start == nil { start = index }
                end = index + 1
            }
            index += 1
        }
        close()
        return ranges
    }

    private struct Call {
        var name: String
        /// The text between the brackets; `nil` for a name with no call.
        var arguments: String?
    }

    /// `db.a.b.find({...}).limit(3)` as its parts after `db`.
    private static func calls(_ text: String) throws -> [Call] {
        let characters = Array(text)
        var index = 2
        var out: [Call] = []
        func skipSpace() { while index < characters.count, characters[index].isWhitespace { index += 1 } }
        while true {
            skipSpace()
            guard index < characters.count else { return out }
            guard characters[index] == "." else { throw ConnectionFailure("\"\(String(characters[index...].prefix(12)))\" is not understood here. A statement reads db.collection.method(...).") }
            index += 1
            let start = index
            while index < characters.count, characters[index].isLetter || characters[index].isNumber || "_$-".contains(characters[index]) { index += 1 }
            let name = String(characters[start..<index])
            guard !name.isEmpty else { throw ConnectionFailure("A name was expected after the dot.") }
            skipSpace()
            guard index < characters.count, characters[index] == "(" else {
                out.append(Call(name: name, arguments: nil))
                continue
            }
            var depth = 0
            var quote: Character?
            let open = index + 1
            while index < characters.count {
                let character = characters[index]
                if let q = quote {
                    if character == "\\" { index += 1 } else if character == q { quote = nil }
                } else if character == "\"" || character == "'" {
                    quote = character
                } else if "([{".contains(character) {
                    depth += 1
                } else if ")]}".contains(character) {
                    depth -= 1
                    if depth == 0 { break }
                }
                index += 1
            }
            guard index < characters.count else { throw ConnectionFailure("The closing bracket of \(name)( is missing.") }
            out.append(Call(name: name, arguments: String(characters[open..<index])))
            index += 1
        }
    }

    private static func object(_ value: JSONValue?, _ what: String) throws -> JSONValue {
        guard let value else { return .object([]) }
        guard case .object = value else { throw ConnectionFailure("\(what) must be a document, such as {name: \"Ada\"}.") }
        return value
    }

    /// One shell statement or command document as a request. `rowLimit` caps what a cursor command returns.
    public static func request(_ statement: String, database: String, rowLimit: Int?) throws -> MongoRequest {
        var text = statement.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix(";") { text = String(text.dropLast()).trimmingCharacters(in: .whitespaces) }
        let batch = JSONValue.object(["batchSize": .number(String((rowLimit ?? 100_000) + 1))])
        if text.hasPrefix("{") {
            // A command document, as it is.
            return .command(try JSONValue(parsing: text).text, admin: false)
        }
        let words = text.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        if words.first == "show" {
            switch words.dropFirst().first {
            case "collections", "tables": return .collections
            case "dbs", "databases": return .databases
            default: throw ConnectionFailure("show takes collections or dbs.")
            }
        }
        if words.first == "use" {
            let name = text.dropFirst(3).trimmingCharacters(in: CharacterSet(charactersIn: " \t\n\"'"))
            guard !name.isEmpty, !name.contains(where: \.isWhitespace) else { throw ConnectionFailure("use takes the name of a database.") }
            return .use(name)
        }
        for printer in ["printjson", "print"] where text.hasPrefix(printer + "(") && text.hasSuffix(")") {
            let values = try JSONValue.list(parsing: String(text.dropFirst(printer.count + 1).dropLast()))
            return .output(values.map { printer == "printjson" ? $0.prettyText : $0.stringValue ?? $0.text }.joined(separator: " "))
        }
        if text == "version()" { return .command(#"{"buildInfo": 1}"#, admin: false) }
        guard text == "db" || text.hasPrefix("db.") || text.hasPrefix("db ") else {
            throw ConnectionFailure("A statement reads db.collection.method(...), show collections, or a command document such as {ping: 1}.")
        }
        var chain = try calls(text)[...]
        // The collection: the names before the first call, or getCollection("name").
        var collection: String?
        var names: [String] = []
        while let first = chain.first, first.arguments == nil {
            names.append(first.name)
            chain = chain.dropFirst()
        }
        guard let head = chain.first else { throw ConnectionFailure("A method is missing: \(text).find() for example.") }
        if names.isEmpty, head.name == "getCollection" {
            guard let name = try JSONValue.list(parsing: head.arguments ?? "").first?.stringValue else { throw ConnectionFailure("getCollection takes a name in quotes.") }
            collection = name
            chain = chain.dropFirst()
        } else if !names.isEmpty {
            collection = names.joined(separator: ".")
        }
        // db.orders.explain().find(...) asks for the plan of what follows.
        var verbosity: String?
        func plan(_ call: Call) throws -> String {
            switch try JSONValue.list(parsing: call.arguments ?? "").first {
            case nil, .bool(false): return "queryPlanner"
            case .bool(true): return "allPlansExecution"
            case .string(let name) where ["queryPlanner", "executionStats", "allPlansExecution"].contains(name): return name
            default: throw ConnectionFailure("explain takes \"queryPlanner\", \"executionStats\" or \"allPlansExecution\".")
            }
        }
        if collection != nil, let first = chain.first, first.name == "explain" {
            verbosity = try plan(first)
            chain = chain.dropFirst()
        }
        guard let method = chain.first else { throw ConnectionFailure("A method is missing: \(text).find() for example.") }
        let arguments = try JSONValue.list(parsing: method.arguments ?? "")
        let rest = chain.dropFirst()
        func argument(_ index: Int) -> JSONValue? { index < arguments.count ? arguments[index] : nil }
        func noChain() throws {
            if let extra = rest.first { throw ConnectionFailure(".\(extra.name)() cannot follow \(method.name)().") }
        }

        guard let collection else {
            // On the database itself.
            try noChain()
            switch method.name {
            case "runCommand": return .command(try object(argument(0), "The command").text, admin: false)
            case "adminCommand": return .command(try object(argument(0), "The command").text, admin: true)
            case "getCollectionNames": return .collections
            case "createCollection":
                guard let name = argument(0)?.stringValue else { throw ConnectionFailure("createCollection takes a name in quotes.") }
                return .command(JSONValue.object([JSONField("create", .string(name))] + (try object(argument(1), "The options").fields ?? [])).text, admin: false)
            case "dropDatabase": return .command(JSONValue.object(["dropDatabase": .number("1")]).text, admin: false)
            case "createUser":
                guard let user = argument(0)?["user"]?.stringValue else { throw ConnectionFailure("createUser takes {user: \"name\", pwd: \"...\", roles: [...]}.") }
                let rest = (argument(0)?.fields ?? []).filter { $0.name != "user" }
                let roles = rest.contains { $0.name == "roles" } ? [] : [JSONField("roles", .array([]))]
                return .command(JSONValue.object([JSONField("createUser", .string(user))] + rest + roles).text, admin: false)
            case "dropUser":
                guard let user = argument(0)?.stringValue else { throw ConnectionFailure("dropUser takes the user's name in quotes.") }
                return .command(JSONValue.object(["dropUser": .string(user)]).text, admin: false)
            case "getUsers": return .command(JSONValue.object(["usersInfo": .number("1")]).text, admin: false)
            case "getName": return .output(database)
            case "stats": return .command(JSONValue.object(["dbStats": .number("1")]).text, admin: false)
            case "version": return .command(JSONValue.object(["buildInfo": .number("1")]).text, admin: false)
            default: throw ConnectionFailure("db.\(method.name)() is not known here.")
            }
        }
        let name = JSONValue.string(collection)
        func explained(_ command: JSONValue, _ verbosity: String) -> MongoRequest {
            .command(JSONValue.object(["explain": command, "verbosity": .string(verbosity)]).text, admin: false)
        }
        if verbosity != nil, !["find", "aggregate", "count", "countDocuments", "distinct", "updateOne", "updateMany", "replaceOne", "deleteOne", "deleteMany", "update", "remove"].contains(method.name) {
            throw ConnectionFailure("explain has no plan for \(method.name)().")
        }
        func made(_ command: JSONValue) -> MongoRequest { verbosity.map { explained(command, $0) } ?? .command(command.text, admin: false) }
        func filterText(_ value: JSONValue?) throws -> String? {
            guard let value else { return nil }
            let document = try object(value, "The filter")
            return document.fields?.isEmpty == true ? nil : document.text
        }
        switch method.name {
        case "find", "findOne":
            var sort: String?
            var skip = 0
            var limit: Int? = method.name == "findOne" ? 1 : nil
            var counts = false
            var hint: JSONValue?
            for call in rest {
                let values = try JSONValue.list(parsing: call.arguments ?? "")
                switch call.name {
                case "sort": sort = try object(values.first, "The sort").text
                case "limit":
                    guard let number = values.first?.intValue, number >= 0 else { throw ConnectionFailure("limit takes a number.") }
                    limit = number == 0 ? nil : number
                case "skip":
                    guard let number = values.first?.intValue, number >= 0 else { throw ConnectionFailure("skip takes a number.") }
                    skip = number
                case "count", "countDocuments": counts = true
                case "hint":
                    guard let index = values.first else { throw ConnectionFailure("hint takes the name of an index or its fields.") }
                    hint = index
                case "explain": verbosity = try plan(call)
                case "pretty", "toArray": break
                default: throw ConnectionFailure(".\(call.name)() is not known after find().")
                }
            }
            if counts, verbosity != nil || hint != nil {
                var command = [JSONField("count", name), JSONField("query", try object(argument(0), "The filter"))]
                if let hint { command.append(JSONField("hint", hint)) }
                return made(.object(command))
            }
            if verbosity != nil || hint != nil {
                var command = [JSONField("find", name), JSONField("filter", try object(argument(0), "The filter"))]
                if let projection = argument(1) { command.append(JSONField("projection", try object(projection, "The projection"))) }
                if let sort { command.append(JSONField("sort", try JSONValue(parsing: sort))) }
                if skip > 0 { command.append(JSONField("skip", .number(String(skip)))) }
                if let limit { command.append(JSONField("limit", .number(String(limit)))) }
                if let hint { command.append(JSONField("hint", hint)) }
                if verbosity == nil { command.append(JSONField("batchSize", batch["batchSize"] ?? .number("1000"))) }
                return made(.object(command))
            }
            if counts { return .count(collection: collection, filter: try filterText(argument(0))) }
            return .find(collection: collection, filter: try filterText(argument(0)), projection: try filterText(argument(1)), sort: sort, skip: skip, limit: limit)
        case "countDocuments", "count", "estimatedDocumentCount":
            try noChain()
            if verbosity != nil { return made(JSONValue.object(["count": name, "query": try object(argument(0), "The filter")])) }
            return .count(collection: collection, filter: try filterText(argument(0)))
        case "aggregate":
            if rest.count == 1, let last = rest.first, last.name == "explain" {
                verbosity = try plan(last)
            } else if rest.contains(where: { !["pretty", "toArray"].contains($0.name) }) {
                try noChain()
            }
            if argument(1)?["explain"] == .bool(true) { verbosity = verbosity ?? "queryPlanner" }
            let options = try object(argument(1), "The options").fields?.filter { $0.name != "explain" && $0.name != "cursor" } ?? []
            guard case .array = argument(0) ?? .array([]) else { throw ConnectionFailure("aggregate takes a list of stages: [{$match: {...}}, {$group: {...}}].") }
            return made(.object([JSONField("aggregate", name), JSONField("pipeline", argument(0) ?? .array([])), JSONField("cursor", verbosity == nil ? batch : .object([]))] + options))
        case "distinct":
            try noChain()
            guard let field = argument(0)?.stringValue else { throw ConnectionFailure("distinct takes a field name in quotes.") }
            return made(JSONValue.object(["distinct": name, "key": .string(field), "query": try object(argument(1), "The filter")]))
        case "insertOne", "insertMany", "insert":
            try noChain()
            let documents: [JSONValue]
            switch argument(0) {
            case .array(let items): documents = items
            case .object: documents = [arguments[0]]
            default: throw ConnectionFailure("\(method.name) takes a document\(method.name == "insertOne" ? "" : " or a list of documents").")
            }
            guard !documents.isEmpty else { throw ConnectionFailure("There is no document to insert.") }
            return .command(JSONValue.object(["insert": name, "documents": .array(documents)]).text, admin: false)
        case "updateOne", "updateMany", "replaceOne", "update":
            try noChain()
            guard arguments.count >= 2 else { throw ConnectionFailure("\(method.name) takes a filter and the change: \(method.name)({_id: 1}, {$set: {name: \"Ada\"}}).") }
            let change = arguments[1]
            let operators = change.fields?.contains { $0.name.hasPrefix("$") } ?? false
            if method.name == "replaceOne", operators { throw ConnectionFailure("replaceOne takes the new document, not operators such as $set.") }
            if method.name != "replaceOne", method.name != "update", case .object = change, !operators {
                throw ConnectionFailure("\(method.name) takes operators such as {$set: {...}}. To put a whole new document in place, use replaceOne.")
            }
            var entry: [JSONField] = [JSONField("q", try object(arguments[0], "The filter")), JSONField("u", change)]
            let options = try object(argument(2), "The options")
            if method.name == "updateMany" || options["multi"] == .bool(true) { entry.append(JSONField("multi", .bool(true))) }
            if options["upsert"] == .bool(true) { entry.append(JSONField("upsert", .bool(true))) }
            return made(JSONValue.object(["update": name, "updates": .array([.object(entry)])]))
        case "bulkWrite":
            try noChain()
            guard case .array(let items)? = argument(0), !items.isEmpty else { throw ConnectionFailure("bulkWrite takes a list: [{insertOne: {document: {...}}}, {deleteOne: {filter: {...}}}].") }
            return .commands(try items.map { try bulkCommand($0, on: name) })
        case "deleteOne", "deleteMany", "remove":
            try noChain()
            guard let filter = argument(0) else { throw ConnectionFailure("\(method.name) takes a filter; {} for every document.") }
            let one = method.name == "deleteOne"
            return made(JSONValue.object(["delete": name, "deletes": .array([.object(["q": try object(filter, "The filter"), "limit": .number(one ? "1" : "0")])])]))
        case "drop":
            try noChain()
            return .command(JSONValue.object(["drop": name]).text, admin: false)
        case "createIndex":
            try noChain()
            return .command(JSONValue.object(["createIndexes": name, "indexes": .array([try indexDocument(argument(0), options: argument(1))])]).text, admin: false)
        case "createIndexes":
            try noChain()
            guard case .array(let keys)? = argument(0), !keys.isEmpty else { throw ConnectionFailure("createIndexes takes a list of keys: createIndexes([{email: 1}, {name: 1}]).") }
            return .command(JSONValue.object(["createIndexes": name, "indexes": .array(try keys.map { try indexDocument($0, options: argument(1)) })]).text, admin: false)
        case "dropIndexes":
            try noChain()
            return .command(JSONValue.object(["dropIndexes": name, "index": argument(0) ?? .string("*")]).text, admin: false)
        case "dropIndex":
            try noChain()
            guard let index = argument(0) else { throw ConnectionFailure("dropIndex takes the name of the index.") }
            return .command(JSONValue.object(["dropIndexes": name, "index": index]).text, admin: false)
        case "getIndexes":
            try noChain()
            return .command(JSONValue.object(["listIndexes": name]).text, admin: false)
        case "renameCollection":
            try noChain()
            guard let new = argument(0)?.stringValue else { throw ConnectionFailure("renameCollection takes the new name in quotes.") }
            return .command(JSONValue.object(["renameCollection": .string("\(database).\(collection)"), "to": .string("\(database).\(new)")]).text, admin: true)
        case "stats":
            try noChain()
            return .command(JSONValue.object(["collStats": name]).text, admin: false)
        default:
            throw ConnectionFailure("\(method.name)() is not known here. Read with find, findOne, aggregate, countDocuments, distinct; write with insertOne, insertMany, updateOne, updateMany, replaceOne, deleteOne, deleteMany.")
        }
    }

    private static func indexDocument(_ keys: JSONValue?, options: JSONValue?) throws -> JSONValue {
        let keys = try object(keys, "The index keys")
        guard let fields = keys.fields, !fields.isEmpty else { throw ConnectionFailure("createIndex takes the fields: createIndex({email: 1}).") }
        let options = try object(options, "The options").fields ?? []
        let standard = fields.map { "\($0.name)_\($0.value.stringValue ?? $0.value.text)" }.joined(separator: "_")
        var index = [JSONField("key", keys)]
        if !options.contains(where: { $0.name == "name" }) { index.append(JSONField("name", .string(standard))) }
        return .object(index + options)
    }

    /// One entry of bulkWrite as the command that does it.
    private static func bulkCommand(_ item: JSONValue, on name: JSONValue) throws -> String {
        guard let field = item.fields?.first, item.fields?.count == 1 else { throw ConnectionFailure("Each entry of bulkWrite has one name: insertOne, updateOne, updateMany, replaceOne, deleteOne or deleteMany.") }
        let value = try object(field.value, field.name)
        func filter() throws -> JSONValue {
            guard let filter = value["filter"] else { throw ConnectionFailure("\(field.name) in bulkWrite needs a filter; {} for every document.") }
            return try object(filter, "The filter")
        }
        switch field.name {
        case "insertOne":
            guard let document = value["document"] else { throw ConnectionFailure("insertOne in bulkWrite reads {insertOne: {document: {...}}}.") }
            return JSONValue.object(["insert": name, "documents": .array([try object(document, "The document")])]).text
        case "updateOne", "updateMany", "replaceOne":
            guard let change = value[field.name == "replaceOne" ? "replacement" : "update"] else {
                throw ConnectionFailure("\(field.name) in bulkWrite needs \(field.name == "replaceOne" ? "a replacement" : "an update").")
            }
            if case .object = change, (change.fields?.contains { $0.name.hasPrefix("$") } ?? false) == (field.name == "replaceOne") {
                throw ConnectionFailure(field.name == "replaceOne" ? "replaceOne takes the new document, not operators such as $set." : "\(field.name) takes operators such as {$set: {...}}.")
            }
            var entry = [JSONField("q", try filter()), JSONField("u", change)]
            if field.name == "updateMany" { entry.append(JSONField("multi", .bool(true))) }
            if value["upsert"] == .bool(true) { entry.append(JSONField("upsert", .bool(true))) }
            return JSONValue.object(["update": name, "updates": .array([.object(entry)])]).text
        case "deleteOne", "deleteMany":
            return JSONValue.object(["delete": name, "deletes": .array([.object(["q": try filter(), "limit": .number(field.name == "deleteOne" ? "1" : "0")])])]).text
        default: throw ConnectionFailure("\(field.name) is not known in bulkWrite.")
        }
    }

    /// The reply of a command as a result: its documents, its values, how many it changed, or its own fields.
    public static func result(ofReply json: String) throws -> QueryResult {
        let reply = try JSONValue(parsing: json)
        if let refusal = refusal(in: reply, needsMatch: false) { throw ConnectionFailure(refusal) }
        if let batch = reply["cursor"]?["firstBatch"]?.items { return result(of: batch) }
        if let values = reply["values"]?.items {
            return QueryResult(columns: [GridColumn(name: "value", typeName: "")], rows: values.map { [cell($0)] })
        }
        if reply["writeErrors"] == nil, let count = reply["nModified"]?.intValue ?? reply["n"]?.intValue, reply["cursor"] == nil, (reply.fields ?? []).allSatisfy({ ["n", "nModified", "ok", "upserted", "electionId", "opTime", "$clusterTime", "operationTime"].contains($0.name) }) {
            return QueryResult(rowsAffected: count)
        }
        let shown = (reply.fields ?? []).filter { !["$clusterTime", "operationTime"].contains($0.name) }
        return QueryResult(columns: shown.map { GridColumn(name: $0.name, typeName: "") }, rows: [shown.map { cell($0.value) }])
    }

    public static func result(of documents: [JSONValue]) -> QueryResult {
        let names = columns(of: documents)
        let kinds = kinds(of: documents)
        return QueryResult(columns: names.map { GridColumn(name: $0, typeName: typeName(kinds[$0] ?? .unknown)) }, rows: rows(of: documents, columns: names))
    }
}
