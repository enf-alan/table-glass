import AppKit
import SwiftUI

/// How big a table is and how old.
public struct TableSummary: Equatable, Sendable {
    public var rows: Int64?
    public var rowsAreEstimated: Bool
    public var bytes: Int64?
    public var created: String?

    public init(rows: Int64?, rowsAreEstimated: Bool, bytes: Int64?, created: String?) {
        self.rows = rows
        self.rowsAreEstimated = rowsAreEstimated
        self.bytes = bytes
        self.created = created
    }

    /// "About 1,204 rows · 1.2 MB · made 2026-12-24 10:00:00".
    public var text: String {
        var parts: [String] = []
        if let rows { parts.append("\(rowsAreEstimated ? "About " : "")\(rows.formatted()) \(rows == 1 ? "row" : "rows")") } else { parts.append("Rows not counted yet") }
        if let bytes { parts.append(bytes.formatted(.byteCount(style: .file))) }
        if let created { parts.append("made \(created)") }
        return parts.joined(separator: " · ")
    }
}

/// Writes out the CREATE statement of a table.
public protocol TableScripting: Sendable {
    func tableScript(table: String, schema: String?) async throws -> String
    func tableSummary(table: String, schema: String?) async throws -> TableSummary
}

/// What the "DDL" popover of a table shows.
@MainActor
@Observable
public final class TableScriptModel {
    public var isShown = false
    public private(set) var text = ""
    public private(set) var summary: String?
    public private(set) var error: String?
    public private(set) var isLoading = false
    var selection = NSRange(location: 0, length: 0)
    private(set) var revision = 0
    @ObservationIgnored private let source: () throws -> (TableScripting, String, String?)

    init(source: @escaping () throws -> (TableScripting, String, String?)) { self.source = source }

    public func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            let (reader, table, schema) = try source()
            text = try await reader.tableScript(table: table, schema: schema)
            revision += 1
            error = nil
            // The statement is worth showing also when the size cannot be read.
            summary = try? await reader.tableSummary(table: table, schema: schema).text
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// The popover behind "DDL": the CREATE statement to read and copy, and the size of the table under it.
struct TableScriptPopover: View {
    @Bindable var model: TableScriptModel
    let style: AppStyle
    @Bindable private var settings = EditorSettings.shared

    init(model: TableScriptModel, style: AppStyle) {
        self.model = model
        self.style = style
    }

    var body: some View {
        VStack(spacing: 0) {
            Group {
                if let error = model.error {
                    Text(error)
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                        .padding(20)
                        .uiID("ddl.failure", text: error)
                } else if model.text.isEmpty {
                    ProgressView().controlSize(.small)
                } else {
                    SQLTextView(
                        text: .constant(model.text), selection: $model.selection, style: style, backslashEscapes: false, revision: model.revision,
                        fontSize: settings.fontSize, wrapLines: settings.wrapLines, identifier: "ddl.editor", readOnly: true
                    )
                    .uiID("ddl.text", text: model.text)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            HStack(spacing: 10) {
                Text(model.summary ?? "")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .uiID("ddl.summary", text: model.summary ?? "")
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(model.text, forType: .string)
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                .disabled(model.text.isEmpty)
                .help("Copy")
                .accessibilityLabel("Copy")
                .uiID("ddl.copy")
                Menu {
                    Toggle("Wrap long lines", isOn: $settings.wrapLines)
                    Button("Bigger text") { settings.increaseFontSize() }
                    Button("Smaller text") { settings.decreaseFontSize() }
                } label: {
                    Image(systemName: "gearshape")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Editor settings")
                .accessibilityLabel("Editor settings")
                .uiID("ddl.settings")
            }
            .controlSize(.small)
            .padding(.horizontal, 12)
            .frame(height: 36)
        }
        .frame(width: 640, height: 420)
        .task { await model.load() }
    }
}

/// The window behind "Advanced..." in the menu of a default: a text, an expression or a sequence.
struct DefaultPopover: View {
    @Bindable var model: StructureModel
    let column: StructureModel.ColumnRow

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Kind", selection: $model.defaultDraft.kind) {
                ForEach(DefaultDraft.Kind.allCases.filter { $0 != .sequence || model.hasSequences }, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .uiID("default.kind", text: model.defaultDraft.kind.rawValue)
            TextField(prompt, text: $model.defaultDraft.text)
                .textFieldStyle(.roundedBorder)
                .font(.system(.body, design: model.defaultDraft.kind == .expression ? .monospaced : .default))
                .uiID("default.text")
            if model.defaultDraft.kind == .sequence {
                Toggle("Create sequence if not exists", isOn: $model.defaultDraft.createsSequence)
                    .uiID("default.create")
            }
            HStack {
                Spacer()
                Button("Cancel") { model.defaultColumn = nil }
                    .keyboardShortcut(.cancelAction)
                    .uiID("default.cancel")
                Button("OK") { model.acceptDefault() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.defaultDraft.kind != .string && model.defaultDraft.text.trimmingCharacters(in: .whitespaces).isEmpty)
                    .uiID("default.ok")
            }
        }
        .padding(16)
        .frame(width: 360)
        .onChange(of: model.defaultDraft.kind) { _, kind in
            if kind == .sequence, model.defaultDraft.text.isEmpty { model.defaultDraft.text = model.sequenceSuggestion(for: column) }
        }
    }

    private var prompt: String {
        switch model.defaultDraft.kind {
        case .string: "Text (empty for an empty text)"
        case .expression: "Expression, as in now()"
        case .sequence: "Name of the sequence"
        }
    }
}
