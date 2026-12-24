import Foundation

/// A cell of the structure view, by what it shows. In the order of the screen.
public enum StructureField: String, CaseIterable, Sendable {
    case name = "column_name", type = "data_type", nullable = "is_nullable", value = "column_default", reference = "foreign_key", comment
    case indexName = "index_name", method = "index_algorithm", unique = "is_unique", indexColumns = "index_columns"

    static let ofColumns: [StructureField] = [.name, .type, .nullable, .value, .reference, .comment]
    static let ofIndexes: [StructureField] = [.indexName, .method, .unique, .indexColumns]

    /// The head of its column in a copy.
    var head: String { self == .indexColumns ? "column_name" : rawValue }
}

public struct StructureCell: Hashable, Sendable {
    public let row: UUID
    public let field: StructureField
}

// MARK: Copying and pasting cells

extension StructureModel {
    /// The cells a command on this one takes: its column in every picked row, or it alone.
    private func column(of cell: StructureCell) -> [StructureCell] {
        rows(for: cell.row).map { StructureCell(row: $0, field: cell.field) }
    }

    /// Whether a cell shows as selected.
    public func isSelected(_ cell: StructureCell) -> Bool {
        guard let current = currentCell, current.field == cell.field else { return false }
        return current.row == cell.row || pickedRows.contains(current.row) && pickedRows.contains(cell.row)
    }

    func text(of cell: StructureCell) -> String? {
        if let row = columns.first(where: { $0.id == cell.row }) {
            let column = row.current
            switch cell.field {
            case .name: return column.name
            case .type: return column.dataType
            case .nullable: return column.isNullable ? "YES" : "NO"
            case .value: return column.defaultValue
            case .reference: return referenceText(of: row).isEmpty ? nil : referenceText(of: row)
            case .comment: return column.comment
            default: return nil
            }
        }
        guard let index = indexes.first(where: { $0.id == cell.row })?.current else { return nil }
        switch cell.field {
        case .indexName: return index.name
        case .method: return index.method?.uppercased() ?? ""
        case .unique: return index.isUnique ? "TRUE" : "FALSE"
        case .indexColumns: return index.columns.joined(separator: ",")
        default: return nil
        }
    }

    /// "Copy Selected Cells", in one of the forms of "Copy Selected Cells As".
    public func copyText(cellsFor cell: StructureCell, as format: GridCopyFormat = .plainText) -> String {
        GridCopy.text(format, columns: [cell.field.head], rows: column(of: cell).map { [text(of: $0).map { .text($0) } ?? .null] })
    }

    /// "Paste to Selected Cells": one copied value goes into every selected cell; more than one goes down
    /// from the first selected cell, and right where the clipboard has several columns.
    public func paste(_ text: String, into cell: StructureCell) {
        guard isEditable else { return }
        problem = nil
        var lines = text.components(separatedBy: .newlines).map { $0.components(separatedBy: "\t") }
        if lines.count > 1, lines.last == [""] { lines.removeLast() }
        let selected = column(of: cell)
        let fields = StructureField.ofColumns.contains(cell.field) ? StructureField.ofColumns : .ofIndexes
        guard let first = selected.first?.row, let top = visibleIDs.firstIndex(of: first), let left = fields.firstIndex(of: cell.field) else { return }
        if lines.count == 1, lines[0].count == 1 {
            for cell in selected where !set(lines[0][0], in: cell) { return }
            return
        }
        for (down, line) in lines.enumerated() where top + down < visibleIDs.count {
            for (right, value) in line.enumerated() where left + right < fields.count {
                guard set(value, in: StructureCell(row: visibleIDs[top + down], field: fields[left + right])) else { return }
            }
        }
    }

    /// Puts a copied text in one cell; `false`, with the reason as the problem, when the cell cannot take it.
    @discardableResult
    func set(_ text: String, in cell: StructureCell) -> Bool {
        let isNull = text == "NULL"
        func refuse(_ why: String) -> Bool {
            problem = why
            return false
        }
        func yesOrNo() -> Bool? {
            switch text.trimmingCharacters(in: .whitespaces).uppercased() {
            case "YES", "TRUE", "1": true
            case "NO", "FALSE", "0": false
            default: nil
            }
        }
        if let row = columns.first(where: { $0.id == cell.row }) {
            guard !row.isDeleted else { return refuse("\"\(row.name)\" is marked to be deleted.") }
            // Only the name of a field that documents already have can change.
            let fixed = columnsAreFields && (row.original != nil && cell.field != .name || row.isPrimaryKey)
            guard !fixed else { return refuse("This part of the field \"\(row.name)\" cannot be changed.") }
            switch cell.field {
            case .name: row.name = text
            case .type: row.dataType = text
            case .nullable:
                guard let value = yesOrNo() else { return refuse("\"\(text)\" is neither YES nor NO.") }
                guard !(value && row.isPrimaryKey) else { return refuse("A column of the primary key is never NULL.") }
                row.isNullable = value
            case .value: row.defaultText = isNull ? "" : text
            case .comment:
                guard hasColumnComments else { return true }
                row.comment = isNull ? "" : text
            // The key has its own window; a block that covers this column goes on beside it.
            default:
                return currentCell?.field == .reference ? refuse("A foreign key is set in its own window: click the cell.") : true
            }
            return true
        }
        guard let row = indexes.first(where: { $0.id == cell.row }) else { return true }
        guard !row.isDeleted, !row.isPrimary else {
            return refuse(row.isPrimary ? "The index of the primary key is changed with the key." : "\"\(row.name)\" is marked to be deleted.")
        }
        switch cell.field {
        case .indexName: row.name = text
        case .unique:
            guard let value = yesOrNo() else { return refuse("\"\(text)\" is neither TRUE nor FALSE.") }
            row.isUnique = value
        case .indexColumns: row.columnsText = text
        default: return currentCell?.field == .method ? refuse("The kind of an index is chosen by the server.") : true
        }
        return true
    }
}

// MARK: Moving columns

extension StructureModel {
    /// Whether columns can be dragged to another place: on MySQL, and everywhere while the table is being made.
    public var canMoveColumns: Bool {
        isEditable && section == .columns && !columnsAreFields && (isNew || structureBackend.movesColumns)
            && search.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// Puts the column where the line `index` is now.
    public func move(_ id: UUID, to index: Int) {
        guard canMoveColumns, let from = columns.firstIndex(where: { $0.id == id }) else { return }
        let to = min(max(index, 0), columns.count - 1)
        guard from != to else { return }
        columns.insert(columns.remove(at: from), at: to)
        hasMoved = true
        rowChanged()
    }

    /// The columns that have to be moved to get the order on screen: as few as possible.
    func findMoved() -> [UUID] {
        guard hasMoved, !isNew else { return [] }
        let shown = columns.filter { !$0.isDeleted }
        // Where each column stands after the new ones were added at the end.
        let places: [Int] = shown.map { row in
            row.original.flatMap { original in loadedNames.firstIndex(of: original.name) } ?? .max
        }
        var fresh = loadedNames.count
        let ranks = places.map { place -> Int in
            guard place == .max else { return place }
            fresh += 1
            return fresh
        }
        // The longest run that is in order already stays where it is.
        var best = [Int](repeating: 1, count: ranks.count)
        var before = [Int?](repeating: nil, count: ranks.count)
        for i in ranks.indices {
            for j in 0..<i where ranks[j] < ranks[i] && best[j] + 1 > best[i] {
                best[i] = best[j] + 1
                before[i] = j
            }
        }
        var stays = Set<Int>()
        var at = best.indices.max { best[$0] < best[$1] }
        while let index = at {
            stays.insert(index)
            at = before[index]
        }
        return shown.indices.filter { !stays.contains($0) }.map { shown[$0].id }
    }

    /// The moves, from the first column to the last, so that each one lands behind a column that is in place.
    var moveEdits: [StructureEdit] {
        let shown = columns.filter { !$0.isDeleted }
        return shown.indices.filter { movedRows.contains(shown[$0].id) }.map { index in
            .moveColumn(shown[index].current, after: index == 0 ? nil : shown[index - 1].current.name)
        }
    }

    /// The state of a line, with its place counted in.
    public func state(of row: ColumnRow) -> RowState {
        row.state == .same && movedRows.contains(row.id) ? .changed : row.state
    }
}

// MARK: The form in the right sidebar

extension StructureModel {
    /// The columns the form shows: the picked ones, else the one whose cell was used last.
    public var formColumns: [ColumnRow] {
        section == .columns ? formIDs.compactMap { id in columns.first { $0.id == id } } : []
    }

    public var formIndexes: [IndexRow] {
        section == .indexes ? formIDs.compactMap { id in indexes.first { $0.id == id } } : []
    }

    private var formIDs: [UUID] {
        pickedRows.isEmpty ? [currentCell?.row].compactMap { $0 } : visibleIDs.filter(pickedRows.contains)
    }

    /// The arrow keys: picks the line above or below.
    public func pickNext(_ step: Int) {
        let ids = visibleIDs
        guard !ids.isEmpty else { return }
        let at = ids.firstIndex(where: pickedRows.contains) ?? (step > 0 ? -1 : ids.count)
        pickedRows = [ids[min(max(at + step, 0), ids.count - 1)]]
    }
}

private extension Array where Element == StructureField {
    static var ofIndexes: [StructureField] { StructureField.ofIndexes }
}
