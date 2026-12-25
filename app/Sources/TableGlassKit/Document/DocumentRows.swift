import Foundation

/// A database whose rows are documents, which the Json and Tree views show whole.
public protocol DocumentBrowsing: TableBrowsing {
    /// Whether a row can gain and lose fields (MongoDB) or always has the same ones (Redis).
    var fieldsAreOpen: Bool { get }
    /// The value Commit would write for a cell.
    func jsonValue(of cell: GridValue, table: String, column: String) throws -> JSONValue
    /// The cell that shows a value.
    func cell(of value: JSONValue) -> GridValue
}

/// The rows as documents. A change of a document becomes changes of the row's cells, so the grid, the Json view and
/// the Tree view share their pending changes, the steps to undo and the commit.
extension TableGridModel {
    /// Data, Json or Tree.
    public var shownRows: RowsView { documentView?.shown ?? .data }

    /// "+ Row" in whichever view is shown.
    public func addRowInView() {
        if let documentView, documentView.shown != .data { documentView.addRow() } else { addRow() }
    }

    /// The document of a row with the changes that wait.
    public func document(row: Int) -> JSONValue? {
        guard let source = documentSource, row < displayRowCount else { return nil }
        func exact(_ cell: GridValue, _ column: Int) -> JSONValue {
            (try? source.jsonValue(of: cell, table: table, column: columns[column].name)) ?? .string(cell.copyText)
        }
        if row >= rows.count {
            let new = insertedRows[row - rows.count]
            return .object(columns.indices.compactMap { index in
                guard index < new.count, let cell = new[index], cell != .absent else {
                    return source.fieldsAreOpen ? nil : JSONField(columns[index].name, .null)
                }
                return JSONField(columns[index].name, exact(cell, index))
            })
        }
        guard row < documents.count, var fields = documents[row].fields else { return nil }
        for (index, cell) in changedCells[row, default: [:]].sorted(by: { $0.key < $1.key }) {
            let place = fields.firstIndex { $0.name == columns[index].name }
            if cell == .absent {
                if let place { fields.remove(at: place) }
            } else if let place {
                fields[place].value = exact(cell, index)
            } else {
                fields.append(JSONField(columns[index].name, exact(cell, index)))
            }
        }
        return .object(fields)
    }

    /// Makes the row what `new` says. Throws when the row cannot become that; then nothing is changed.
    public func setDocument(_ new: JSONValue, row: Int, step: String? = nil) throws {
        guard let source = documentSource, row < displayRowCount else { return }
        if let readOnlyReason { throw ConnectionFailure(readOnlyReason) }
        guard rowState(row) != .deleted else { throw ConnectionFailure("This row is marked to be deleted.") }
        guard let fields = new.fields else { throw ConnectionFailure("A document is an object: { ... }.") }
        if let name = new.doubledName { throw ConnectionFailure("The field \"\(name)\" is there twice.") }
        let isNew = row >= rows.count
        let old = isNew ? nil : documents[row]
        if source.fieldsAreOpen {
            for field in fields where old?[field.name] == nil {
                if field.name.isEmpty || field.name.contains(".") || field.name.hasPrefix("$") {
                    throw ConnectionFailure("\"\(field.name)\" cannot be the name of a field: it is empty, has a dot or starts with $.")
                }
            }
            if !isNew, new["_id"] != old?["_id"] {
                throw ConnectionFailure("The _id of a document cannot be changed. Add a new document and delete this one.")
            }
        } else if Set(fields.map(\.name)) != Set(columns.map(\.name)) {
            throw ConnectionFailure("A row here has the fields \(columns.map(\.name).joined(separator: ", ")). None can be added or taken away.")
        }
        // What each field becomes is known before the first cell is changed.
        var changes: [(name: String, cell: GridValue?)] = []
        for field in fields {
            if isNew {
                changes.append((field.name, field.value == .null && !source.fieldsAreOpen ? nil : exactCell(of: field.value, column: field.name, source: source, unless: nil)))
            } else {
                let column = columns.firstIndex { $0.name == field.name }
                let shown = column.map { rows[row][$0] }
                if field.value == old?[field.name] {
                    changes.append((field.name, shown))
                } else {
                    if case .binary = shown { throw ConnectionFailure("\"\(field.name)\" holds binary data, which cannot be changed as text.") }
                    changes.append((field.name, exactCell(of: field.value, column: field.name, source: source, unless: shown ?? .null)))
                }
            }
        }
        for column in columns where new[column.name] == nil {
            changes.append((column.name, isNew ? nil : old?[column.name] == nil ? .null : .absent))
        }
        batch(joining: step) {
            for change in changes {
                let column = columns.firstIndex { $0.name == change.name } ?? addColumn(change.name)
                setValue(change.cell, row: row, column: column)
            }
        }
    }

    /// The cell for a value: as it would be typed, or as JSON when typing it would write another value
    /// (another type, or a value that looks like the one that is there).
    private func exactCell(of value: JSONValue, column: String, source: DocumentBrowsing, unless shown: GridValue?) -> GridValue {
        let cell = source.cell(of: value)
        if cell != shown, let written = try? source.jsonValue(of: cell, table: table, column: column), written == value { return cell }
        return .json(value.text)
    }

    /// The picked documents as a JSON array.
    public func documentsText(rows picked: IndexSet) -> String {
        JSONValue.array(picked.compactMap { document(row: $0) }).prettyText
    }
}
