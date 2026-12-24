import Foundation

/// One value of a JSON text. Objects keep the order of their keys and numbers keep their digits,
/// so that a value shown and written back is the value that was read.
public final class JSONNode: Identifiable {
    public enum Kind: String, Sendable {
        case object, array, string, number, bool, null
    }

    /// The key, when the value is a member of an object.
    public var key: String?
    public var kind: Kind
    /// A string's text, a number's digits, or "true" / "false".
    public var text: String
    public var children: [JSONNode]
    public var isOpen = true

    public init(key: String? = nil, kind: Kind, text: String = "", children: [JSONNode] = []) {
        self.key = key
        self.kind = kind
        self.text = text
        self.children = children
    }

    public var isContainer: Bool { kind == .object || kind == .array }
}

public enum JSONTree {
    public struct Failure: Error, Equatable, LocalizedError {
        public let message: String
        public var errorDescription: String? { message }
    }

    public static func parse(_ text: String) throws -> JSONNode {
        var parser = Parser(bytes: Array(text.utf8))
        parser.skipSpace()
        guard parser.index < parser.bytes.count else { throw Failure(message: "There is no JSON here: the value is empty.") }
        let node = try parser.value()
        parser.skipSpace()
        guard parser.index == parser.bytes.count else { throw parser.fail("text after the end of the value") }
        return node
    }

    /// True for text a JSON number may have.
    public static func isNumber(_ text: String) -> Bool {
        text.range(of: #"^-?(0|[1-9][0-9]*)(\.[0-9]+)?([eE][+-]?[0-9]+)?$"#, options: .regularExpression) != nil
    }

    /// The value as text: on several indented lines, or with no space at all.
    public static func text(_ node: JSONNode, pretty: Bool) -> String {
        var out = ""
        write(node, pretty: pretty, depth: 0, to: &out)
        return out
    }

    private static func write(_ node: JSONNode, pretty: Bool, depth: Int, to out: inout String) {
        switch node.kind {
        case .null: out += "null"
        case .bool: out += node.text == "true" ? "true" : "false"
        case .number: out += node.text
        case .string: out += quoted(node.text)
        case .object, .array:
            let open = node.kind == .object ? "{" : "[", close = node.kind == .object ? "}" : "]"
            guard !node.children.isEmpty else {
                out += open + close
                return
            }
            out += open
            for (place, child) in node.children.enumerated() {
                if place > 0 { out += "," }
                if pretty { out += "\n" + String(repeating: "  ", count: depth + 1) }
                if node.kind == .object { out += quoted(child.key ?? "") + (pretty ? ": " : ":") }
                write(child, pretty: pretty, depth: depth + 1, to: &out)
            }
            if pretty { out += "\n" + String(repeating: "  ", count: depth) }
            out += close
        }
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

    private struct Parser {
        let bytes: [UInt8]
        var index = 0
        var depth = 0

        func fail(_ what: String) -> Failure {
            let before = bytes[..<min(index, bytes.count)]
            let line = before.reduce(1) { $1 == 10 ? $0 + 1 : $0 }
            let column = before.count - (before.lastIndex(of: 10).map { $0 + 1 } ?? 0) + 1
            return Failure(message: "Not valid JSON: \(what) at line \(line), column \(column).")
        }

        mutating func skipSpace() {
            while index < bytes.count, bytes[index] == 32 || bytes[index] == 9 || bytes[index] == 10 || bytes[index] == 13 { index += 1 }
        }

        mutating func value() throws -> JSONNode {
            guard index < bytes.count else { throw fail("the text ends where a value should be") }
            switch bytes[index] {
            case UInt8(ascii: "{"): return try container(.object, close: UInt8(ascii: "}"))
            case UInt8(ascii: "["): return try container(.array, close: UInt8(ascii: "]"))
            case UInt8(ascii: "\""): return JSONNode(kind: .string, text: try string())
            case UInt8(ascii: "t"):
                try word("true")
                return JSONNode(kind: .bool, text: "true")
            case UInt8(ascii: "f"):
                try word("false")
                return JSONNode(kind: .bool, text: "false")
            case UInt8(ascii: "n"):
                try word("null")
                return JSONNode(kind: .null)
            default:
                let start = index
                while index < bytes.count, "+-.eE0123456789".utf8.contains(bytes[index]) { index += 1 }
                let digits = String(decoding: bytes[start..<index], as: UTF8.self)
                guard JSONTree.isNumber(digits) else {
                    index = start
                    throw fail("something that is not a value")
                }
                return JSONNode(kind: .number, text: digits)
            }
        }

        mutating func container(_ kind: JSONNode.Kind, close: UInt8) throws -> JSONNode {
            depth += 1
            defer { depth -= 1 }
            guard depth <= 200 else { throw fail("values nested more than 200 deep") }
            index += 1
            let node = JSONNode(kind: kind)
            skipSpace()
            if index < bytes.count, bytes[index] == close {
                index += 1
                return node
            }
            while true {
                skipSpace()
                var key: String?
                if kind == .object {
                    guard index < bytes.count, bytes[index] == UInt8(ascii: "\"") else { throw fail("a key in quotes is missing") }
                    key = try string()
                    skipSpace()
                    guard index < bytes.count, bytes[index] == UInt8(ascii: ":") else { throw fail("a colon is missing after a key") }
                    index += 1
                    skipSpace()
                }
                let child = try value()
                child.key = key
                node.children.append(child)
                skipSpace()
                guard index < bytes.count else { throw fail("the text ends inside \(kind == .object ? "an object" : "an array")") }
                if bytes[index] == UInt8(ascii: ",") {
                    index += 1
                } else if bytes[index] == close {
                    index += 1
                    return node
                } else {
                    throw fail("a comma or the closing bracket is missing")
                }
            }
        }

        mutating func word(_ word: String) throws {
            let end = index + word.utf8.count
            guard end <= bytes.count, bytes[index..<end].elementsEqual(word.utf8) else { throw fail("something that is not a value") }
            index = end
        }

        mutating func string() throws -> String {
            index += 1
            var out: [UInt8] = []
            while index < bytes.count {
                let byte = bytes[index]
                if byte == UInt8(ascii: "\"") {
                    index += 1
                    return String(decoding: out, as: UTF8.self)
                }
                if byte < 0x20 { throw fail("a line break or control character inside quotes") }
                if byte != UInt8(ascii: "\\") {
                    out.append(byte)
                    index += 1
                    continue
                }
                index += 1
                guard index < bytes.count else { break }
                let escape = bytes[index]
                index += 1
                switch escape {
                case UInt8(ascii: "\""), UInt8(ascii: "\\"), UInt8(ascii: "/"): out.append(escape)
                case UInt8(ascii: "b"): out.append(8)
                case UInt8(ascii: "f"): out.append(12)
                case UInt8(ascii: "n"): out.append(10)
                case UInt8(ascii: "r"): out.append(13)
                case UInt8(ascii: "t"): out.append(9)
                case UInt8(ascii: "u"):
                    var unit = try hex4()
                    if (0xD800...0xDBFF).contains(unit), index + 1 < bytes.count, bytes[index] == UInt8(ascii: "\\"), bytes[index + 1] == UInt8(ascii: "u") {
                        let saved = index
                        index += 2
                        let low = try hex4()
                        if (0xDC00...0xDFFF).contains(low) {
                            unit = 0x10000 + ((unit - 0xD800) << 10) + (low - 0xDC00)
                        } else {
                            index = saved
                        }
                    }
                    out.append(contentsOf: String(Character(Unicode.Scalar(unit) ?? "\u{FFFD}")).utf8)
                default:
                    index -= 1
                    throw fail("an escape that JSON does not have")
                }
            }
            throw fail("a quote is not closed")
        }

        mutating func hex4() throws -> UInt32 {
            guard index + 4 <= bytes.count, let unit = UInt32(String(decoding: bytes[index..<index + 4], as: UTF8.self), radix: 16) else {
                throw fail("\\u needs four hex digits")
            }
            index += 4
            return unit
        }
    }
}
