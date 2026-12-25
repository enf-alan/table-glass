import AppKit
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// The fields of the selected rows, for the row detail sidebar. A change joins the grid's pending changes.
extension TableGridModel {
    public struct DetailField: Equatable, Sendable, Identifiable {
        public let index: Int
        public let column: GridColumn
        /// `nil` is the column's default; see `isMixed` first.
        public let value: GridValue?
        /// The selected rows hold different values.
        public let isMixed: Bool
        public var id: Int { index }
    }

    /// The selected rows that are on screen.
    var detailRows: [Int] { selectedRows.filter { $0 < displayRowCount } }

    public var detailFields: [DetailField] {
        let picked = detailRows
        guard let first = picked.first else { return [] }
        return columns.enumerated().map { index, column in
            let value = displayValue(row: first, column: index)
            let mixed = picked.dropFirst().contains { displayValue(row: $0, column: index) != value }
            return DetailField(index: index, column: column, value: mixed ? nil : value, isMixed: mixed)
        }
    }

    public func canEditDetail(column: Int) -> Bool {
        detailRows.contains { canEdit(row: $0, column: column) }
    }

    /// The text a field starts with: nothing for NULL, the default and differing values.
    public func detailText(_ field: DetailField) -> String {
        guard !field.isMixed, let value = field.value, !value.isPlaceholder else { return "" }
        return prettyDetail(field) ?? value.copyText
    }

    /// What was typed in a field, and what the cells got for it: a value kept on one line stays on one line.
    struct DetailDraft {
        let column: Int
        let rows: [Int]
        let shown: String
        let stored: String
        /// The value before the typing; `nil` when the field showed the value as it is.
        let original: String?
    }

    private func draft(_ field: DetailField) -> DetailDraft? {
        guard let detailDraft, detailDraft.column == field.index, detailDraft.rows == detailRows, detailDraft.stored == field.value?.copyText else { return nil }
        return detailDraft
    }

    /// The field's JSON on several indented lines; `nil` for a value that is no JSON object or array, and when raw values are wanted.
    func prettyDetail(_ field: DetailField) -> String? {
        guard GridSettings.shared.prettyJSON, !field.isMixed, let value = field.value, !value.isPlaceholder else { return nil }
        if let draft = draft(field) { return draft.original == nil ? nil : draft.shown }
        return PrettyJSON.text(value.copyText)
    }

    /// Whether the field has a beautified form to switch to and from.
    func hasPrettyForm(_ field: DetailField) -> Bool {
        guard !field.isMixed, let value = field.value, !value.isPlaceholder else { return false }
        return draft(field)?.original != nil || PrettyJSON.text(value.copyText) != nil
    }

    public func holdsJSON(_ field: DetailField) -> Bool {
        if case .json = field.value { return true }
        return field.column.typeName.lowercased().contains("json")
    }

    /// Typing in a field: every selected row gets the text. The letters of one visit to a field are one step to undo.
    public func setDetail(_ text: String, field: DetailField) {
        guard text != detailText(field) else { return }
        let typing = "detail.\(field.index).\(detailRows)"
        let original = prettyDetail(field) == nil ? nil : draft(field)?.original ?? field.value?.copyText
        var stored = text
        if let original {
            if text == PrettyJSON.text(original) {
                stored = original
            } else if !original.contains("\n"), let node = try? JSONTree.parse(text) {
                stored = JSONTree.text(node, pretty: false)
            }
        }
        batch(joining: typing) {
            for row in detailRows where canEdit(row: row, column: field.index) { setText(stored, row: row, column: field.index) }
        }
        detailDraft = DetailDraft(column: field.index, rows: detailRows, shown: text, stored: stored, original: original)
    }

    /// The menu of a field: NULL, EMPTY, DEFAULT (`nil`) or a picked value, for every selected row.
    public func setDetail(value: GridValue?, column: Int) {
        batch {
            for row in detailRows where canSetFile(row: row, column: column) { setValue(value, row: row, column: column) }
        }
    }

    public func reformatDetail(_ field: DetailField, pretty: Bool) {
        guard let value = field.value else { return }
        do {
            let text = JSONTree.text(try JSONTree.parse(value.copyText), pretty: pretty)
            batch {
                for row in detailRows where canEdit(row: row, column: field.index) { setText(text, row: row, column: field.index) }
            }
        } catch {
            editProblem = "\(field.column.name) is not JSON: \(error.localizedDescription)"
        }
    }

    /// What an enum or boolean column can hold; `nil` for a column that takes any text.
    public func valueChoices(column: Int) -> [GridValue]? {
        guard column < columns.count else { return nil }
        if let values = info(of: column)?.choices, !values.isEmpty { return values.map { .text($0) } }
        let type = columns[column].typeName.lowercased()
        return type == "bool" || type == "boolean" ? [.bool(true), .bool(false)] : nil
    }

    /// NOW(): this Mac's clock, in the form the column takes. `nil` for a column that holds no date or time.
    public func now(column: Int, at date: Date = Date(), zone: TimeZone = .current) -> GridValue? {
        guard column < columns.count else { return nil }
        let type = columns[column].typeName.lowercased()
        let form: String
        if type.contains("timestamptz") || type.contains("timestamp with time zone") {
            form = "yyyy-MM-dd HH:mm:ssxxx"
        } else if type.contains("timestamp") || type.contains("datetime") {
            form = "yyyy-MM-dd HH:mm:ss"
        } else if type == "timetz" || type.hasPrefix("time with time zone") || type.hasSuffix(") with time zone") {
            form = "HH:mm:ssxxx"
        } else if type == "date" {
            form = "yyyy-MM-dd"
        } else if type.hasPrefix("time") {
            form = "HH:mm:ss"
        } else {
            return nil
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = zone
        formatter.dateFormat = form
        return .moment(formatter.string(from: date))
    }
}

/// What a value of bytes is, told by how it starts.
public enum BinaryKind {
    public static func name(_ data: Data) -> String {
        let head = [UInt8](data.prefix(12))
        func starts(_ bytes: [UInt8]) -> Bool { head.starts(with: bytes) }
        if data.isEmpty { return "Empty" }
        if starts([0x89, 0x50, 0x4E, 0x47]) { return "PNG image" }
        if starts([0xFF, 0xD8, 0xFF]) { return "JPEG image" }
        if starts(Array("GIF8".utf8)) { return "GIF image" }
        if starts(Array("RIFF".utf8)), head.count == 12, Array(head[8...]) == Array("WEBP".utf8) { return "WebP image" }
        if starts([0x4D, 0x4D, 0x00, 0x2A]) || starts([0x49, 0x49, 0x2A, 0x00]) { return "TIFF image" }
        if starts(Array("%PDF".utf8)) { return "PDF document" }
        if starts([0x50, 0x4B, 0x03, 0x04]) { return "ZIP archive" }
        if starts([0x1F, 0x8B]) { return "GZIP data" }
        return "Binary data"
    }

    public static func size(_ data: Data) -> String {
        "\(data.count.formatted(.number.locale(Locale(identifier: "en_US")))) byte\(data.count == 1 ? "" : "s")"
    }

    /// The picture in the bytes, when they are one of a reasonable size.
    @MainActor static func image(_ data: Data) -> NSImage? {
        name(data).hasSuffix("image") && data.count < 20 * 1024 * 1024 ? NSImage(data: data) : nil
    }

    @MainActor static func save(_ data: Data, name: String) throws {
        #if DEBUG
        if let url = DebugDriver.panelURL() { return try data.write(to: url) }
        #endif
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try data.write(to: url)
    }
}

/// The search field of the sidebar: by name, or by value after a ">".
@MainActor
@Observable
public final class DetailSearch {
    public var search = TextSearch(mode: .loose)
    public private(set) var current = 0

    public init() {}

    public func matches(in fields: [TableGridModel.DetailField]) -> [Int] {
        var wanted = search
        let byValue = wanted.text.hasPrefix(">")
        if byValue { wanted.text = String(wanted.text.dropFirst()).trimmingCharacters(in: .whitespaces) }
        guard let matcher = wanted.matcher() else { return [] }
        return fields.filter { field in
            byValue ? !field.isMixed && field.value.map { matcher.matches($0.copyText) } == true : matcher.matches(field.column.name)
        }.map(\.index)
    }

    /// Return and ⇧Return.
    public func step(by step: Int, count: Int) {
        guard count > 0 else { return }
        current = (current + step + count) % count
    }

    public func restart() { current = 0 }
}

struct RowDetailSidebar: View {
    let model: WorkspaceModel
    let style: AppStyle

    var body: some View {
        Group {
            if let structure = model.currentStructure {
                StructureForm(model: structure, style: style)
            } else if let documents = model.detailGrid?.documentView, documents.shown == .tree {
                TreeValueSidebar(model: documents, style: style)
            } else if let grid = model.detailGrid, !grid.detailRows.isEmpty {
                RowDetailFields(grid: grid, search: model.detailSearch, settings: .shared, style: style)
            } else if let table = model.detailedTable {
                TableDetailsView(model: model.tableDetails, item: table.item, grid: table.grid, source: table.source, style: style)
            } else {
                Placeholder(
                    symbol: "sidebar.right", title: "No row selected",
                    text: "Select a row to see its values here.", style: style
                )
            }
        }
        // Below the toolbar, which the content runs under.
        .padding(.top, 8)
        .uiID("detail")
    }
}

private struct RowDetailFields: View {
    let grid: TableGridModel
    @Bindable var search: DetailSearch
    @Bindable var settings: GridSettings
    let style: AppStyle

    /// More than this is not put in a field: typing in it would be slow. The Quick Look Editor takes it.
    static let longest = 20_000

    var body: some View {
        let fields = grid.detailFields
        let matches = search.matches(in: fields)
        let current = matches.isEmpty ? nil : matches[min(search.current, matches.count - 1)]
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                SearchOptionsMenu(search: $search.search, modes: [.loose, .contains], id: "detail.searchOptions")
                TextField("", text: $search.search.text, prompt: Text("Search for field..."))
                    .textFieldStyle(.roundedBorder)
                    .onKeyPress(keys: [.return]) { press in
                        search.step(by: press.modifiers.contains(.shift) ? -1 : 1, count: matches.count)
                        return .handled
                    }
                    .onExitCommand { search.search.text = "" }
                    .onChange(of: search.search) { search.restart() }
                    .help("Type > first to look in the values")
                    .uiID("detail.search", text: search.search.text.isEmpty ? "" : matches.isEmpty ? "No match" : "\(min(search.current, matches.count - 1) + 1) of \(matches.count)")
                Menu {
                    Toggle("Auto Pretty JSON", isOn: $settings.prettyJSON)
                    Toggle("Enable LLM Chat", isOn: Bindable(ChatSettings.shared).isOn)
                } label: {
                    Image(systemName: "gearshape")
                }
                .menuIndicator(.hidden)
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Settings of the row detail")
                .accessibilityLabel("Settings of the row detail")
                .uiID("detail.settings", text: settings.prettyJSON ? "pretty" : "")
            }
            .controlSize(.small)
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
            if grid.detailRows.count > 1 {
                let text = "\(grid.detailRows.count) rows: a change goes to all of them"
                Text(text)
                    .font(.caption)
                    .foregroundStyle(style.secondary)
                    .padding(.bottom, 6)
                    .uiID("detail.rows", text: text)
            }
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(fields) { field in
                            fieldView(field)
                                .padding(4)
                                .overlay(RoundedRectangle(cornerRadius: 8).stroke(style.accent.color, lineWidth: field.index == current ? 2 : 0))
                                .id(field.index)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 12)
                }
                .onChange(of: grid.detailRows) { grid.detailDraft = nil }
                .onChange(of: current) { _, index in
                    if let index { scroll.scrollTo(index, anchor: .center) }
                }
            }
        }
    }

    @ViewBuilder private func fieldView(_ field: TableGridModel.DetailField) -> some View {
        let name = field.column.name
        let editable = grid.canEditDetail(column: field.index)
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(name)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                Text(field.column.typeName)
                    .font(.caption)
                    .foregroundStyle(style.secondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if grid.holdsJSON(field), editable, field.value?.isPlaceholder == false, grid.prettyDetail(field) == nil {
                    Button("PRETTY") { grid.reformatDetail(field, pretty: true) }.uiID("detail.pretty.\(name)")
                    Button("MINIFY") { grid.reformatDetail(field, pretty: false) }.uiID("detail.minify.\(name)")
                }
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(field.value?.copyText ?? "", forType: .string)
                } label: { Image(systemName: "doc.on.doc") }
                    .disabled(field.isMixed || field.value == nil)
                    .help("Copy")
                    .accessibilityLabel("Copy \(name)")
                    .uiID("detail.copy.\(name)")
                if grid.hasPrettyForm(field) {
                    // The icon of the form that is shown.
                    let help = settings.prettyJSON ? "Beautified JSON. Switch to the raw value" : "Raw value. Switch to beautified JSON"
                    Button {
                        grid.detailDraft = nil
                        settings.prettyJSON.toggle()
                    } label: { Image(systemName: settings.prettyJSON ? "curlybraces" : "text.alignleft") }
                        .help(help)
                        .accessibilityLabel(help)
                        .uiID("detail.json.\(name)", text: settings.prettyJSON ? "beautified" : "raw")
                }
                if grid.readOnlyReason == nil { menu(field) }
            }
            .font(.caption2)
            .buttonStyle(.borderless)
            content(field, editable: editable)
        }
    }

    private func menu(_ field: TableGridModel.DetailField) -> some View {
        Menu {
            Button("EMPTY") { grid.setDetail(value: .text(""), column: field.index) }
            Button("NULL") { grid.setDetail(value: .null, column: field.index) }
            Button("DEFAULT") { grid.setDetail(value: nil, column: field.index) }
                .disabled(!grid.detailRows.contains { grid.rowState($0) == .inserted })
            if let now = grid.now(column: field.index) {
                Button("NOW()") { grid.setDetail(value: now, column: field.index) }
            }
            Divider()
            Button("Add a file...") { addFile(field.index) }
            if case .binary(let data) = field.value {
                Button("Save as...") { save(data, field.column.name) }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .menuIndicator(.hidden)
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Set the value")
        .accessibilityLabel("Set the value of \(field.column.name)")
        .uiID("detail.menu.\(field.column.name)")
    }

    @ViewBuilder private func content(_ field: TableGridModel.DetailField, editable: Bool) -> some View {
        let id = "detail.field.\(field.column.name)"
        let shown = field.isMixed ? "Multiple values" : field.value?.display ?? "DEFAULT"
        let changed = grid.detailRows.contains { grid.isChanged(row: $0, column: field.index) }
        Group {
            if case .binary(let data) = field.value {
                VStack(alignment: .leading, spacing: 6) {
                    let text = "\(BinaryKind.name(data)), \(BinaryKind.size(data))"
                    Text(text).foregroundStyle(style.secondary)
                    if let image = BinaryKind.image(data) {
                        Image(nsImage: image)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(maxWidth: .infinity, maxHeight: 220, alignment: .leading)
                    } else {
                        Text(field.value?.display ?? "").font(.system(.caption, design: .monospaced)).lineLimit(3)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .uiID(id, text: "\(BinaryKind.name(data)), \(BinaryKind.size(data))")
            } else if editable, let choices = grid.valueChoices(column: field.index) {
                Menu {
                    ForEach(choices, id: \.self) { choice in
                        Button(choice.display) { grid.setDetail(value: choice, column: field.index) }
                    }
                } label: {
                    Text(shown).frame(maxWidth: .infinity, alignment: .leading)
                }
                .menuStyle(.borderlessButton)
                .uiID(id, text: shown)
            } else if let pretty = grid.prettyDetail(field), pretty.count <= JSONPeek.longest {
                SQLTextView(
                    text: Binding(get: { grid.detailText(field) }, set: { grid.setDetail($0, field: field) }), selection: .constant(NSRange()),
                    style: style, backslashEscapes: true, sql: false, fontSize: EditorSettings.shared.fontSize, fonts: .chosen,
                    completion: CompletionOptions(tables: false, functions: false, keywords: false), identifier: "detail.jsonText.\(field.column.name)",
                    readOnly: !editable || pretty.count > Self.longest, marksBrackets: false
                )
                .frame(height: PrettyJSON.height(pretty, width: 300, most: 420))
                .padding(-6)
                .id("\(field.index).\(grid.detailRows)")
                .uiID(id, text: String(pretty.prefix(400)))
            } else if editable, (field.value?.copyText.count ?? 0) <= Self.longest {
                TextField("", text: Binding(
                    get: { grid.detailText(field) },
                    set: { grid.setDetail($0, field: field) }
                ), prompt: Text(shown).foregroundStyle(style.secondary), axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...12)
                    .uiID(id, text: grid.detailText(field).isEmpty ? shown : grid.detailText(field))
            } else {
                let text = grid.detailText(field)
                Text(text.isEmpty ? shown : String(text.prefix(Self.longest)))
                    .foregroundStyle(text.isEmpty ? style.secondary : style[.rowDetailText])
                    .textSelection(.enabled)
                    .lineLimit(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .uiID(id, text: text.isEmpty ? shown : String(text.prefix(200)))
            }
        }
        .font(.callout)
        .padding(6)
        .background(changed ? style[.modifiedCell] : style.foreground.color.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
    }

    private func addFile(_ column: Int) {
        func put(_ url: URL) {
            grid.batch { for row in grid.detailRows { grid.setFile(url, row: row, column: column) } }
        }
        #if DEBUG
        if let url = DebugDriver.panelURL() { return put(url) }
        #endif
        let panel = NSOpenPanel()
        panel.prompt = "Add"
        panel.message = "The file's content becomes the value of \(grid.columns[column].name)."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        put(url)
    }

    private func save(_ data: Data, _ name: String) {
        do {
            try BinaryKind.save(data, name: name)
        } catch {
            grid.editProblem = "The file could not be saved: \(error.localizedDescription)"
        }
    }
}
