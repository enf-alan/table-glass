import AppKit
import Observation

/// How a table tab shows its rows.
public enum RowsView: String, Sendable {
    case data = "Data"
    case json = "Json"
    case tree = "Tree"
}

/// The Json view and the Tree view of a table tab, over the rows and the pending changes of its grid.
@MainActor
@Observable
public final class DocumentViewModel {
    @ObservationIgnored private weak var owner: TableGridModel?
    var grid: TableGridModel { owner! }

    init(grid: TableGridModel) {
        owner = grid
    }

    public private(set) var shown = RowsView.data

    public func show(_ view: RowsView) {
        guard view != shown else { return }
        if view != .json { _ = finishDrafts() }
        shown = view
        search()
    }

    // MARK: Json view

    /// The text of a box while it is not what its row would show by itself.
    private struct Draft {
        var text: String
        /// The document the text stands for, once the row has taken it.
        var applied: JSONValue?
        var problem: String?
        var isWaiting: Bool { applied == nil }
    }

    private var drafts: [Int: Draft] = [:]
    @ObservationIgnored private var timers: [Int: Task<Void, Never>] = [:]
    /// How long after the last key the row takes the text.
    @ObservationIgnored public var pause = Duration.seconds(1)

    /// Rows with text that no row has taken yet.
    var draftRows: [Int] { drafts.filter(\.value.isWaiting).map(\.key) }
    var hasDrafts: Bool { drafts.values.contains { $0.isWaiting } }

    /// What the box of a row shows: the text as it was typed, as long as it still is the row's document.
    public func text(row: Int) -> String {
        let document = grid.document(row: row)
        if let draft = drafts[row], draft.isWaiting || draft.applied == document { return draft.text }
        return document?.prettyText ?? ""
    }

    /// Why the text of a box is not taken over.
    public func problem(row: Int) -> String? { drafts[row]?.problem }

    public func type(_ text: String, row: Int) {
        guard text != self.text(row: row) else { return }
        drafts[row] = Draft(text: text)
        grid.draftsChanged()
        timers[row]?.cancel()
        timers[row] = Task { [weak self, pause] in
            try? await Task.sleep(for: pause)
            guard !Task.isCancelled else { return }
            self?.take(row: row)
        }
    }

    /// The row becomes what its box says, if that is a valid document.
    private func take(row: Int) {
        timers[row]?.cancel()
        timers[row] = nil
        guard var draft = drafts[row], draft.isWaiting, row < grid.displayRowCount else { return }
        do {
            let new = try JSONValue(parsing: draft.text)
            try grid.setDocument(new, row: row, step: "document.\(row)")
            draft.applied = grid.document(row: row)
            draft.problem = nil
        } catch {
            draft.problem = error.localizedDescription
        }
        drafts[row] = draft
        grid.draftsChanged()
        search()
    }

    /// Takes over every text still being typed. Returns what is wrong with the first one that is not valid.
    func finishDrafts() -> String? {
        for row in draftRows { take(row: row) }
        guard let row = draftRows.min(), let problem = drafts[row]?.problem else { return nil }
        return "Row \(row + 1) is not saved: \(problem)"
    }

    func forgetDrafts() {
        for timer in timers.values { timer.cancel() }
        timers = [:]
        drafts = [:]
    }

    /// The page was read again. When it has the same documents, what was open stays open.
    func rowsWereRead(same: Bool) {
        heights = [:]
        guard !same else {
            if let old = selection, value(at: old) == nil { selection = nil }
            return
        }
        opened = []
        selection = nil
    }

    /// The row whose box should get the caret; counts up so that the same row can ask again.
    public private(set) var caretRequest: (row: Int, count: Int)?

    /// "+ Row": an empty document with the caret in it.
    public func addRow() {
        guard let row = grid.addRow() else { return }
        if shown == .json {
            caretRequest = (row, (caretRequest?.count ?? 0) + 1)
        } else {
            opened.insert(Place(row: row, path: []))
            selection = Place(row: row, path: [])
        }
        scrollRequest = (row, 0, (scrollRequest?.count ?? 0) + 1)
    }

    /// Deleting a new row moves the ones under it, so their texts must not stay with the old numbers.
    public func deleteSelectedRows() {
        if grid.selectedRows.contains(where: { $0 >= grid.rows.count }) {
            _ = finishDrafts()
            for row in drafts.keys where row >= grid.rows.count { drafts[row] = nil }
        }
        for row in grid.selectedRows {
            timers[row]?.cancel()
            drafts[row] = nil
        }
        grid.deleteSelectedRows()
        selection = nil
    }

    /// The measured heights of the boxes.
    var heights: [Int: CGFloat] = [:]

    // MARK: Tree view

    /// A value inside a document. The empty path is the document itself.
    public struct Place: Hashable, Sendable {
        public var row: Int
        public var path: [JSONStep]

        public init(row: Int, path: [JSONStep]) {
            self.row = row
            self.path = path
        }
    }

    public struct Line: Identifiable, Equatable, Sendable {
        public let place: Place
        /// The field's name, the place in a list or, for a document, its number.
        public let name: String
        public let value: JSONValue
        public var id: Place { place }
        public var depth: Int { place.path.count }
    }

    private var opened: Set<Place> = []
    public var selection: Place? {
        didSet {
            if let selection, grid.selectedRows != [selection.row] { grid.selectedRows = [selection.row] }
            guard selection != oldValue else { return }
            typedName = nil
            typedValue = nil
            valueProblem = nil
        }
    }

    public func isOpen(_ place: Place) -> Bool { opened.contains(place) }

    public func toggle(_ place: Place) {
        if opened.remove(place) == nil { opened.insert(place) }
    }

    /// True when every document is open with all that is in it.
    public var allOpen: Bool { grid.displayRowCount > 0 && (0..<grid.displayRowCount).allSatisfy { opened.contains(Place(row: $0, path: [])) } }

    public func setAllOpen(_ open: Bool) {
        opened = []
        guard open else { return }
        for row in 0..<grid.displayRowCount {
            walk(row) { place, _, value in
                if value.leafText == nil { opened.insert(place) }
                return true
            }
        }
    }

    /// Goes through the values of a document from top to bottom; `visit` says whether to go into a value.
    private func walk(_ row: Int, _ visit: (Place, String, JSONValue) -> Bool) {
        func go(_ path: [JSONStep], _ name: String, _ value: JSONValue) {
            guard visit(Place(row: row, path: path), name, value), value.leafText == nil else { return }
            for field in value.fields ?? [] { go(path + [.key(field.name)], field.name, field.value) }
            for (index, item) in (value.items ?? []).enumerated() { go(path + [.place(index)], "[\(index)]", item) }
        }
        if let document = grid.document(row: row) { go([], "\(grid.offset + row + 1)", document) }
    }

    public var lines: [Line] {
        var lines: [Line] = []
        for row in 0..<grid.displayRowCount {
            walk(row) { place, name, value in
                lines.append(Line(place: place, name: name, value: value))
                return opened.contains(place)
            }
        }
        return lines
    }

    /// The keyboard in the tree: up and down a line, right opens, left closes or goes to the value around.
    public func move(_ key: TreeKey) {
        let lines = lines
        guard let selection, let index = lines.firstIndex(where: { $0.place == selection }) else {
            selection = lines.first?.place
            return
        }
        switch key {
        case .up: self.selection = lines[max(0, index - 1)].place
        case .down: self.selection = lines[min(lines.count - 1, index + 1)].place
        case .right:
            if lines[index].value.leafText == nil, !isOpen(selection) { toggle(selection) } else { move(.down) }
        case .left:
            if isOpen(selection) {
                toggle(selection)
            } else if !selection.path.isEmpty {
                self.selection = Place(row: selection.row, path: selection.path.dropLast())
            }
        }
    }

    // The form of the selected value, in the right sidebar.
    /// The name and the value as they are typed; `nil` while they are what the document has.
    var typedName: String?
    public private(set) var typedValue: String?
    public private(set) var valueProblem: String?
    private(set) var valueFocusRequest = 0
    @ObservationIgnored var wantsValueFocus = false
    /// Opens the right sidebar.
    @ObservationIgnored var showSidebar: () -> Void = {}

    public func typeValue(_ text: String, at place: Place) {
        typedValue = text
        valueProblem = setText(text, at: place)
    }

    /// A field that goes away sends its text once more, for a place that is no longer selected.
    func typeName(_ text: String, at place: Place) {
        guard place == selection else { return }
        typedName = text == name(of: place) ? nil : text
    }

    func takeName() {
        guard let selection, let typedName else { return }
        valueProblem = rename(selection, to: typedName)
        if valueProblem == nil { self.typedName = nil }
    }

    /// Return or a double-click on a value: its text in the right sidebar gets the keyboard.
    func editSelection() {
        guard let selection, let value = value(at: selection) else { return }
        guard value.leafText != nil else { return toggle(selection) }
        wantsValueFocus = true
        showSidebar()
        valueFocusRequest += 1
    }

    // The keyboard and the clipboard.
    @ObservationIgnored weak var keyboard: NSView?

    func deleteSelection() {
        if shown == .tree, let selection, !selection.path.isEmpty { remove(selection) } else { deleteSelectedRows() }
    }

    func moveRow(by step: Int) {
        guard grid.displayRowCount > 0 else { return }
        let from = step < 0 ? grid.selectedRows.first ?? 0 : grid.selectedRows.last ?? -1
        let row = min(max(0, from + step), grid.displayRowCount - 1)
        grid.selectedRows = [row]
        scrollRequest = (row, 0.5, (scrollRequest?.count ?? 0) + 1)
    }

    /// A click on a row's number, with ⌘ or ⇧ for several.
    func pick(_ row: Int, toggling: Bool, extending: Bool) {
        selection = nil
        if toggling {
            if grid.selectedRows.contains(row) { grid.selectedRows.remove(row) } else { grid.selectedRows.insert(row) }
        } else if extending, let first = grid.selectedRows.first, let last = grid.selectedRows.last {
            grid.selectedRows = IndexSet(integersIn: min(first, row)...max(row > first ? row : last, row))
        } else {
            grid.selectedRows = [row]
        }
    }

    func copy(_ value: JSONValue) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value.leafText ?? value.prettyText, forType: .string)
    }

    /// ⌘C: the value picked in the tree, or the picked documents as a list.
    func copySelected() {
        if shown == .tree, let selection, !selection.path.isEmpty, let value = value(at: selection) { return copy(value) }
        guard !grid.selectedRows.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(grid.documentsText(rows: grid.selectedRows), forType: .string)
    }

    public enum TreeKey: Sendable { case up, down, left, right }

    public func value(at place: Place) -> JSONValue? { grid.document(row: place.row)?[place.path[...]] }

    /// Whether the name of a value can be changed, and whether it can be taken away: a Redis row keeps its fields.
    public func isFixed(_ place: Place) -> Bool {
        guard let source = grid.documentSource else { return true }
        return place.path.isEmpty || (place.path.count == 1 && (!source.fieldsAreOpen || (place.path[0] == .key("_id") && place.row < grid.rows.count)))
    }

    @discardableResult
    private func change(_ place: Place, step: String? = nil, _ change: (JSONValue) -> JSONValue?) -> Bool {
        guard let document = grid.document(row: place.row), let new = document.changing(place.path[...], change) else { return false }
        do {
            try grid.setDocument(new, row: place.row, step: step)
            search()
            return true
        } catch {
            grid.editProblem = error.localizedDescription
            return false
        }
    }

    /// Text typed for a value, read as the kind of value that is there. Returns what is wrong with it.
    public func setText(_ text: String, at place: Place) -> String? {
        guard let old = value(at: place), old.leafText != text else { return nil }
        do {
            let new = old == .null ? JSONValue.string(text) : try MongoText.value(text, as: MongoKind(old), field: name(of: place))
            change(place, step: "tree.\(place)") { _ in new }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    public func name(of place: Place) -> String {
        switch place.path.last {
        case .key(let name): name
        case .place(let index): "[\(index)]"
        case nil: "\(grid.offset + place.row + 1)"
        }
    }

    public enum Kind: String, CaseIterable, Sendable {
        case string = "String", number = "Number", bool = "Boolean", date = "Date", objectId = "ObjectId", null = "Null", object = "Object", array = "Array"

        /// What a new or changed value of the kind is. The text is kept where it fits.
        func value(from text: String) -> JSONValue {
            switch self {
            case .string: .string(text)
            case .number: JSONTree.isNumber(text) ? .number(text) : .number("0")
            case .bool: .bool(["true", "1", "yes"].contains(text.lowercased()))
            case .date: .object(["$date": .string(MongoText.date(text) ?? ISO8601DateFormatter().string(from: Date()))])
            case .objectId: .object(["$oid": .string(MongoText.isObjectId(text) ? text : Kind.newObjectId())])
            case .null: .null
            case .object: .object([JSONField]())
            case .array: .array([])
            }
        }

        /// Four bytes of time and eight of chance, as the server makes them.
        static func newObjectId() -> String {
            String(format: "%08x", UInt32(truncatingIfNeeded: Int(Date().timeIntervalSince1970)))
                + (0..<8).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
        }
    }

    /// The kinds a value can become here: dates and ids are only for MongoDB.
    public var kinds: [Kind] { grid.documentSource?.fieldsAreOpen == true ? Kind.allCases : Kind.allCases.filter { $0 != .date && $0 != .objectId } }

    public nonisolated static func kindName(_ value: JSONValue) -> String {
        switch value {
        case .null: return "Null"
        case .array: return "Array"
        default:
            if let name = value.wrapperName { return name }
            return MongoText.typeName(MongoKind(value))
        }
    }

    public func setKind(_ kind: Kind, at place: Place) {
        change(place) { old in kind.value(from: old == .null ? "" : old.leafText ?? "") }
    }

    /// Returns what is wrong with the name.
    public func rename(_ place: Place, to name: String) -> String? {
        guard case .key(let old) = place.path.last, old != name, !isFixed(place), let document = grid.document(row: place.row) else { return nil }
        let around = Array(place.path.dropLast())
        guard let fields = document[around[...]]?.fields else { return nil }
        if name.isEmpty { return "A field needs a name." }
        if fields.contains(where: { $0.name == name }) { return "There is already a field \"\(name)\"." }
        let done = change(Place(row: place.row, path: around)) { value in
            .object((value.fields ?? []).map { $0.name == old ? JSONField(name, $0.value) : $0 })
        }
        guard done else { return grid.editProblem }
        let new = Place(row: place.row, path: around + [.key(name)])
        opened = Set(opened.map { $0.row == place.row && $0.path.starts(with: place.path) ? Place(row: $0.row, path: new.path + $0.path.dropFirst(new.path.count)) : $0 })
        selection = new
        return nil
    }

    /// A row is marked to be deleted, a value inside it is taken away.
    public func remove(_ place: Place) {
        if place.path.isEmpty {
            grid.selectedRows = [place.row]
            deleteSelectedRows()
            return
        }
        guard !isFixed(place) else {
            grid.editProblem = grid.documentSource?.fieldsAreOpen == true ? "The _id of a document cannot be taken away." : "The fields of a row here are fixed. None can be added or taken away."
            return
        }
        if change(place, { _ in nil }) {
            opened = opened.filter { !($0.row == place.row && $0.path.starts(with: place.path)) }
            selection = Place(row: place.row, path: place.path.dropLast())
        }
    }

    /// Whether a field or an item can be put into the value (or beside it, when it holds no others).
    public func canAdd(at place: Place) -> Bool {
        guard grid.isEditable, grid.rowState(place.row) != .deleted, let value = value(at: place) else { return false }
        if value.leafText != nil { return !place.path.isEmpty && canAdd(at: Place(row: place.row, path: place.path.dropLast())) }
        return !place.path.isEmpty || grid.documentSource?.fieldsAreOpen == true
    }

    /// Adds an empty text: to an object with a name of its own, to a list at its end.
    public func add(at place: Place) {
        guard canAdd(at: place), let value = value(at: place) else {
            grid.editProblem = "The fields of a row here are fixed. None can be added or taken away."
            return
        }
        if value.leafText != nil { return add(at: Place(row: place.row, path: place.path.dropLast())) }
        var step = JSONStep.place(value.items?.count ?? 0)
        if let fields = value.fields {
            var name = "field", number = 1
            while fields.contains(where: { $0.name == name }) {
                number += 1
                name = "field\(number)"
            }
            step = .key(name)
        }
        let done = change(place) { value in
            switch step {
            case .key(let name): .object((value.fields ?? []) + [JSONField(name, .string(""))])
            case .place: .array((value.items ?? []) + [.string("")])
            }
        }
        guard done else { return }
        for length in 0...place.path.count { opened.insert(Place(row: place.row, path: Array(place.path.prefix(length)))) }
        selection = Place(row: place.row, path: place.path + [step])
    }

    // MARK: Search

    public var find = TextSearch() { didSet { if find != oldValue { current = 0; search(moving: true) } } }
    public struct Match: Equatable, Sendable {
        public let place: Place
        /// Where in the box's text, in the Json view.
        public let range: NSRange
    }

    public private(set) var matches: [Match] = []
    public private(set) var current = 0
    /// Where the view should scroll: a row and how far down in it, or a line of the tree.
    public private(set) var scrollRequest: (row: Int, part: Double, count: Int)?
    public private(set) var focusRequest = 0
    /// More than this are not worth stepping through.
    static let mostMatches = 1000

    public func focusSearch() { focusRequest += 1 }

    public var currentMatch: Match? { matches.indices.contains(current) ? matches[current] : nil }

    /// Looks again after the rows or their texts changed.
    func search(moving: Bool = false) {
        guard shown != .data, let matcher = find.matcher(), find.problem == nil else {
            matches = []
            return
        }
        var found: [Match] = []
        rows: for row in 0..<grid.displayRowCount {
            if shown == .json {
                let text = text(row: row)
                for hit in matcher.expression.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length)) where hit.range.length > 0 {
                    found.append(Match(place: Place(row: row, path: []), range: hit.range))
                    if found.count == Self.mostMatches { break rows }
                }
            } else {
                walk(row) { place, name, value in
                    let isName = if case .key = place.path.last { matcher.matches(name) } else { false }
                    if isName || (!place.path.isEmpty && value.leafText.map(matcher.matches) == true) {
                        found.append(Match(place: place, range: NSRange()))
                    }
                    return true
                }
                if found.count >= Self.mostMatches { break rows }
            }
        }
        matches = found
        current = min(current, max(0, found.count - 1))
        if shown == .tree, moving {
            // The nodes around every match open.
            for match in found {
                for length in 0..<match.place.path.count { opened.insert(Place(row: match.place.row, path: Array(match.place.path.prefix(length)))) }
            }
        }
        if moving { showMatch() }
    }

    public func step(by step: Int) {
        guard !matches.isEmpty else { return }
        current = (current + step + matches.count) % matches.count
        showMatch()
    }

    private func showMatch() {
        guard let match = currentMatch else { return }
        if shown == .tree { selection = match.place } else { grid.selectedRows = [match.place.row] }
        let text = shown == .json ? text(row: match.place.row) as NSString : ""
        let line = Double(text.substring(to: min(match.range.location, text.length)).components(separatedBy: "\n").count) - 0.5
        let all = Double(text.components(separatedBy: "\n").count)
        scrollRequest = (match.place.row, shown == .json ? line / max(1, all) : 0, (scrollRequest?.count ?? 0) + 1)
    }
}
