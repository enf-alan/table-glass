import AppKit
import Observation

/// The Quick Look Editor of one cell: the whole value, in a view that suits it, with edits going back
/// to the cell as a pending change.
@MainActor
@Observable
public final class QuickLookModel {
    public enum Tab: String, Sendable {
        case text = "Text"
        /// A JSON value as text.
        case raw = "Raw"
        case tree = "Tree"
        /// A list of JSON objects as rows and columns.
        case table = "Table"
        /// A geometry value on a map.
        case map = "Map"
        case image = "Image"
        case pdf = "Pdf"
        /// The bytes of binary data.
        case bytes = "Bytes"
    }

    public let column: String
    public let typeName: String
    /// The row's number on the page, from 1.
    public let rowNumber: Int
    public let tabs: [Tab]
    public var tab: Tab
    public let data: Data?
    public let image: NSImage?
    public let geometry: Geometry?
    /// "Show pins" on the map.
    public var showsPins = true
    /// Why the value cannot be changed here; nil when it can.
    public let lockReason: String?
    public var isEditable: Bool { lockReason == nil }

    /// The value as text, as it is being edited.
    public private(set) var text: String
    /// What the cell holds while nothing was typed: "NULL", "EMPTY" or "DEFAULT".
    public private(set) var placeholder: String?
    public private(set) var problem: String?
    /// Where the caret is in the text, from 1.
    public var caret = (line: 1, column: 1)

    public private(set) var root: JSONNode?
    public private(set) var treeProblem: String?
    /// Counts changes of the tree, for the view.
    public private(set) var treeRevision = 0
    public var selectedNode: JSONNode.ID?

    /// Puts edited text in the cell.
    private let write: (String) -> Void

    public init(column: String, typeName: String, rowNumber: Int, value: GridValue?, lockReason: String?, write: @escaping (String) -> Void) {
        self.column = column
        self.typeName = typeName
        self.rowNumber = rowNumber
        self.write = write
        var tabs: [Tab] = []
        var data: Data?
        var image: NSImage?
        var lock = lockReason
        var text = ""
        var placeholder: String?
        geometry = Geometry.isGeometry(type: typeName) ? Geometry(value) : nil
        switch value {
        case .some(let raw) where geometry != nil:
            text = geometry!.wkt
            tabs = [.map, .text]
            // The bytes of MySQL's geometry cannot be typed as text; PostGIS reads WKT.
            if case .binary(let bytes) = raw {
                data = bytes
                tabs.append(.bytes)
                lock = lock ?? "Geometry of MySQL is shown here but not edited."
            }
        case .binary(let bytes):
            data = bytes
            // A PDF is shown as pages, not as the picture AppKit can also make of it.
            if bytes.starts(with: Array("%PDF-".utf8)) {
                tabs.append(.pdf)
            } else if let picture = NSImage(data: bytes), picture.isValid, picture.size.width > 0 {
                image = picture
                tabs.append(.image)
            }
            tabs.append(.bytes)
            text = String(data: bytes, encoding: .utf8) ?? ""
            if !text.isEmpty, !bytes.contains(0) { tabs.append(.text) }
            lock = lock ?? "Binary data is shown here but not edited."
        case .json(let raw):
            text = raw
            tabs = [.raw, .tree, .table]
        case .none:
            placeholder = "DEFAULT"
            tabs = [.text]
        case .some(let other):
            text = other.isPlaceholder ? "" : other.copyText
            if other.isPlaceholder { placeholder = other.display }
            let start = text.drop { $0 == " " || $0 == "\n" || $0 == "\t" }.first
            if typeName.lowercased().contains("json") || ((start == "{" || start == "[") && (try? JSONTree.parse(text)) != nil) {
                tabs = [.raw, .tree, .table]
            } else {
                tabs = [.text]
            }
        }
        self.text = text
        self.placeholder = placeholder
        self.tabs = tabs
        self.tab = tabs[0]
        self.data = data
        self.image = image
        self.lockReason = lock
    }

    public var isJSON: Bool { tabs.contains(.tree) }

    /// "3 lines, 120 characters" or the size of binary data.
    public var size: String {
        if let data {
            return ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file)
        }
        let count = text.count
        return "\(count) character\(count == 1 ? "" : "s")"
    }

    // MARK: Text

    /// Text typed in the editor.
    public func setText(_ new: String) {
        guard new != text else { return }
        guard isEditable else { return }
        text = new
        placeholder = nil
        problem = nil
        write(new)
    }

    public func pretty() { reformat(pretty: true) }
    public func minify() { reformat(pretty: false) }

    private func reformat(pretty: Bool) {
        do {
            let new = JSONTree.text(try JSONTree.parse(text), pretty: pretty)
            if isEditable {
                setText(new)
            } else {
                // A value that cannot be changed is still shown the way that was asked for.
                text = new
            }
            problem = nil
        } catch {
            problem = error.localizedDescription
        }
    }

    // MARK: Tree

    public func show(_ tab: Tab) {
        self.tab = tab
        if tab == .tree { readTree() }
    }

    /// The JSON as a table: an object of a list is a row, its keys are the columns; a single object is one row,
    /// other values stand in a column "value". Nil when the text is no JSON.
    public var jsonTable: (columns: [String], rows: [[String?]])? {
        guard let top = try? JSONTree.parse(text) else { return nil }
        let items = top.kind == .array ? top.children : [top]
        var columns: [String] = []
        var known = Set<String>()
        for item in items where item.kind == .object {
            for child in item.children where known.insert(child.key ?? "").inserted { columns.append(child.key ?? "") }
        }
        let hasPlain = items.contains { $0.kind != .object }
        func shown(_ node: JSONNode) -> String { node.isContainer ? JSONTree.text(node, pretty: false) : node.kind == .null ? "null" : node.text }
        let rows = items.prefix(Self.tableRows).map { item -> [String?] in
            let cells = columns.map { name in item.kind == .object ? item.children.last { $0.key == name }.map(shown) : nil }
            return hasPlain ? cells + [item.kind == .object ? nil : shown(item)] : cells
        }
        return (hasPlain ? columns + ["value"] : columns, Array(rows))
    }

    static let tableRows = 1000

    /// Reads the text as it is now into the tree.
    public func readTree() {
        do {
            root = try JSONTree.parse(text)
            treeProblem = nil
        } catch {
            root = nil
            treeProblem = text.isEmpty ? "The cell holds no JSON\(placeholder.map { ": it is \($0)" } ?? "")." : error.localizedDescription
        }
        selectedNode = nil
        treeRevision += 1
    }

    /// One line of the tree as it is shown.
    public struct Line: Identifiable {
        public let node: JSONNode
        public let depth: Int
        /// The place in an array, when the value is an item of one.
        public let place: Int?
        public var id: JSONNode.ID { node.id }
    }

    public var lines: [Line] {
        var out: [Line] = []
        func walk(_ node: JSONNode, depth: Int, place: Int?) {
            out.append(Line(node: node, depth: depth, place: place))
            guard node.isContainer, node.isOpen else { return }
            for (index, child) in node.children.enumerated() {
                walk(child, depth: depth + 1, place: node.kind == .array ? index : nil)
            }
        }
        if let root { walk(root, depth: 0, place: nil) }
        return out
    }

    public func toggle(_ node: JSONNode) {
        node.isOpen.toggle()
        treeRevision += 1
    }

    public func setKey(_ key: String, of node: JSONNode) {
        guard isEditable, node.key != nil, node.key != key else { return }
        if let parent = parent(of: node), parent.children.contains(where: { $0 !== node && $0.key == key }) {
            problem = "The object already has a key \"\(key)\"."
            treeRevision += 1
            return
        }
        node.key = key
        treeChanged()
    }

    public func setValue(_ value: String, of node: JSONNode) {
        guard isEditable, !node.isContainer, node.kind != .null, node.text != value else { return }
        if node.kind == .number, !JSONTree.isNumber(value) {
            problem = "\"\(value)\" is not a number. Change the type to String to keep it as text."
            treeRevision += 1
            return
        }
        if node.kind == .bool, value != "true", value != "false" {
            problem = "A boolean is true or false."
            treeRevision += 1
            return
        }
        node.text = value
        treeChanged()
    }

    /// The type menu of a line: String, Boolean, Number or Null. The text is kept where it fits the new type.
    public func setKind(_ kind: JSONNode.Kind, of node: JSONNode) {
        guard isEditable, node.kind != kind else { return }
        let old = node.isContainer || node.kind == .null ? "" : node.text
        node.children = []
        node.kind = kind
        switch kind {
        case .string: node.text = old
        case .number: node.text = JSONTree.isNumber(old) ? old : old == "true" ? "1" : "0"
        case .bool: node.text = old == "true" || (JSONTree.isNumber(old) && Double(old) != 0) ? "true" : "false"
        case .null, .object, .array: node.text = ""
        }
        treeChanged()
    }

    public func remove(_ node: JSONNode) {
        guard isEditable, let parent = parent(of: node) else {
            if isEditable { problem = "The top value cannot be removed. Set the cell to NULL in the grid instead." }
            return
        }
        parent.children.removeAll { $0 === node }
        if selectedNode == node.id { selectedNode = nil }
        treeChanged()
    }

    public var canAdd: Bool { isEditable && root?.isContainer == true }

    /// Adds a line: inside the selected object or array, else next to the selected value, else at the end of the top value.
    public func add() {
        guard isEditable, let root else { return }
        guard root.isContainer else {
            problem = "A line can be added to an object or an array only."
            return
        }
        let selected = selectedNode.flatMap { id in find { $0.id == id } }
        let home: JSONNode
        var index: Int?
        if let selected, selected.isContainer {
            home = selected
        } else if let selected, let parent = parent(of: selected) {
            home = parent
            index = parent.children.firstIndex { $0 === selected }.map { $0 + 1 }
        } else {
            home = root
        }
        let new = JSONNode(kind: .string)
        if home.kind == .object {
            var name = "key", number = 1
            while home.children.contains(where: { $0.key == name }) {
                number += 1
                name = "key\(number)"
            }
            new.key = name
        }
        home.children.insert(new, at: index ?? home.children.count)
        home.isOpen = true
        selectedNode = new.id
        treeChanged()
    }

    private func treeChanged() {
        guard let root else { return }
        problem = nil
        let new = JSONTree.text(root, pretty: true)
        text = new
        placeholder = nil
        write(new)
        treeRevision += 1
    }

    private func find(_ matches: (JSONNode) -> Bool) -> JSONNode? {
        func walk(_ node: JSONNode) -> JSONNode? {
            if matches(node) { return node }
            for child in node.children {
                if let found = walk(child) { return found }
            }
            return nil
        }
        return root.flatMap(walk)
    }

    private func parent(of node: JSONNode) -> JSONNode? {
        find { $0.children.contains { $0 === node } }
    }

    // MARK: Bytes

    /// The first bytes as lines of offset, sixteen hex pairs and their characters.
    public var bytesText: String {
        guard let data else { return "" }
        let shown = data.prefix(Self.bytesShown)
        var lines: [String] = []
        var offset = 0
        while offset < shown.count {
            let chunk = shown[shown.startIndex + offset..<min(shown.startIndex + offset + 16, shown.endIndex)]
            let hex = chunk.map { String(format: "%02X", $0) }.joined(separator: " ")
            let characters = String(chunk.map { (32...126).contains($0) ? Character(Unicode.Scalar($0)) : "." })
            lines.append(String(format: "%08X  ", offset) + hex.padding(toLength: 47, withPad: " ", startingAt: 0) + "  " + characters)
            offset += 16
        }
        if data.count > shown.count {
            lines.append("… \(data.count - shown.count) more bytes are not shown")
        }
        return lines.joined(separator: "\n")
    }

    nonisolated static let bytesShown = 64 * 1024
}
