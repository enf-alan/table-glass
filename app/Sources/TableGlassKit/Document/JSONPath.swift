import Foundation

/// One step into a JSON value: a field of an object or a place in an array.
public enum JSONStep: Hashable, Sendable {
    case key(String)
    case place(Int)
}

/// Reading and changing a value inside a JSON value. Changes give a new value.
extension JSONValue {
    public subscript(path: ArraySlice<JSONStep>) -> JSONValue? {
        guard let step = path.first else { return self }
        switch step {
        case .key(let name): return self[name]?[path.dropFirst()]
        case .place(let place):
            guard let items, items.indices.contains(place) else { return nil }
            return items[place][path.dropFirst()]
        }
    }

    /// `change` gets the value at the path; `nil` from it takes the value away.
    /// A path that leads nowhere changes nothing.
    public func changing(_ path: ArraySlice<JSONStep>, _ change: (JSONValue) -> JSONValue?) -> JSONValue? {
        guard let step = path.first else { return change(self) }
        switch (step, self) {
        case (.key(let name), .object(var fields)):
            guard let index = fields.firstIndex(where: { $0.name == name }) else { return self }
            if let new = fields[index].value.changing(path.dropFirst(), change) { fields[index].value = new } else { fields.remove(at: index) }
            return .object(fields)
        case (.place(let place), .array(var items)):
            guard items.indices.contains(place) else { return self }
            if let new = items[place].changing(path.dropFirst(), change) { items[place] = new } else { items.remove(at: place) }
            return .array(items)
        default: return self
        }
    }

    /// The value over several indented lines, as it is shown to read and edit.
    public var prettyText: String {
        var out = ""
        write(depth: 0, to: &out)
        return out
    }

    private func write(depth: Int, to out: inout String) {
        func lines<T>(_ parts: [T], _ open: String, _ close: String, _ one: (T, inout String) -> Void) {
            guard !parts.isEmpty else {
                out += open + close
                return
            }
            out += open
            for (index, part) in parts.enumerated() {
                out += (index > 0 ? "," : "") + "\n" + String(repeating: "  ", count: depth + 1)
                one(part, &out)
            }
            out += "\n" + String(repeating: "  ", count: depth) + close
        }
        switch self {
        case .array(let items): lines(items, "[", "]") { $0.write(depth: depth + 1, to: &$1) }
        case .object(let fields):
            // ObjectId, dates and the like stay on one line.
            if leafText != nil {
                out += text
            } else {
                lines(fields, "{", "}") { field, out in
                    out += Self.quoted(field.name) + ": "
                    field.value.write(depth: depth + 1, to: &out)
                }
            }
        default: out += text
        }
    }

    /// The text of a value that holds no others; `nil` for an object or an array.
    /// `{"$oid": "..."}` and the like are one value of MongoDB and not an object.
    public var leafText: String? {
        switch self {
        case .null, .bool: return text
        case .array: return nil
        default:
            guard case .json = MongoText.cell(self) else { return MongoText.cell(self).copyText }
            return wrapperName == nil ? nil : text
        }
    }

    /// Binary data, a pattern and the like, which MongoDB's JSON writes as an object with one $ field.
    public var wrapperName: String? {
        guard let fields, fields.count == 1 else { return nil }
        return Self.wrappers[fields[0].name]
    }

    private static let wrappers = [
        "$binary": "Binary", "$uuid": "UUID", "$regularExpression": "Regex", "$timestamp": "Timestamp", "$minKey": "MinKey", "$maxKey": "MaxKey",
        "$code": "Code", "$symbol": "Symbol", "$dbPointer": "DBPointer", "$numberInt": "Number", "$numberDouble": "Number", "$date": "Date",
    ]

    /// The first name an object has twice, here or further in.
    var doubledName: String? {
        switch self {
        case .array(let items): return items.lazy.compactMap(\.doubledName).first
        case .object(let fields):
            var seen = Set<String>()
            for field in fields {
                if !seen.insert(field.name).inserted { return field.name }
                if let inner = field.value.doubledName { return inner }
            }
            return nil
        default: return nil
        }
    }
}
