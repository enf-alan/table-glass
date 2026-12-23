import Foundation

/// Reads a JSON file as rows: an array of objects, one object per row, or objects one after another.
/// Keys keep the order they have in the file and numbers their digits, which Foundation's reader would not keep.
public enum JSONRows {
    public struct File: Equatable, Sendable {
        public var columns: [String]
        public var rows: [[GridValue]]
    }

    public struct Failure: Error, Equatable, LocalizedError {
        public let message: String
        public var errorDescription: String? { message }
    }

    public static func read(_ text: String) throws -> File {
        var parser = Parser(bytes: Array(text.utf8))
        let objects = try parser.objects()
        var columns: [String] = []
        var place: [String: Int] = [:]
        for object in objects {
            for (key, _) in object where place[key] == nil {
                place[key] = columns.count
                columns.append(key)
            }
        }
        let rows = objects.map { object in
            var row = [GridValue](repeating: .null, count: columns.count)
            for (key, value) in object {
                if let index = place[key] { row[index] = value }
            }
            return row
        }
        return File(columns: columns, rows: rows)
    }

    private struct Parser {
        let bytes: [UInt8]
        var index = 0

        func fail(_ what: String) -> Failure {
            let line = bytes[..<min(index, bytes.count)].reduce(1) { $1 == 10 ? $0 + 1 : $0 }
            return Failure(message: "The file is not valid JSON: \(what) in line \(line).")
        }

        mutating func skipSpace() {
            while index < bytes.count, bytes[index] == 32 || bytes[index] == 9 || bytes[index] == 10 || bytes[index] == 13 { index += 1 }
        }

        /// The rows of the file.
        mutating func objects() throws -> [[(String, GridValue)]] {
            // A byte order mark is not part of the text.
            if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { index = 3 }
            skipSpace()
            guard index < bytes.count else { throw Failure(message: "The file is empty.") }
            var out: [[(String, GridValue)]] = []
            if bytes[index] == UInt8(ascii: "[") {
                index += 1
                skipSpace()
                if index < bytes.count, bytes[index] == UInt8(ascii: "]") {
                    index += 1
                } else {
                    while true {
                        skipSpace()
                        guard index < bytes.count else { throw fail("the array is not closed") }
                        guard bytes[index] == UInt8(ascii: "{") else {
                            throw Failure(message: "Item \(out.count + 1) of the array is not an object. The file must hold one object per row.")
                        }
                        out.append(try object())
                        skipSpace()
                        guard index < bytes.count else { throw fail("the array is not closed") }
                        if bytes[index] == UInt8(ascii: ",") {
                            index += 1
                        } else if bytes[index] == UInt8(ascii: "]") {
                            index += 1
                            break
                        } else {
                            throw fail("a comma or ] is missing after item \(out.count)")
                        }
                    }
                }
                skipSpace()
                if index < bytes.count { throw fail("there is text after the end of the array") }
                return out
            }
            // Objects one after another, as line-delimited JSON has them.
            while index < bytes.count {
                guard bytes[index] == UInt8(ascii: "{") else {
                    throw Failure(message: "The file must hold an array of objects, or objects one after another: one object per row.")
                }
                out.append(try object())
                skipSpace()
                if index < bytes.count, bytes[index] == UInt8(ascii: ",") { index += 1 }
                skipSpace()
            }
            return out
        }

        mutating func object() throws -> [(String, GridValue)] {
            index += 1
            var out: [(String, GridValue)] = []
            skipSpace()
            if index < bytes.count, bytes[index] == UInt8(ascii: "}") {
                index += 1
                return out
            }
            while true {
                skipSpace()
                guard index < bytes.count, bytes[index] == UInt8(ascii: "\"") else { throw fail("a key in quotes is missing") }
                let key = try string()
                skipSpace()
                guard index < bytes.count, bytes[index] == UInt8(ascii: ":") else { throw fail("a colon is missing after the key \"\(key)\"") }
                index += 1
                skipSpace()
                out.append((key, try value()))
                skipSpace()
                guard index < bytes.count else { throw fail("an object is not closed") }
                if bytes[index] == UInt8(ascii: ",") {
                    index += 1
                } else if bytes[index] == UInt8(ascii: "}") {
                    index += 1
                    return out
                } else {
                    throw fail("a comma or } is missing after the key \"\(key)\"")
                }
            }
        }

        /// A value of a row. An object or an array inside a row stays JSON text.
        mutating func value() throws -> GridValue {
            guard index < bytes.count else { throw fail("a value is missing") }
            switch bytes[index] {
            case UInt8(ascii: "\""):
                return .text(try string())
            case UInt8(ascii: "{"), UInt8(ascii: "["):
                let start = index
                try skipNested()
                return .json(String(decoding: bytes[start..<index], as: UTF8.self))
            case UInt8(ascii: "t"):
                try word("true")
                return .bool(true)
            case UInt8(ascii: "f"):
                try word("false")
                return .bool(false)
            case UInt8(ascii: "n"):
                try word("null")
                return .null
            default:
                let start = index
                while index < bytes.count, "+-0123456789.eE".utf8.contains(bytes[index]) { index += 1 }
                guard index > start, Double(String(decoding: bytes[start..<index], as: UTF8.self)) != nil else { throw fail("a value is not understood") }
                return .number(String(decoding: bytes[start..<index], as: UTF8.self))
            }
        }

        mutating func word(_ word: String) throws {
            let wanted = Array(word.utf8)
            guard index + wanted.count <= bytes.count, Array(bytes[index..<index + wanted.count]) == wanted else { throw fail("a value is not understood") }
            index += wanted.count
        }

        /// Steps over an object or array, minding the strings in it.
        mutating func skipNested() throws {
            var depth = 0
            while index < bytes.count {
                switch bytes[index] {
                case UInt8(ascii: "\""):
                    _ = try string()
                    continue
                case UInt8(ascii: "{"), UInt8(ascii: "["):
                    depth += 1
                case UInt8(ascii: "}"), UInt8(ascii: "]"):
                    depth -= 1
                    if depth == 0 {
                        index += 1
                        return
                    }
                default:
                    break
                }
                index += 1
            }
            throw fail("an object or array is not closed")
        }

        mutating func string() throws -> String {
            index += 1
            var out: [UInt8] = []
            while index < bytes.count {
                let c = bytes[index]
                index += 1
                if c == UInt8(ascii: "\"") { return String(decoding: out, as: UTF8.self) }
                guard c == UInt8(ascii: "\\") else {
                    out.append(c)
                    continue
                }
                guard index < bytes.count else { break }
                let e = bytes[index]
                index += 1
                switch e {
                case UInt8(ascii: "n"): out.append(10)
                case UInt8(ascii: "r"): out.append(13)
                case UInt8(ascii: "t"): out.append(9)
                case UInt8(ascii: "b"): out.append(8)
                case UInt8(ascii: "f"): out.append(12)
                case UInt8(ascii: "u"):
                    var unit = try hex4()
                    // Two escapes together can make one character.
                    if (0xD800...0xDBFF).contains(unit), index + 1 < bytes.count, bytes[index] == UInt8(ascii: "\\"), bytes[index + 1] == UInt8(ascii: "u") {
                        index += 2
                        let low = try hex4()
                        if (0xDC00...0xDFFF).contains(low) {
                            unit = 0x10000 + ((unit - 0xD800) << 10) + (low - 0xDC00)
                        }
                    }
                    out.append(contentsOf: Array(String(Unicode.Scalar(unit) ?? "\u{FFFD}").utf8))
                default: out.append(e)
                }
            }
            throw fail("a text is not closed")
        }

        mutating func hex4() throws -> UInt32 {
            guard index + 4 <= bytes.count, let unit = UInt32(String(decoding: bytes[index..<index + 4], as: UTF8.self), radix: 16) else {
                throw fail("a \\u escape is not complete")
            }
            index += 4
            return unit
        }
    }
}
