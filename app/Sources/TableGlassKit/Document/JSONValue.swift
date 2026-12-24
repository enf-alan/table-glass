import Foundation

/// A JSON value that keeps the order of an object's fields and the exact text of its numbers.
public indirect enum JSONValue: Equatable, Sendable {
    case null
    case bool(Bool)
    /// The number as it was written.
    case number(String)
    case string(String)
    case array([JSONValue])
    case object([JSONField])

    public subscript(name: String) -> JSONValue? {
        guard case .object(let fields) = self else { return nil }
        return fields.first { $0.name == name }?.value
    }

    public var fields: [JSONField]? {
        if case .object(let fields) = self { return fields }
        return nil
    }

    public var items: [JSONValue]? {
        if case .array(let items) = self { return items }
        return nil
    }

    public var stringValue: String? {
        if case .string(let text) = self { return text }
        return nil
    }

    public var intValue: Int? {
        if case .number(let text) = self { return Int(text) ?? Double(text).flatMap { Int(exactly: $0) } }
        return nil
    }

    public static func object(_ pairs: KeyValuePairs<String, JSONValue>) -> JSONValue {
        .object(pairs.map { JSONField($0.key, $0.value) })
    }

    static func quoted(_ text: String) -> String {
        var out = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if scalar.value < 0x20 {
                    out += String(format: "\\u%04x", scalar.value)
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        return out + "\""
    }

    /// The value as JSON on one line.
    public var text: String {
        switch self {
        case .null: "null"
        case .bool(let flag): flag ? "true" : "false"
        case .number(let text): text
        case .string(let text): Self.quoted(text)
        case .array(let items): "[" + items.map(\.text).joined(separator: ", ") + "]"
        case .object(let fields): "{" + fields.map { Self.quoted($0.name) + ": " + $0.value.text }.joined(separator: ", ") + "}"
        }
    }

    /// Reads JSON, and what a MongoDB shell accepts on top of it: field names without quotes, single quotes,
    /// a comma before a closing bracket, comments, /regex/ and constructors such as ObjectId("...").
    public init(parsing text: String) throws {
        var parser = JSONReader(text)
        self = try parser.whole()
    }

    /// The values of a list written without its brackets, such as the arguments of a call.
    public static func list(parsing text: String) throws -> [JSONValue] {
        var parser = JSONReader("[" + text + "\n]")
        guard case .array(let items) = try parser.whole() else { return [] }
        return items
    }
}

public struct JSONField: Equatable, Sendable {
    public var name: String
    public var value: JSONValue

    public init(_ name: String, _ value: JSONValue) {
        self.name = name
        self.value = value
    }
}

struct JSONReader {
    private let characters: [Character]
    private var index = 0

    init(_ text: String) {
        characters = Array(text)
    }

    private func failure(_ what: String) -> ConnectionFailure {
        let near = String(characters[min(index, characters.count)...].prefix(12)).trimmingCharacters(in: .whitespacesAndNewlines)
        let line = characters[..<min(index, characters.count)].count { $0.isNewline } + 1
        return ConnectionFailure(near.isEmpty ? "\(what), but the text ends." : line > 1 ? "\(what) in line \(line), at \"\(near)\"." : "\(what) at \"\(near)\".")
    }

    private var current: Character? { index < characters.count ? characters[index] : nil }

    private mutating func skipSpace() {
        while let character = current {
            if character.isWhitespace {
                index += 1
            } else if character == "/", index + 1 < characters.count, characters[index + 1] == "/" {
                while let c = current, !c.isNewline { _ = c; index += 1 }
            } else if character == "/", index + 1 < characters.count, characters[index + 1] == "*" {
                index += 2
                while index < characters.count, !(characters[index] == "*" && index + 1 < characters.count && characters[index + 1] == "/") { index += 1 }
                index = min(index + 2, characters.count)
            } else {
                return
            }
        }
    }

    mutating func whole() throws -> JSONValue {
        let value = try self.value()
        skipSpace()
        guard current == nil else { throw failure("Nothing more was expected") }
        return value
    }

    private mutating func expect(_ character: Character) throws {
        skipSpace()
        guard current == character else { throw failure("\"\(character)\" was expected") }
        index += 1
    }

    private mutating func value() throws -> JSONValue {
        skipSpace()
        guard let character = current else { throw failure("A value was expected") }
        switch character {
        case "{": return try object()
        case "[": return try array(closing: "]")
        case "\"", "'": return .string(try string())
        case "/": return try regex()
        default:
            if character.isNumber || character == "-" || character == "+" || character == "." { return try number() }
            if character.isLetter || character == "_" || character == "$" { return try word() }
            throw failure("A value was expected")
        }
    }

    private mutating func object() throws -> JSONValue {
        index += 1
        var fields: [JSONField] = []
        while true {
            skipSpace()
            if current == "}" {
                index += 1
                return .object(fields)
            }
            let name: String
            if current == "\"" || current == "'" {
                name = try string()
            } else {
                let start = index
                while let c = current, c.isLetter || c.isNumber || c == "_" || c == "$" || c == "." || c == "-" { index += 1 }
                guard index > start else { throw failure("A field name was expected") }
                name = String(characters[start..<index])
            }
            try expect(":")
            fields.append(JSONField(name, try value()))
            skipSpace()
            if current == "," {
                index += 1
            } else if current != "}" {
                throw failure("\",\" or \"}\" was expected")
            }
        }
    }

    private mutating func array(closing: Character) throws -> JSONValue {
        index += 1
        var items: [JSONValue] = []
        while true {
            skipSpace()
            if current == closing {
                index += 1
                return .array(items)
            }
            items.append(try value())
            skipSpace()
            if current == "," {
                index += 1
            } else if current != closing {
                throw failure("\",\" or \"\(closing)\" was expected")
            }
        }
    }

    private mutating func string() throws -> String {
        let quote = characters[index]
        index += 1
        var out = ""
        while let character = current {
            index += 1
            if character == quote { return out }
            guard character == "\\" else {
                out.append(character)
                continue
            }
            guard let escaped = current else { break }
            index += 1
            switch escaped {
            case "n": out.append("\n")
            case "r": out.append("\r")
            case "t": out.append("\t")
            case "b": out.append("\u{8}")
            case "f": out.append("\u{C}")
            case "u":
                var units: [UInt16] = []
                func unit(at start: Int) -> UInt16? {
                    guard start + 4 <= characters.count else { return nil }
                    return UInt16(String(characters[start..<start + 4]), radix: 16)
                }
                guard let first = unit(at: index) else { throw failure("Four hex digits were expected after \\u") }
                units.append(first)
                index += 4
                // A pair of escapes can stand for one character.
                if (0xD800...0xDBFF).contains(first), index + 6 <= characters.count, characters[index] == "\\", characters[index + 1] == "u", let second = unit(at: index + 2) {
                    units.append(second)
                    index += 6
                }
                out += String(decoding: units, as: UTF16.self)
            default: out.append(escaped)
            }
        }
        throw failure("The end of the text in quotes was expected")
    }

    private mutating func number() throws -> JSONValue {
        let start = index
        while let c = current, c.isNumber || "+-.eE".contains(c) { index += 1 }
        var text = String(characters[start..<index])
        if text.hasPrefix("+") { text.removeFirst() }
        guard Double(text) != nil, text.last?.isNumber == true else {
            index = start
            throw failure("A number was expected")
        }
        return .number(text)
    }

    private mutating func regex() throws -> JSONValue {
        index += 1
        var pattern = ""
        while let character = current, character != "/" {
            if character == "\\", index + 1 < characters.count {
                pattern.append(character)
                index += 1
                pattern.append(characters[index])
            } else {
                pattern.append(character)
            }
            index += 1
        }
        guard current == "/" else { throw failure("The closing \"/\" of the pattern was expected") }
        index += 1
        let start = index
        while let c = current, c.isLetter { index += 1 }
        return .object(["$regularExpression": .object(["pattern": .string(pattern), "options": .string(String(String(characters[start..<index]).sorted()))])])
    }

    private mutating func word() throws -> JSONValue {
        let start = index
        while let c = current, c.isLetter || c.isNumber || c == "_" || c == "$" { index += 1 }
        let name = String(characters[start..<index])
        switch name {
        case "true": return .bool(true)
        case "false": return .bool(false)
        case "null", "undefined": return .null
        case "new":
            skipSpace()
            return try word()
        case "Infinity", "NaN": return .object(["$numberDouble": .string(name)])
        default: break
        }
        skipSpace()
        guard current == "(" else {
            index = start
            throw failure("A value was expected; text goes in quotes")
        }
        guard case .array(let arguments) = try array(closing: ")") else { return .null }
        func text(_ value: JSONValue?) -> String? {
            switch value {
            case .string(let text): text
            case .number(let text): text
            default: nil
            }
        }
        func wrap(_ key: String, _ hint: String) throws -> JSONValue {
            guard arguments.count == 1, let inner = text(arguments[0]) else { throw ConnectionFailure("\(name) takes one value, such as \(hint).") }
            return .object([JSONField(key, .string(inner))])
        }
        switch name {
        case "ObjectId": return try wrap("$oid", "ObjectId(\"665f1c2ab7e4a1d2c3f4a5b6\")")
        case "ISODate", "Date":
            if arguments.isEmpty { return .object(["$date": .string(ISO8601DateFormatter().string(from: Date()))]) }
            return try wrap("$date", "ISODate(\"2026-01-31T09:00:00Z\")")
        case "NumberLong", "Long": return try wrap("$numberLong", "NumberLong(42)")
        case "NumberInt", "Int32": return try wrap("$numberInt", "NumberInt(42)")
        case "NumberDecimal", "Decimal128": return try wrap("$numberDecimal", "NumberDecimal(\"9.99\")")
        case "UUID": return try wrap("$uuid", "UUID(\"3b241101-e2bb-4255-8caf-4136c566a962\")")
        case "Timestamp":
            guard arguments.count == 2, case .number = arguments[0], case .number = arguments[1] else { throw ConnectionFailure("Timestamp takes two numbers: Timestamp(1700000000, 1).") }
            return .object(["$timestamp": .object(["t": arguments[0], "i": arguments[1]])])
        case "BinData":
            guard arguments.count == 2, case .number(let kind) = arguments[0], let type = Int(kind), case .string(let data) = arguments[1] else {
                throw ConnectionFailure("BinData takes a number and base64 text: BinData(0, \"AQID\").")
            }
            return .object(["$binary": .object(["base64": .string(data), "subType": .string(String(format: "%02x", type))])])
        case "MinKey": return .object(["$minKey": .number("1")])
        case "MaxKey": return .object(["$maxKey": .number("1")])
        default:
            throw ConnectionFailure("\(name)(...) is not known here. Use ObjectId, ISODate, NumberLong, NumberInt, NumberDecimal, UUID, Timestamp or BinData.")
        }
    }
}
