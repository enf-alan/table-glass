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
    var panes: PaneLayout?
    var addToQueries: () -> Void = {}
    var saveAs: () -> Void = {}

    var body: some View {
        VSplitView {
            SQLTextView(text: $model.text, selection: $model.selection, style: style, backslashEscapes: model.runner?.usesBackslashEscapes ?? false, sql: model.isSQL, revision: model.textRevision,
                edit: model.editRequest, editRevision: model.editRevision, fontSize: settings.fontSize, fonts: .chosen, failure: model.failedRange, wrapLines: settings.wrapLines,
                catalog: model.catalog, completion: settings.completionOptions, spaceAfterSuggestion: settings.spaceAfterSuggestion,
                typing: TypingHelp(
                    closesPairs: settings.closesPairs, uppercasesKeywords: settings.uppercasesKeywords, completeKey: settings.completeKey, indent: settings.indent
                ),
                showsGutter: true, showsInvisibles: settings.showsInvisibles, vim: settings.keyBinding == .vim,
                currentStatement: settings.highlightsStatement ? { model.statementRange(in: $0, selection: $1) } : nil,
                onVimState: { model.vimState = $0 }, onSave: { NSApp.sendAction(#selector(AppCommands.commitChanges(_:)), to: nil, from: nil) }
            )
                .keepsSize(.editor, in: model.showsResults ? panes : nil)
                .frame(minHeight: 80, idealHeight: 220)
                .overlay(alignment: .topLeading) {
                    if model.text.isEmpty {
                        Text(canRun ? model.placeholder : "This kind of database takes no SQL.")
                            .font(.system(size: 13, design: .monospaced))
                            .foregroundStyle(style.secondary)
                            .padding(.leading, 13 + EditorGutter.width(lines: 1, fontSize: settings.fontSize))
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
        .sheet(item: Binding(get: { model.variables }, set: { if $0 == nil { model.variables?.cancel() } })) { variables in
            VariablesSheet(variables: variables, settings: settings)
        }
        .sheet(item: $model.resultsExport) { export in
            ResultsExportSheet(model: export) { model.resultsExport = nil }
        }
    }

    // MARK: The bar under the editor

    private var bar: some View {
        ViewThatFits(in: .horizontal) {
            bar(tight: false)
            // A narrow pane: the caret's place and the words of Beautify give way, Run stays in sight.
            bar(tight: true)
            ScrollView(.horizontal, showsIndicators: false) { bar(tight: true) }
        }
    }

    private func bar(tight: Bool) -> some View {
        // In the reference app's order: settings and the caret on the left; row limit, Beautify and Run on the right.
        HStack(spacing: tight ? 5 : 10) {
            Menu {
                Toggle("Return on Error", isOn: $model.returnOnError)
                Toggle("Wrap lines to Editor Width", isOn: Binding(get: { settings.wrapLines }, set: { settings.wrapLines = $0 }))
                Toggle("Highlight current Query", isOn: setting(\.highlightsStatement))
                Toggle("Show invisible Characters", isOn: setting(\.showsInvisibles))
                Picker("Key binding", selection: setting(\.keyBinding)) {
                    ForEach(EditorSettings.KeyBinding.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                Picker("Result view mode", selection: setting(\.resultMode)) {
                    ForEach(EditorSettings.ResultMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                Picker("Auto Save SQL Query Tab", selection: setting(\.keptTabs)) {
                    ForEach(EditorSettings.KeptTabs.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                Menu("Query params options") {
                    Toggle("Enable query params", isOn: setting(\.asksParameters))
                    Toggle("Allow searching for variables in quotes", isOn: setting(\.parametersInQuotes))
                    Picker("Change query params format", selection: setting(\.parameterFormat)) {
                        ForEach(QueryParameterFormat.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                }
                Menu("Autocomplete options") {
                    Toggle("Automatically UPPERCASE keywords", isOn: setting(\.uppercasesKeywords))
                    Divider()
                    Toggle("Tables", isOn: Binding(get: { settings.suggestTables }, set: { settings.suggestTables = $0 }))
                    Toggle("Functions", isOn: Binding(get: { settings.suggestFunctions }, set: { settings.suggestFunctions = $0 }))
                    Toggle("Keywords", isOn: Binding(get: { settings.suggestKeywords }, set: { settings.suggestKeywords = $0 }))
                    Divider()
                    Toggle("Automatically add a whitespace", isOn: Binding(get: { settings.spaceAfterSuggestion }, set: { settings.spaceAfterSuggestion = $0 }))
                    Toggle("Automatically prefix schemas", isOn: setting(\.prefixesSchemas))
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
            if !tight {
            Text(model.caretText)
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(style.secondary)
                .fixedSize()
                .help("Line, column and offset of the caret")
                .uiID("query.caret", text: model.caretText)
            }
            if !model.vimState.isEmpty {
                Text(model.vimState)
                    .font(.caption.weight(.semibold))
                    .monospaced()
                    .foregroundStyle(style.accent.color)
                    .fixedSize()
                    .help("The mode of the Vim key binding")
                    .uiID("query.vim", text: model.vimState)
            }
            Text(model.status)
                .font(.callout)
                .foregroundStyle(model.statusIsError ? style[.failure] : style[.queryMessage])
                .lineLimit(1)
                .truncationMode(.tail)
                // In a narrow pane it does not push the buttons out.
                .frame(idealWidth: 90, alignment: .leading)
                .help(model.status)
                .uiID("query.status", text: model.status)
            Spacer()
            if model.isMongo {
                Menu {
                    Picker("Syntax", selection: $model.usesCommands) {
                        Text("Mongo Shell (Javascript)").tag(false)
                        Text("Mongo Command").tag(true)
                    }
                    .pickerStyle(.inline)
                } label: {
                    Text(model.usesCommands ? "Mongo Command" : "Mongo Shell")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("What the text is written in")
                .uiID("query.syntax", text: model.usesCommands ? "command" : "shell")
            }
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
            if !tight {
            Button("Beautify ⌘I") { model.perform(.beautify) }
                .disabled(!model.isSQL)
                .help(model.isSQL ? "Lay the SQL out over lines (⌘I). With a selection, only the selection." : "Beautify lays out SQL. This connection has no SQL.")
                .uiID("query.beautify")
            }
            Menu {
                Button("Beautify  ⌘I") { model.perform(.beautify) }
                Button("Uglify  ⇧⌘I") { model.perform(.uglify) }
                Divider()
                Picker("Indent type", selection: setting(\.layout)) {
                    ForEach(SQLFormatter.Layout.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                Picker("Indent with", selection: setting(\.indentsWithTabs)) {
                    Text("Spaces").tag(false)
                    Text("Tabs").tag(true)
                }
                Picker("Indent width", selection: setting(\.indentWidth)) {
                    ForEach(EditorSettings.indentWidths, id: \.self) { Text("\($0)").tag($0) }
                }
                .disabled(settings.indentsWithTabs || settings.layout != .standard)
            } label: {
                Label("Beautify options", systemImage: tight ? "text.alignleft" : "chevron.down").labelStyle(.iconOnly)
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
                    Label(tight ? model.defaultScope.rawValue : "\(model.defaultScope.rawValue) \(model.defaultScope.keys)", systemImage: "play.fill")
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
                    Button("Change Shortcut Keys...") { NSApp.sendAction(#selector(AppCommands.showKeymapSettings(_:)), to: nil, from: nil) }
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

    private func setting<Value>(_ path: ReferenceWritableKeyPath<EditorSettings, Value>) -> Binding<Value> {
        Binding(get: { settings[keyPath: path] }, set: { settings[keyPath: path] = $0 })
    }

    // MARK: Results

    @ViewBuilder private var results: some View {
        if model.entries.isEmpty, model.resultTabs.isEmpty {
            Text(model.isRunning ? "Running..." : "The results of the query show here.")
                .font(.callout)
                .foregroundStyle(style.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .uiID("query.empty")
        } else {
            VStack(spacing: 0) {
                let tabs = model.resultTabs
                if !tabs.isEmpty || model.showsTogether {
                    HStack(spacing: 6) {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 4) {
                                ForEach(Array(tabs.enumerated()), id: \.element.id) { position, tab in
                                    resultPane(tab, id: "query.result.\(position + 1)")
                                }
                                if model.showsTogether {
                                    pane("All results (\(model.resultEntries.count))", selected: showsAll, id: "query.together") {
                                        model.shownEntry = QueryTabModel.togetherID
                                    }
                                }
                                pane("Messages", selected: model.shownGrid == nil && !showsAll, id: "query.messagesTab") { model.shownEntry = nil }
                            }
                            .padding(.vertical, 4)
                        }
                        if model.shownGrid != nil {
                            Picker("View", selection: Binding(get: { model.shownChart != nil }, set: { model.showChart($0) })) {
                                Text("Data").tag(false)
                                Text("Chart").tag(true)
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .fixedSize()
                            .help("The rows, or a chart of them")
                            .uiID("query.view", text: model.shownChart == nil ? "Data" : "Chart")
                        }
                        if model.canLoadMore {
                            Button("Load more") { Task { await model.loadMore() } }
                                .help("The row limit cut this result. Runs the query again for the next rows.")
                                .uiID("query.loadMore")
                        }
                        Menu("Export...") {
                            Button("Export Result") { model.shownGrid?.startExport(.page) }
                                .disabled(model.shownGrid == nil)
                            Button("Export Results from All Tabs") { model.exportAllResults() }
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                        .help("Export the result shown, or every result")
                        .uiID("query.export")
                    }
                    .controlSize(.small)
                    .padding(.horizontal, 8)
                    Divider()
                }
                if let chart = model.shownChart {
                    ResultChartView(model: chart, style: style, addToBoard: model.onAddToBoard == nil ? nil : { model.addChartToBoard($0) })
                } else if let grid = model.shownGrid {
                    TableContentView(model: grid, style: style)
                        .id(ObjectIdentifier(grid))
                } else if showsAll {
                    together
                } else {
                    messages
                }
            }
        }
    }

    private var showsAll: Bool { model.showsTogether && model.shownEntry == QueryTabModel.togetherID }

    /// Every result under its statement.
    private var together: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                ForEach(Array(model.lastResults.enumerated()), id: \.element.id) { position, tab in
                    if let grid = tab.entry.grid {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(SQLScanner.oneLine(tab.entry.sql))
                                .font(.system(size: 12, design: .monospaced))
                                .lineLimit(2)
                                .foregroundStyle(style.foreground.color)
                                .help(tab.entry.sql)
                                .uiID("query.together.\(position + 1)", text: tab.entry.summary)
                            TableContentView(model: grid, style: style)
                                .id(ObjectIdentifier(grid))
                                // The rows, the header and the bar under them; a long result scrolls in its own frame.
                                .frame(height: CGFloat(min(max(grid.resultRowCount, 1), 10)) * 22 + 78)
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                                .overlay(RoundedRectangle(cornerRadius: 6).stroke(style.secondary.opacity(0.3)))
                        }
                    }
                }
            }
            .padding(12)
        }
    }

    /// A result tab with its pin: always shown on a pinned one, else on the one in front.
    private func resultPane(_ tab: QueryTabModel.ResultTab, id: String) -> some View {
        let selected = model.shownEntry == tab.id
        return HStack(spacing: 5) {
            Button { model.shownEntry = tab.id } label: {
                Text(tab.title).font(.callout).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(tab.entry.sql)
            .uiID(id, text: selected ? "selected" : "")
            if selected || tab.isPinned {
                Button { model.togglePin(tab.id) } label: {
                    Image(systemName: tab.isPinned ? "pin.fill" : "pin").font(.caption)
                }
                .buttonStyle(.plain)
                .foregroundStyle(tab.isPinned ? style.accent.color : style.secondary)
                .help(tab.isPinned ? "Unpin this result" : "Keep this result when the next query runs")
                .accessibilityLabel(tab.isPinned ? "Unpin result" : "Pin result")
                .uiID("\(id).pin", text: tab.isPinned ? "pinned" : "")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 3)
        .background(selected ? style.accent.color.opacity(0.26) : Color.clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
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
                        Text(SQLScanner.oneLine(entry.sql))
                            .font(.system(size: 12, design: .monospaced))
                            .lineLimit(2)
                            .foregroundStyle(style.foreground.color)
                        Label(
                            entry.summary + (entry.isFailure ? "" : " · \(QueryTabModel.time(entry.elapsedMs))"),
                            systemImage: entry.isFailure ? "exclamationmark.triangle.fill" : "checkmark.circle"
                        )
                        .font(.callout)
                        .foregroundStyle(entry.isFailure ? style[.failure] : style[.queryMessage])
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

/// Asks for the values of the parameters before the statements run.
private struct VariablesSheet: View {
    @Bindable var variables: QueryVariables
    let settings: EditorSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Variables").font(.headline)
            Text("Each value is put into the statement exactly as typed: write quotes around text, as in 'Berlin'.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                    ForEach($variables.lines) { $line in
                        GridRow {
                            Text(line.name).font(.system(.body, design: .monospaced))
                            TextField("Value", text: $line.value)
                                .textFieldStyle(.roundedBorder)
                                .uiID("variables.\(line.name)", text: line.value)
                        }
                    }
                }
                .padding(2)
            }
            .frame(height: min(CGFloat(variables.lines.count) * 32 + 6, 300))
            HStack {
                Button("Cleanup") { variables.cleanUp(settings) }
                    .help("Empty the lines and forget all remembered values")
                    .uiID("variables.cleanup")
                Spacer()
                Button("Cancel") { variables.cancel() }.keyboardShortcut(.cancelAction).uiID("variables.cancel")
                Button("Apply") { variables.apply() }
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(!variables.isComplete)
                    .help("Run with these values (⌘↩)")
                    .uiID("variables.apply")
            }
        }
        .padding(18)
        .frame(width: 440)
        .onSubmit { variables.apply() }
    }
}
