import AppKit
import SwiftUI

/// A SQL editor tab: the editor on top, a bar with the run controls, the results below.
struct QueryTabView: View {
    @Bindable var model: QueryTabModel
    let style: AppStyle
    /// False for a database that takes no SQL (Redis, MongoDB).
    let canRun: Bool
    /// Saves the text as a saved query, or to a file of the user's choice.
    var settings = EditorSettings.shared
    var addToQueries: () -> Void = {}
    var saveAs: () -> Void = {}

    var body: some View {
        VSplitView {
            SQLTextView(text: $model.text, selection: $model.selection, style: style, backslashEscapes: model.runner?.usesBackslashEscapes ?? false, sql: model.isSQL, revision: model.textRevision,
                edit: model.editRequest, editRevision: model.editRevision, fontSize: settings.fontSize, wrapLines: settings.wrapLines,
                catalog: model.catalog, completion: settings.completionOptions, spaceAfterSuggestion: settings.spaceAfterSuggestion
            )
                .frame(minHeight: 80, idealHeight: 220)
                .overlay(alignment: .topLeading) {
                    if model.text.isEmpty {
                        Text(canRun ? model.placeholder : "This kind of database takes no SQL.")
                            .font(.system(size: 13, design: .monospaced))
                            .foregroundStyle(style.secondary)
                            .padding(.leading, 13)
                            .padding(.top, 8)
                            .allowsHitTesting(false)
                            .uiID("query.hint")
                    }
                }
            if model.showsResults {
            VStack(spacing: 0) {
                bar
                Divider()
                results
            }
            .frame(minHeight: 120, idealHeight: 320)
            }
        }
    }

    // MARK: The bar under the editor

    private var bar: some View {
        // In the reference app's order: settings and the caret on the left; row limit, Beautify and Run on the right.
        HStack(spacing: 10) {
            Menu {
                Toggle("Return on Error", isOn: $model.returnOnError)
                Toggle("Wrap lines to Editor Width", isOn: Binding(get: { settings.wrapLines }, set: { settings.wrapLines = $0 }))
                Menu("Autocomplete options") {
                    Toggle("Tables", isOn: Binding(get: { settings.suggestTables }, set: { settings.suggestTables = $0 }))
                    Toggle("Functions", isOn: Binding(get: { settings.suggestFunctions }, set: { settings.suggestFunctions = $0 }))
                    Toggle("Keywords", isOn: Binding(get: { settings.suggestKeywords }, set: { settings.suggestKeywords = $0 }))
                    Divider()
                    Toggle("Automatically add a whitespace", isOn: Binding(get: { settings.spaceAfterSuggestion }, set: { settings.spaceAfterSuggestion = $0 }))
                    Divider()
                    Toggle("Disable all suggestions", isOn: Binding(get: { settings.suggestsNothing }, set: { settings.setSuggestions(off: $0) }))
                }
                Picker("Font Size", selection: Binding(get: { settings.fontSize }, set: { settings.fontSize = $0 })) {
                    ForEach(EditorSettings.fontSizes, id: \.self) { Text("\(Int($0))").tag($0) }
                }
            } label: {
                Label("Editor settings", systemImage: "gearshape").labelStyle(.iconOnly)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Editor settings")
            .accessibilityLabel("Editor settings")
            .uiID("query.settings")
            Text(model.caretText)
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(style.secondary)
                .fixedSize()
                .help("Line, column and offset of the caret")
                .uiID("query.caret", text: model.caretText)
            Text(model.status)
                .font(.callout)
                .foregroundStyle(model.statusIsError ? Color.red : style.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(model.status)
                .uiID("query.status", text: model.status)
            Spacer()
            Menu {
                Picker("Row limit", selection: $model.rowLimit) {
                    ForEach(QueryTabModel.rowLimits, id: \.self) { Text(QueryTabModel.label(for: $0)).tag($0) }
                }
                .pickerStyle(.inline)
            } label: {
                Text(QueryTabModel.label(for: model.rowLimit))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("How many rows of each statement to keep")
            .uiID("query.limit", text: QueryTabModel.label(for: model.rowLimit))
            Button("Beautify ⌘I") { model.perform(.beautify) }
                .disabled(!model.isSQL)
                .help(model.isSQL ? "Lay the SQL out over lines (⌘I). With a selection, only the selection." : "Beautify lays out SQL. This connection has no SQL.")
                .uiID("query.beautify")
            Menu {
                Button("Beautify  ⌘I") { model.perform(.beautify) }
                Button("Uglify  ⇧⌘I") { model.perform(.uglify) }
            } label: {
                Label("Beautify options", systemImage: "chevron.down").labelStyle(.iconOnly)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .disabled(!model.isSQL)
            .help("Beautify or Uglify")
            .accessibilityLabel("Beautify options")
            .uiID("query.beautifyMenu")
            if model.isRunning {
                Button {
                    Task { await model.cancel() }
                } label: {
                    Label("Cancel", systemImage: "stop.fill")
                }
                .help("Stop the running query")
                .uiID("query.cancel")
                ProgressView().controlSize(.small)
            } else {
                Button {
                    Task { await model.run(model.defaultScope) }
                } label: {
                    Label("\(model.defaultScope.rawValue) \(model.defaultScope.keys)", systemImage: "play.fill")
                }
                .disabled(!canRun)
                .help(model.defaultScope == .current ? "Run the selected text, or the statement at the caret" : "Run every statement")
                .uiID("query.run", text: model.defaultScope.rawValue)
                Menu {
                    Button("Run Current") { Task { await model.run(.current) } }
                    Button("Run All") { Task { await model.run(.all) } }
                    Divider()
                    Picker("Default", selection: $model.defaultScope) {
                        ForEach(QueryTabModel.Scope.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    Divider()
                    Button("Explain Current") { Task { await model.run(.current, explain: true) } }
                        .disabled(!model.canExplain)
                    Divider()
                    Button("Add to Queries") { addToQueries() }
                    Button("Save SQL as...") { saveAs() }
                } label: {
                    Label("Run options", systemImage: "chevron.down").labelStyle(.iconOnly)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .disabled(!canRun)
                .help("Run current or all, and which one the button does")
                .accessibilityLabel("Run options")
                .uiID("query.runMenu")
            }
        }
        .controlSize(.small)
        .padding(.horizontal, 10)
        .frame(height: 30)
    }

    // MARK: Results

    @ViewBuilder private var results: some View {
        if model.entries.isEmpty {
            Text(model.isRunning ? "Running..." : "The results of the query show here.")
                .font(.callout)
                .foregroundStyle(style.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .uiID("query.empty")
        } else {
            VStack(spacing: 0) {
                let sets = model.resultEntries
                if !sets.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 4) {
                            ForEach(Array(sets.enumerated()), id: \.element.id) { position, entry in
                                pane(QueryTabModel.resultTitle(entry.sql, position: position + 1), selected: model.shownEntry == entry.id, id: "query.result.\(position + 1)") {
                                    model.shownEntry = entry.id
                                }
                                .help(entry.sql)
                            }
                            pane("Messages", selected: shown == nil, id: "query.messagesTab") { model.shownEntry = nil }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                    }
                    Divider()
                }
                if let grid = shown {
                    TableContentView(model: grid, style: style)
                        .id(ObjectIdentifier(grid))
                } else {
                    messages
                }
            }
        }
    }

    /// The grid of the result set that is shown; `nil` when the messages are.
    private var shown: TableGridModel? {
        model.entries.first { $0.id == model.shownEntry }?.grid
    }

    private func pane(_ title: String, selected: Bool, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.callout)
                .padding(.horizontal, 10)
                .padding(.vertical, 3)
                .background(selected ? style.accent.color.opacity(0.26) : Color.clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .uiID(id, text: selected ? "selected" : "")
    }

    private var messages: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(model.entries) { entry in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.sql.replacingOccurrences(of: "\n", with: " "))
                            .font(.system(size: 12, design: .monospaced))
                            .lineLimit(2)
                            .foregroundStyle(style.foreground.color)
                        Label(
                            entry.summary + (entry.isFailure ? "" : " · \(QueryTabModel.time(entry.elapsedMs))"),
                            systemImage: entry.isFailure ? "exclamationmark.triangle.fill" : "checkmark.circle"
                        )
                        .font(.callout)
                        .foregroundStyle(entry.isFailure ? Color.red : style.secondary)
                        .textSelection(.enabled)
                        .uiID("query.message.\(entry.number)", text: entry.summary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(12)
        }
    }
}
