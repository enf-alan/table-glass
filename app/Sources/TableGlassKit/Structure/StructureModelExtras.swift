import Foundation

/// What is typed in the window behind "Advanced..." in the menu of a default.
public struct DefaultDraft: Equatable, Sendable {
    public enum Kind: String, CaseIterable, Sendable { case string = "String", expression = "Expression", sequence = "Sequence" }
    public var kind = Kind.string
    public var text = ""
    public var createsSequence = true
    public init() {}
}

// MARK: Primary key

extension StructureModel {
    /// The index of the present primary key.
    var primaryIndex: StructureIndex? { indexes.compactMap(\.original).first(where: \.isPrimary) }

    /// The key as the database has it (or, for a new table, as the lines are marked), in the key's own order.
    private var keyNow: [String] {
        let marked = columns.filter { $0.isPrimaryKey && !$0.isDeleted }
        guard !isNew, let index = primaryIndex else { return marked.map(\.name) }
        // A renamed column is in the key under its new name.
        return index.columns.compactMap { name in marked.first { $0.original?.name == name }?.name }
    }

    /// The columns of the primary key, with commas between them.
    public var primaryKeyText: String {
        get { primaryDraft ?? keyNow.joined(separator: ",") }
        set {
            guard newValue != primaryKeyText else { return }
            problem = nil
            primaryDraft = newValue
            guard isNew else { return }
            // While the table is being made, the lines carry the key.
            let names = primaryColumns
            for row in columns where row.isPrimaryKey != names.contains(row.name) { row.isPrimaryKey = names.contains(row.name) }
        }
    }

    /// The same as tokens.
    public var primaryKeyTokens: [String] {
        get { primaryColumns }
        set { if newValue != primaryColumns { primaryKeyText = newValue.joined(separator: ",") } }
    }

    var primaryColumns: [String] {
        primaryKeyText.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    var changesPrimaryKey: Bool { !isNew && primaryDraft != nil && primaryColumns != keyNow }

    /// The first name in the field that is no column of the table.
    var unknownKeyColumn: String? {
        guard primaryDraft != nil else { return nil }
        let names = Set(columns.filter { !$0.isDeleted }.map { $0.name.trimmingCharacters(in: .whitespaces) })
        return primaryColumns.first { !names.contains($0) }
    }

    func forgetDrafts() {
        primaryDraft = nil
        defaultColumn = nil
        pickedRows = []
        currentCell = nil
        hasMoved = false
    }
}

// MARK: Defaults

extension StructureModel {
    public func openDefault(of column: ColumnRow) {
        guard isEditable else { return }
        var draft = DefaultDraft()
        let text = column.defaultText
        if let sequence = Self.sequenceName(in: text), hasSequences {
            draft.kind = .sequence
            draft.text = sequence
            draft.createsSequence = column.newSequence != nil
        } else if let plain = Self.plainText(text) {
            draft.text = plain
        } else if !text.isEmpty {
            draft.kind = .expression
            draft.text = text
        }
        defaultDraft = draft
        defaultColumn = column.id
    }

    /// What a new sequence for this column is called, as PostgreSQL names the one of a serial column.
    public func sequenceSuggestion(for column: ColumnRow) -> String {
        "\(tableName.trimmingCharacters(in: .whitespaces))_\(column.name.trimmingCharacters(in: .whitespaces))_seq"
    }

    /// "OK": the text becomes the default of the column, which then waits for Commit.
    public func acceptDefault() {
        guard let column = columns.first(where: { $0.id == defaultColumn }) else { return }
        let text = defaultDraft.text
        column.newSequence = nil
        switch defaultDraft.kind {
        case .string:
            column.defaultText = "'" + text.replacingOccurrences(of: "'", with: "''") + "'"
        case .expression:
            column.defaultText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        case .sequence:
            let name = text.trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { return }
            let quoted = ([schema].compactMap { $0 } + [name]).map { "\"" + $0.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }.joined(separator: ".")
            column.defaultText = "nextval('" + quoted.replacingOccurrences(of: "'", with: "''") + "'::regclass)"
            column.newSequence = defaultDraft.createsSequence ? name : nil
        }
        defaultColumn = nil
    }

    /// The sequences Commit makes first: those a waiting default takes its values from.
    var newSequences: [StructureEdit] {
        columns.compactMap { row in
            guard !row.isDeleted, let name = row.newSequence, Self.sequenceName(in: row.defaultText) == name else { return nil }
            return .createSequence(name)
        }
    }

    /// `it's` from `'it''s'` or `'it''s'::text`; `nil` for anything that is not one quoted text.
    static func plainText(_ text: String) -> String? {
        guard text.hasPrefix("'") else { return nil }
        var out = ""
        var rest = text.dropFirst()
        while let mark = rest.firstIndex(of: "'") {
            out += rest[..<mark]
            rest = rest[rest.index(after: mark)...]
            guard rest.hasPrefix("'") else { return rest.isEmpty || rest.hasPrefix("::") ? out : nil }
            out += "'"
            rest = rest.dropFirst()
        }
        return nil
    }

    /// The name in `nextval('schema.name'::regclass)`, without its schema.
    static func sequenceName(in text: String) -> String? {
        guard text.lowercased().hasPrefix("nextval("), text.hasSuffix(")"), let inner = plainText(String(text.dropFirst(8).dropLast())) else { return nil }
        // The last part of a dotted name; dots between quotes belong to the name.
        var parts = [""]
        var quoted = false
        for character in inner {
            if character == "\"" { quoted.toggle(); parts[parts.count - 1].append(character) }
            else if character == ".", !quoted { parts.append("") }
            else { parts[parts.count - 1].append(character) }
        }
        let last = parts.last ?? ""
        guard last.hasPrefix("\""), last.hasSuffix("\""), last.count > 1 else { return last }
        return last.dropFirst().dropLast().replacingOccurrences(of: "\"\"", with: "\"")
    }
}

// MARK: Picking, copying and pasting rows

extension StructureModel {
    var visibleIDs: [UUID] { section == .columns ? visibleColumns.map(\.id) : visibleIndexes.map(\.id) }

    /// A click on a row's number: that row alone, one more with ⌘, or up to it with ⇧.
    public func pick(_ id: UUID, adding: Bool = false, extending: Bool = false) {
        let ids = visibleIDs
        if extending, let to = ids.firstIndex(of: id), let from = ids.firstIndex(where: pickedRows.contains) {
            pickedRows = Set(ids[min(from, to)...max(from, to)])
        } else if adding {
            if pickedRows.remove(id) == nil { pickedRows.insert(id) }
        } else {
            pickedRows = pickedRows == [id] ? [] : [id]
        }
    }

    /// The rows a command on this row takes: all picked ones when it is one of them, else that row alone.
    func rows(for id: UUID) -> [UUID] {
        pickedRows.contains(id) ? visibleIDs.filter(pickedRows.contains) : [id]
    }

    private static let columnHeads = ["column_name", "data_type", "is_nullable", "column_default", "foreign_key", "comment"]
    private static let indexHeads = ["index_name", "index_algorithm", "is_unique", "column_name"]

    /// The rows as text, in one of the forms of "Copy Rows As".
    public func copyText(rowsFor id: UUID, as format: GridCopyFormat = .plainText) -> String {
        let ids = rows(for: id)
        func cell(_ text: String?) -> GridValue? { text.map { .text($0) } ?? .null }
        if section == .columns {
            let rows = ids.compactMap { id in columns.first { $0.id == id } }.map { row -> [GridValue?] in
                let column = row.current
                return [
                    cell(column.name), cell(column.dataType), cell(column.isNullable ? "YES" : "NO"), cell(column.defaultValue),
                    cell(referenceText(of: row).isEmpty ? nil : referenceText(of: row)), cell(column.comment),
                ]
            }
            return GridCopy.text(format, columns: Self.columnHeads, rows: rows)
        }
        let rows = ids.compactMap { id in indexes.first { $0.id == id } }.map { row -> [GridValue?] in
            let index = row.current
            return [cell(index.name), cell(index.method?.uppercased() ?? ""), cell(index.isUnique ? "TRUE" : "FALSE"), cell(index.columns.joined(separator: ","))]
        }
        return GridCopy.text(format, columns: Self.indexHeads, rows: rows)
    }

    /// "Paste": rows copied as plain text become new lines, under free names. `false` when the text holds no such rows.
    @discardableResult
    public func pasteRows(_ text: String) -> Bool {
        guard isEditable else { return false }
        problem = nil
        let lines = text.split(whereSeparator: \.isNewline).map { $0.split(separator: "\t", omittingEmptySubsequences: false).map(String.init) }
        let wanted = section == .columns ? 3 : 4
        guard !lines.isEmpty, lines.allSatisfy({ $0.count >= wanted && !$0[0].isEmpty }) else {
            problem = "The clipboard holds no \(section == .columns ? "column" : "index") rows. Copy them here with Copy Rows first."
            return false
        }
        func value(_ line: [String], _ at: Int) -> String? {
            guard at < line.count, line[at] != "NULL", !line[at].isEmpty else { return nil }
            return line[at]
        }
        for line in lines {
            if section == .columns {
                let column = StructureColumn(
                    name: freeName(line[0], among: columns.map(\.name)), dataType: line[1], isNullable: line[2].uppercased() != "NO",
                    defaultValue: value(line, 3), comment: hasColumnComments ? value(line, 5) : nil
                )
                columns.append(row(for: column, original: nil))
            } else {
                let names = line[3].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                indexes.append(row(for: StructureIndex(name: freeName(line[0], among: indexes.map(\.name)), columns: names, isUnique: line[2].uppercased() == "TRUE"), original: nil))
            }
        }
        rowChanged()
        return true
    }

    public func duplicate(rowsFor id: UUID) {
        for id in rows(for: id) {
            if let row = columns.first(where: { $0.id == id }) { duplicate(row) } else if let row = indexes.first(where: { $0.id == id }) { duplicate(row) }
        }
    }

    public func delete(rowsFor id: UUID) {
        let ids = rows(for: id)
        for id in ids {
            if let row = columns.first(where: { $0.id == id }) { delete(row) } else if let row = indexes.first(where: { $0.id == id }) { delete(row) }
        }
        pickedRows.subtract(ids)
    }
}
