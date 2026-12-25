import AppKit
import Observation
import SwiftUI

/// The Preferences window.
@MainActor
final class SettingsWindowController: NSWindowController {
    let model = SettingsModel()

    init(appearanceStore: AppearanceStore, lock: PasscodeLock, settings: AppSettings = .shared, editor: EditorSettings = .shared) {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 620),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Preferences"
        window.isReleasedWhenClosed = false
        let host = NSHostingController(rootView: SettingsView(model: model, settings: settings, editor: editor, appearance: appearanceStore, lock: lock))
        host.sizingOptions = [.preferredContentSize]
        window.contentViewController = host
        window.center()
        window.setFrameAutosaveName("SettingsWindow")
        super.init(window: window)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("SettingsWindowController is created in code")
    }
}

/// The panes of the Preferences window.
public enum SettingsPane: String, CaseIterable, Sendable {
    case general = "General"
    case table = "Table"
    case editor = "Editor"
    case themes = "Fonts & Themes"
    case security = "Security"
    case connections = "Connections"
    case keymap = "Keymap"
    case ai = "AI Agent"
    case mcp = "MCP"
    case about = "About"

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .table: "tablecells"
        case .editor: "text.cursor"
        case .themes: "paintpalette"
        case .security: "lock.shield"
        case .connections: "externaldrive.connected.to.line.below"
        case .keymap: "keyboard"
        case .ai: "sparkles"
        case .mcp: "point.3.connected.trianglepath.dotted"
        case .about: "info.circle"
        }
    }
}

/// One setting: where it lives and the words it is found by.
public enum SettingItem: String, CaseIterable, Sendable {
    case newTabOpens, reopensWorkspaces, startsForTasks, checksForUpdates, language
    case connectionsFolder, queriesFolder, othersFolder, restoreFolders, sources
    case queryTimeout, keepsAlive, progressStyle, offersFolder, csvDelimiter, csvQuote, csvLineBreak, csvDecimal
    case numbersTableRows, numbersResultRows, shadesRows, hidesScrollers, showsWKT, estimatesRowsOver
    case editorFontSize, wrapLines, suggestTables, suggestFunctions, suggestKeywords, spaceAfterSuggestion
    case completeKey, uppercasesKeywords, closesPairs, indentsWithTabs, indentWidth, keptTabs, resultMode
    case asksParameters, parametersInQuotes, parameterFormat, parameterExample
    case autoSavesQueries, prefixesSchemas
    case layout, keyBinding, highlightsStatement, showsInvisibles
    case appearanceMode, lightStyle, darkStyle, opacity, blur
    case editorFont, tableFont, sidebarFont
    case passcode, changePasscode, passcodeTouchID, autoLock, safeModeTouchID
    case defaultSafeMode, warnsWithoutWhere
    case shortcuts
    case aiAgent
    case mcpServer
    case version, acknowledgements

    public var pane: SettingsPane {
        switch self {
        case .newTabOpens, .reopensWorkspaces, .startsForTasks, .checksForUpdates, .language: .general
        case .connectionsFolder, .queriesFolder, .othersFolder, .restoreFolders, .sources: .connections
        case .queryTimeout, .keepsAlive, .progressStyle, .offersFolder, .csvDelimiter, .csvQuote, .csvLineBreak, .csvDecimal: .general
        case .estimatesRowsOver: .table
        case .numbersTableRows, .numbersResultRows, .shadesRows, .hidesScrollers, .showsWKT: .table
        case .editorFontSize, .wrapLines, .suggestTables, .suggestFunctions, .suggestKeywords, .spaceAfterSuggestion: .editor
        case .completeKey, .uppercasesKeywords, .closesPairs, .indentsWithTabs, .indentWidth, .keptTabs, .resultMode: .editor
        case .asksParameters, .parametersInQuotes, .parameterFormat, .parameterExample: .editor
        case .autoSavesQueries, .prefixesSchemas, .layout, .keyBinding, .highlightsStatement, .showsInvisibles: .editor
        case .appearanceMode, .lightStyle, .darkStyle, .opacity, .blur, .editorFont, .tableFont, .sidebarFont: .themes
        case .passcode, .changePasscode, .passcodeTouchID, .autoLock, .safeModeTouchID, .defaultSafeMode, .warnsWithoutWhere: .security
        case .shortcuts: .keymap
        case .aiAgent: .ai
        case .mcpServer: .mcp
        case .version, .acknowledgements: .about
        }
    }

    public var label: String {
        switch self {
        case .newTabOpens: "Command + T to open"
        case .reopensWorkspaces: "Reopen closed workspaces at startup"
        case .startsForTasks: "Auto start TableGlass for scheduled tasks"
        case .checksForUpdates: "Automatically check for updates"
        case .language: "Language"
        case .connectionsFolder: "Connections"
        case .queriesFolder: "Queries/History"
        case .othersFolder: "Others"
        case .restoreFolders: "Folders"
        case .sources: "Connection Sources"
        case .acknowledgements: "Acknowledgements"
        case .queryTimeout: "Query time-out in seconds (0: never ask)"
        case .keepsAlive: "Keep connections alive (ping every 30 seconds)"
        case .progressStyle: "Progress in the status area"
        case .offersFolder: "Offer to open the folder after an export"
        case .csvDelimiter: "Default CSV delimiter"
        case .csvQuote: "Default CSV quote character"
        case .csvLineBreak: "Default CSV line break"
        case .csvDecimal: "Default CSV decimal mark"
        case .estimatesRowsOver: "Estimate the row count above (0: always count)"
        case .numbersTableRows: "Show line numbers in table view"
        case .numbersResultRows: "Show line numbers in query results"
        case .shadesRows: "Alternating row background colors"
        case .hidesScrollers: "Auto hide table scrollers"
        case .showsWKT: "Automatically convert geometry to WKT"
        case .editorFontSize: "Editor font size"
        case .wrapLines: "Wrap long lines"
        case .suggestTables: "Suggest tables and columns"
        case .suggestFunctions: "Suggest functions"
        case .suggestKeywords: "Suggest keywords"
        case .spaceAfterSuggestion: "Insert a space after a suggestion"
        case .completeKey: "Complete Key"
        case .uppercasesKeywords: "Automatically UPPERCASE keywords"
        case .closesPairs: "Automatically insert closing braces and quotes"
        case .indentsWithTabs: "Indent with"
        case .indentWidth: "Indent width"
        case .keptTabs: "Auto Save SQL Query Tab"
        case .resultMode: "Result view mode"
        case .autoSavesQueries: "Automatically save queries while editing"
        case .prefixesSchemas: "Automatically prefix schemas"
        case .layout: "Indent type"
        case .keyBinding: "Key binding"
        case .highlightsStatement: "Highlight current query"
        case .showsInvisibles: "Show invisible characters"
        case .asksParameters: "Enable query params"
        case .parametersInQuotes: "Allow searching for variables in quotes"
        case .parameterFormat: "Variable format"
        case .parameterExample: "Example"
        case .appearanceMode: "Appearance"
        case .editorFont: "SQL editor font and line height"
        case .tableFont: "Data table font, size and padding"
        case .sidebarFont: "Left sidebar font, size and padding"
        case .lightStyle: "Light style"
        case .darkStyle: "Dark style"
        case .opacity: "Opacity"
        case .blur: "Blur"
        case .passcode: "Enable Passcode"
        case .changePasscode: "Passcode"
        case .passcodeTouchID: "Unlock Passcode with Touch ID"
        case .autoLock: "Auto lock if away for"
        case .safeModeTouchID: "Unlock Safe Mode with Touch ID"
        case .defaultSafeMode: "Default Safe Mode for new connection"
        case .warnsWithoutWhere: "Warn before UPDATE or DELETE without WHERE"
        case .shortcuts: "Keyboard shortcuts"
        case .aiAgent: "Assistant"
        case .mcpServer: "MCP Server"
        case .version: "Version"
        }
    }

    /// Other words a search finds it by.
    var keywords: String {
        switch self {
        case .newTabOpens: "new tab ⌘T"
        case .reopensWorkspaces: "restore session launch"
        case .startsForTasks: "backup sync schedule background launch agent"
        case .checksForUpdates: "new version release software update"
        case .language: "english translation"
        case .connectionsFolder: "groups path location storage"
        case .queriesFolder: "saved queries folder path location storage"
        case .othersFolder: "boards recent folder path location storage"
        case .restoreFolders: "default path location"
        case .sources: "shared team folder add remove"
        case .acknowledgements: "licences licenses open source libraries credits"
        case .queryTimeout: "slow long timeout"
        case .keepsAlive: "idle keepalive"
        case .progressStyle: "running spinner bar"
        case .offersFolder: "finder"
        case .csvDelimiter, .csvQuote, .csvLineBreak, .csvDecimal: "export separator"
        case .estimatesRowsOver: "statistics total big tables"
        case .numbersTableRows, .numbersResultRows: "row numbers grid"
        case .shadesRows: "stripes zebra shade colour grid"
        case .hidesScrollers: "scroll bar grid"
        case .showsWKT: "postgis point polygon map"
        case .editorFontSize: "text size"
        case .wrapLines: "line wrap"
        case .suggestTables, .suggestFunctions, .suggestKeywords, .spaceAfterSuggestion: "autocomplete completion"
        case .completeKey: "autocomplete enter tab accept"
        case .uppercasesKeywords: "capitals upper case"
        case .closesPairs: "brackets parentheses"
        case .indentsWithTabs, .indentWidth: "spaces tabs beautify"
        case .keptTabs: "remember text reopen"
        case .resultMode: "append tabs"
        case .autoSavesQueries: "auto save file"
        case .prefixesSchemas: "autocomplete table suggestion"
        case .layout: "beautify format style tabular"
        case .keyBinding: "sublime vim keys modal"
        case .highlightsStatement: "statement background"
        case .showsInvisibles: "whitespace spaces tabs line ends"
        case .asksParameters, .parametersInQuotes, .parameterFormat, .parameterExample: "parameters variables placeholder"
        case .appearanceMode: "auto light dark theme"
        case .editorFont, .tableFont, .sidebarFont: "typeface row spacing"
        case .lightStyle, .darkStyle: "theme color colour"
        case .opacity, .blur: "transparent transparency glass background"
        case .passcode, .changePasscode, .autoLock: "lock password code protection"
        case .passcodeTouchID, .safeModeTouchID: "fingerprint finger biometric"
        case .defaultSafeMode: "alert silent protection"
        case .warnsWithoutWhere: "all rows protection"
        case .shortcuts: "keymap keys hotkey " + KeyAction.allCases.map(\.title).joined(separator: " ")
        case .aiAgent: "ai agent llm chat assistant openai anthropic claude google gemini openrouter deepseek ollama codex acp api key model provider"
        case .mcpServer: "ai agent claude codex cursor token port remote integrations activity approval"
        case .version: "build about"
        }
    }
}

/// Which pane is shown and what is typed in the search field.
@MainActor
@Observable
public final class SettingsModel {
    public var pane = SettingsPane.general
    public var search = ""
    /// Says "Copied" for a moment after the version was copied.
    public var copied = false

    /// The sheet with the libraries, while it is open.
    var showsLibraries = false
    var librarySearch = ""
    var library: String?
    var explainsLanguage = false
    /// Counts up when a folder was chosen; the paths are read from the defaults.
    var folderChanges = 0
    var folderProblem: String?

    /// The list of connections with its sources.
    @ObservationIgnored weak var connections: WelcomeModel?
    var sourceProblem: String?
    /// The source "Remove" asks about.
    var removing: ConnectionSource?

    func choose(_ folder: URL?, for kind: DataFolders.Kind) {
        do {
            try DataFolders().choose(folder, for: kind)
            folderProblem = nil
        } catch {
            folderProblem = "The files could not be copied: \(error.localizedDescription)"
        }
        folderChanges += 1
    }

    func restoreFolders() {
        for kind in DataFolders.Kind.allCases { choose(nil, for: kind) }
    }

    /// The MCP pane; `nil` in tests of the other panes.
    var mcp: MCPPaneModel?
    var ai: AIPaneModel?

    /// Fonts & Themes.
    public let themes = ThemeSettingsModel()

    /// The sheet for a passcode, while it is open.
    var passcodeSetup: PasscodeSetupView.Model?
    /// Why a choice of the passcode could not be kept.
    var passcodeProblem: String?

    public init() {}

    public var isSearching: Bool { !search.trimmingCharacters(in: .whitespaces).isEmpty }

    /// The settings to show: those of the pane, or, while searching, every one that matches.
    public var items: [SettingItem] {
        let query = search.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return SettingItem.allCases.filter { $0.pane == pane } }
        return SettingItem.allCases.filter {
            $0.label.localizedCaseInsensitiveContains(query) || $0.keywords.localizedCaseInsensitiveContains(query)
                || $0.pane.rawValue.localizedCaseInsensitiveContains(query)
        }
    }

    /// "TableGlass 0.1.0 (22), macOS 26.2".
    public static var versionInfo: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "development"
        let build = info?["CFBundleVersion"] as? String ?? "0"
        let system = ProcessInfo.processInfo.operatingSystemVersion
        return "TableGlass \(version) (\(build)), macOS \(system.majorVersion).\(system.minorVersion)"
    }
}

/// The Preferences window: the panes on the left, the settings of one pane (or of a search) on the right.
struct SettingsView: View {
    @Bindable var model: SettingsModel
    @Bindable var settings: AppSettings
    @Bindable var editor: EditorSettings
    @Bindable var grid = GridSettings.shared
    @Bindable var appearance: AppearanceStore
    var lock: PasscodeLock
    var keymap: KeymapStore = .shared

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                TextField("Search", text: $model.search)
                    .textFieldStyle(.roundedBorder)
                    .uiID("settings.search")
                ForEach(SettingsPane.allCases, id: \.self) { pane in
                    let picked = !model.isSearching && model.pane == pane
                    Button {
                        model.search = ""
                        model.pane = pane
                    } label: {
                        Label(pane.rawValue, systemImage: pane.symbol)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .background(picked ? Color.accentColor.opacity(0.22) : .clear, in: RoundedRectangle(cornerRadius: 6))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .uiID("settings.pane.\(pane.rawValue)", text: picked ? "picked" : "")
                }
                Spacer()
            }
            .padding(12)
            .frame(width: 190)
            Divider()
            VStack(alignment: .leading, spacing: 16) {
                let title = model.isSearching ? "Search results" : model.pane.rawValue
                Text(title)
                    .font(.title3.weight(.semibold))
                    .uiID("settings.title", text: title)
                let items = model.items
                if !model.isSearching, model.pane == .keymap {
                    KeymapPane(keymap: keymap)
                } else if !model.isSearching, model.pane == .themes {
                    ThemesPane(model: model.themes, appearance: appearance, themes: appearance.themes)
                } else if !model.isSearching, model.pane == .mcp, let mcp = model.mcp {
                    MCPPane(model: mcp)
                } else if !model.isSearching, model.pane == .ai, let ai = model.ai {
                    AIPane(model: ai)
                } else if items.isEmpty {
                    Text("No settings match \"\(model.search.trimmingCharacters(in: .whitespaces))\".")
                        .foregroundStyle(.secondary)
                        .uiID("settings.empty")
                } else {
                    ScrollView {
                    Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 12) {
                        ForEach(items, id: \.self) { item in
                            GridRow {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(item.label)
                                    if model.isSearching {
                                        Text(item.pane.rawValue)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .frame(width: !model.isSearching && [.connections, .about].contains(model.pane) ? 130 : 310, alignment: .leading)
                                control(for: item)
                            }
                        }
                    }
                    .uiID("settings.items", text: items.map(\.rawValue).joined(separator: ","))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    // Shows that a long pane goes on below.
                    .scrollIndicatorsFlash(trigger: model.pane)
                    .scrollIndicators(.visible)
                }
                if !model.isSearching { footer }
                if model.isSearching || (![.keymap, .themes, .ai, .mcp].contains(model.pane)) { Spacer(minLength: 0) }
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(width: 800, height: 620)
        .sheet(isPresented: Binding(get: { model.passcodeSetup != nil }, set: { if !$0 { model.passcodeSetup = nil } })) {
            if let setup = model.passcodeSetup {
                PasscodeSetupView(model: setup) { model.passcodeSetup = nil }
            }
        }
        .sheet(isPresented: $model.showsLibraries) {
            if let list = Acknowledgements.bundled { AcknowledgementsView(model: model, list: list) { model.showsLibraries = false } }
        }
        .alert("Remove \"\(model.removing?.name ?? "")\" from the list?", isPresented: Binding(get: { model.removing != nil }, set: { if !$0 { model.removing = nil } }), presenting: model.removing) { source in
            Button("Remove", role: .destructive) { model.connections?.store.removeSource(source.id) }
            Button("Cancel", role: .cancel) {}
        } message: { Text(WelcomeModel.removalText($0)) }
        .alert("Change the language", isPresented: $model.explainsLanguage) {
            Button("Open System Settings") { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Localization-Settings.extension")!) }
            Button("OK", role: .cancel) {}
        } message: {
            Text("TableGlass follows the language of the Mac. One app can have another language under System Settings > General > Language & Region > Applications. For now TableGlass is in English only.")
        }
    }

    private func setUpPasscode(_ purpose: PasscodeSetupView.Purpose) {
        model.passcodeProblem = nil
        model.passcodeSetup = PasscodeSetupView.Model(purpose: purpose, lock: lock)
    }

    @ViewBuilder private func control(for item: SettingItem) -> some View {
        switch item {
        case .newTabOpens:
            Picker("", selection: $settings.newTabOpens) {
                ForEach(AppSettings.NewTab.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .labelsHidden()
            .frame(width: 200, alignment: .leading)
            .uiID("settings.newTabOpens", text: settings.newTabOpens.label)
        case .reopensWorkspaces: toggle($settings.reopensWorkspaces, id: "settings.reopensWorkspaces")
        case .startsForTasks: toggle($settings.startsForTasks, id: "settings.startsForTasks")
        case .checksForUpdates: toggle($settings.checksForUpdates, id: "settings.checksForUpdates")
        case .language:
            HStack(spacing: 10) {
                Text("English")
                Button("Change Language...") { model.explainsLanguage = true }.uiID("settings.language")
            }
        case .connectionsFolder: folder(.connections)
        case .queriesFolder: folder(.queries)
        case .othersFolder: folder(.others)
        case .restoreFolders:
            Button("Restore Defaults") { model.restoreFolders() }
                .disabled(model.folderChanges >= 0 && DataFolders.Kind.allCases.allSatisfy { DataFolders().chosen($0) == nil })
                .uiID("settings.restoreFolders")
        case .sources: sources
        case .acknowledgements:
            Button("Show Libraries...") { model.showsLibraries = true }
                .disabled(Acknowledgements.bundled == nil)
                .uiID("settings.acknowledgements")
        case .queryTimeout: number($settings.queryTimeout, id: "settings.queryTimeout")
        case .estimatesRowsOver: number($settings.estimatesRowsOver, id: "settings.estimatesRowsOver")
        case .keepsAlive: toggle($settings.keepsAlive, id: "settings.keepsAlive")
        case .offersFolder: toggle($settings.offersFolder, id: "settings.offersFolder")
        case .progressStyle: choice($settings.progressStyle, id: "settings.progressStyle")
        case .csvDelimiter:
            // One's own delimiter is typed in the export window.
            Picker("", selection: $settings.csvDelimiter) {
                ForEach(ExportOptions.Delimiter.allCases.filter { $0 != .custom }, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .labelsHidden().frame(width: 240, alignment: .leading)
            .uiID("settings.csvDelimiter", text: settings.csvDelimiter.rawValue)
        case .csvQuote: choice($settings.csvQuote, id: "settings.csvQuote")
        case .csvLineBreak: choice($settings.csvLineBreak, id: "settings.csvLineBreak")
        case .csvDecimal: choice($settings.csvDecimal, id: "settings.csvDecimal")
        case .numbersTableRows: toggle($grid.numbersTableRows, id: "settings.numbersTableRows")
        case .numbersResultRows: toggle($grid.numbersResultRows, id: "settings.numbersResultRows")
        case .shadesRows: toggle($grid.shadesRows, id: "settings.shadesRows")
        case .hidesScrollers: toggle($grid.hidesScrollers, id: "settings.hidesScrollers")
        case .showsWKT: toggle($grid.showsWKT, id: "settings.showsWKT")
        case .editorFontSize:
            Picker("", selection: $editor.fontSize) {
                ForEach(EditorSettings.fontSizes, id: \.self) { Text("\(Int($0))").tag($0) }
            }
            .labelsHidden()
            .frame(width: 80, alignment: .leading)
            .uiID("settings.editorFontSize", text: "\(Int(editor.fontSize))")
        case .wrapLines: toggle($editor.wrapLines, id: "settings.wrapLines")
        case .suggestTables: toggle($editor.suggestTables, id: "settings.suggestTables")
        case .suggestFunctions: toggle($editor.suggestFunctions, id: "settings.suggestFunctions")
        case .suggestKeywords: toggle($editor.suggestKeywords, id: "settings.suggestKeywords")
        case .spaceAfterSuggestion: toggle($editor.spaceAfterSuggestion, id: "settings.spaceAfterSuggestion")
        case .completeKey: choice($editor.completeKey, id: "settings.completeKey")
        case .uppercasesKeywords: toggle($editor.uppercasesKeywords, id: "settings.uppercasesKeywords")
        case .closesPairs: toggle($editor.closesPairs, id: "settings.closesPairs")
        case .indentsWithTabs:
            Picker("", selection: $editor.indentsWithTabs) {
                Text("Spaces").tag(false)
                Text("Tabs").tag(true)
            }
            .labelsHidden().frame(width: 200, alignment: .leading)
            .uiID("settings.indentsWithTabs", text: editor.indentsWithTabs ? "Tabs" : "Spaces")
        case .indentWidth:
            Picker("", selection: $editor.indentWidth) {
                ForEach(EditorSettings.indentWidths, id: \.self) { Text("\($0)").tag($0) }
            }
            .labelsHidden().frame(width: 80, alignment: .leading)
            .disabled(editor.indentsWithTabs || editor.layout != .standard)
            .uiID("settings.indentWidth", text: "\(editor.indentWidth)")
        case .keptTabs: choice($editor.keptTabs, id: "settings.keptTabs")
        case .resultMode: choice($editor.resultMode, id: "settings.resultMode")
        case .autoSavesQueries: toggle(Bindable(LibrarySettings.shared).autoSaves, id: "settings.autoSavesQueries")
        case .prefixesSchemas: toggle($editor.prefixesSchemas, id: "settings.prefixesSchemas")
        case .layout: choice($editor.layout, id: "settings.layout")
        case .keyBinding: choice($editor.keyBinding, id: "settings.keyBinding")
        case .highlightsStatement: toggle($editor.highlightsStatement, id: "settings.highlightsStatement")
        case .showsInvisibles: toggle($editor.showsInvisibles, id: "settings.showsInvisibles")
        case .asksParameters: toggle($editor.asksParameters, id: "settings.asksParameters")
        case .parametersInQuotes: toggle($editor.parametersInQuotes, id: "settings.parametersInQuotes")
        case .parameterFormat:
            Picker("", selection: $editor.parameterFormat) {
                ForEach(QueryParameterFormat.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .labelsHidden().frame(width: 200, alignment: .leading)
            .uiID("settings.parameterFormat", text: editor.parameterFormat.label)
        case .parameterExample:
            Text(editor.parameterFormat.example).font(.callout.monospaced()).textSelection(.enabled)
                .uiID("settings.parameterExample", text: editor.parameterFormat.example)
        case .appearanceMode: choice($appearance.mode, id: "settings.appearanceMode")
        case .editorFont: themesButton(.editor)
        case .tableFont: themesButton(.table)
        case .sidebarFont: themesButton(.application)
        case .lightStyle:
            stylePicker($appearance.lightStyle, dark: false)
                .uiID("settings.lightStyle")
        case .darkStyle:
            stylePicker($appearance.darkStyle, dark: true)
                .uiID("settings.darkStyle")
        case .opacity:
            slider(
                value: Binding(
                    get: { appearance.appearance.opacity * 100 },
                    set: { appearance.appearance = WindowAppearance(opacity: $0 / 100, blur: appearance.appearance.blur) }
                ),
                range: WindowAppearance.opacityRange.lowerBound * 100...WindowAppearance.opacityRange.upperBound * 100,
                text: "\(Int((appearance.appearance.opacity * 100).rounded()))%", id: "settings.opacity"
            )
        case .blur:
            slider(
                value: Binding(
                    get: { appearance.appearance.blur },
                    set: { appearance.appearance = WindowAppearance(opacity: appearance.appearance.opacity, blur: $0) }
                ),
                range: WindowAppearance.blurRange,
                text: "\(Int(appearance.appearance.blur.rounded()))", id: "settings.blur"
            )
        case .passcode:
            // The switch follows when the sheet is done.
            toggle(Binding(get: { lock.isEnabled }, set: { setUpPasscode($0 ? .new : .turnOff) }), id: "settings.passcode")
        case .changePasscode:
            Button("Change Passcode...") { setUpPasscode(.change) }
                .disabled(!lock.isEnabled)
                .uiID("settings.changePasscode")
        case .passcodeTouchID:
            toggle(Binding(get: { lock.offersTouchID }, set: { model.passcodeProblem = lock.choose(touchID: $0) }), id: "settings.passcodeTouchID")
                .disabled(!lock.isEnabled || !lock.finger.isAvailable)
                .help(lock.finger.isAvailable ? "" : "This Mac has no Touch ID, or no finger is set up")
        case .autoLock:
            Picker("", selection: Binding(get: { lock.autoLock }, set: { model.passcodeProblem = lock.choose(autoLock: $0) })) {
                ForEach(PasscodeLock.AutoLock.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .labelsHidden()
            .frame(width: 200, alignment: .leading)
            .disabled(!lock.isEnabled)
            .uiID("settings.autoLock", text: lock.autoLock.rawValue)
        case .safeModeTouchID:
            toggle(Binding(get: { settings.safeModeTouchID && lock.finger.isAvailable }, set: { settings.safeModeTouchID = $0 }), id: "settings.safeModeTouchID")
                .disabled(!lock.finger.isAvailable)
                .help(lock.finger.isAvailable ? "" : "This Mac has no Touch ID, or no finger is set up")
        case .defaultSafeMode:
            Picker("", selection: $settings.defaultSafeMode) {
                ForEach(SafeMode.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .labelsHidden()
            .frame(width: 200, alignment: .leading)
            .uiID("settings.defaultSafeMode", text: settings.defaultSafeMode.label)
        case .warnsWithoutWhere: toggle($settings.warnsWithoutWhere, id: "settings.warnsWithoutWhere")
        case .aiAgent: Button("Open AI Agent...") { model.search = ""; model.pane = .ai }.uiID("settings.aiAgent")
        case .mcpServer: Button("Open MCP...") { model.search = ""; model.pane = .mcp }.uiID("settings.mcpServer")
        case .shortcuts:
            Button("Show Keymap") {
                model.search = ""
                model.pane = .keymap
            }
            .uiID("settings.shortcuts")
        case .version:
            HStack(spacing: 10) {
                Text(SettingsModel.versionInfo)
                    .textSelection(.enabled)
                    .uiID("settings.version", text: SettingsModel.versionInfo)
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(SettingsModel.versionInfo, forType: .string)
                    model.copied = true
                    Task {
                        try? await Task.sleep(for: .seconds(2))
                        model.copied = false
                    }
                } label: {
                    Image(systemName: model.copied ? "checkmark" : "doc.on.doc")
                }
                .help(model.copied ? "Copied" : "Copy Version Info")
                .accessibilityLabel("Copy Version Info")
                .uiID("settings.copyVersion", text: model.copied ? "Copied" : "Copy Version Info")
            }
        }
    }

    /// What a pane says or offers under its settings.
    @ViewBuilder private var footer: some View {
        switch model.pane {
        case .general:
            note("Once a day TableGlass asks GitHub whether there is a newer release; nothing about you or your connections is sent.")
            note("The time-out asks what to do with a query that is still running; it does not stop it by itself. The CSV settings are what an export starts with.")
        case .table:
            note("These apply to every table and query result.")
        case .editor:
            note("These apply to every SQL editor. The font size also follows ⌘+ and ⌘-. The tabular indent types line the keywords up in a column of fixed width and ignore the indent settings.")
        case .themes, .keymap, .ai, .mcp:
            EmptyView()
        case .connections:
            if model.folderChanges >= 0, DataFolders.Kind.allCases.contains(where: { DataFolders().folder($0) != DataFolders.running[$0] }) {
                Label("Quit and open TableGlass again to use the chosen folders.", systemImage: "arrow.clockwise.circle.fill")
                    .uiID("settings.foldersWait")
            }
            if let problem = model.folderProblem {
                Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).uiID("settings.folderProblem", text: problem)
            }
            note("A connection source is a folder that others can use too, for example on a synced drive. Its connections show in the list under its name.\n\nOthers holds themes, metrics boards and the list of recent files. What TableGlass has so far is copied to a new folder; files that are there already are kept and used, and the old files stay where they are. Passwords stay in the Keychain of this Mac.")
        case .security:
            if let problem = model.passcodeProblem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .uiID("settings.passcodeProblem", text: problem)
            }
            note("With a passcode TableGlass is locked when it starts, and after it was in the background, or the screen was off, for the chosen time. While locked its windows are hidden; queries that run go on."
                + (lock.finger.isAvailable ? "" : " Touch ID is not available on this Mac."))
            note("The safe mode of a connection that exists is changed in its connection form or from the shield in its toolbar. "
                + "The warning is shown before the statement is sent, in every safe mode.")
        case .about:
            note("TableGlass is a database client for PostgreSQL, MySQL, MariaDB, SQLite, Redis, Valkey and MongoDB. "
                + "It is inspired by TablePlus and is not affiliated with it. MIT licence.")
            Button("Check for Updates...") { NSApp.sendAction(#selector(AppCommands.checkForUpdates(_:)), to: nil, from: nil) }.uiID("settings.checkNow")
            HStack(spacing: 16) {
                Link("Website", destination: URL(string: "https://github.com/enf-alan/table-glass")!).uiID("settings.website")
                Link("Report an issue", destination: URL(string: "https://github.com/enf-alan/table-glass/issues")!).uiID("settings.issues")
                Link("Changelogs", destination: URL(string: "https://github.com/enf-alan/table-glass/releases")!).uiID("settings.changelogs")
            }
        }
    }

    /// "This Mac" and the folders of shared connections.
    @ViewBuilder private var sources: some View {
        if let store = model.connections?.store {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "laptopcomputer").frame(width: 20)
                    Text("This Mac")
                }
                ForEach(store.sources) { source in
                    HStack(spacing: 8) {
                        Image(systemName: "externaldrive.connected.to.line.below").frame(width: 20)
                        TextField("Name", text: Binding(get: { source.name }, set: { store.renameSource(source.id, to: $0) }))
                            .textFieldStyle(.roundedBorder).frame(width: 130)
                            .uiID("settings.source.\(source.name)", text: source.name)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(NSString(string: source.folder.path).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle).help(source.folder.path)
                            switch source.state {
                            case .ready: EmptyView()
                            case .readOnly: Text("Read only").font(.caption).foregroundStyle(.secondary)
                            case .unavailable(let reason): Text(reason).font(.caption).foregroundStyle(.red).lineLimit(2)
                            }
                        }
                        .frame(width: 170, alignment: .leading)
                        Button { model.removing = source } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless).help("Remove").accessibilityLabel("Remove \(source.name)")
                            .uiID("settings.source.\(source.name).remove")
                    }
                }
                HStack(spacing: 8) {
                    Button { addSource() } label: { Image(systemName: "plus") }
                        .help("Add a folder of shared connections").accessibilityLabel("Add a folder of shared connections")
                        .uiID("settings.addSource")
                    if let problem = model.sourceProblem {
                        Text(problem).font(.caption).foregroundStyle(.red).uiID("settings.sourceProblem", text: problem)
                    }
                }
            }
        }
    }

    private func addSource() {
        Task {
            guard let store = model.connections?.store, let folder = await Self.pickFolder(prompt: "Add") else { return }
            do {
                try store.addSource(folder)
                model.sourceProblem = nil
            } catch {
                model.sourceProblem = error.localizedDescription
            }
        }
    }

    private func folder(_ kind: DataFolders.Kind) -> some View {
        // Read again after each choice.
        let path = model.folderChanges >= 0 ? NSString(string: DataFolders().folder(kind).path).abbreviatingWithTildeInPath : ""
        return HStack(spacing: 8) {
            Text(path).lineLimit(1).truncationMode(.middle).frame(width: model.isSearching ? 150 : 300, alignment: .leading).help(path)
                .uiID("settings.folder.\(kind.rawValue)", text: path)
            Button("Choose...") {
                Task { if let url = await Self.pickFolder() { model.choose(url, for: kind) } }
            }
            .uiID("settings.folder.\(kind.rawValue).choose")
        }
    }

    static func pickFolder(prompt: String = "Choose") async -> URL? {
        #if DEBUG
        if let url = DebugDriver.panelURL() { return url }
        #endif
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = prompt
        return await panel.begin() == .OK ? panel.url : nil
    }

    /// These are set where their effect shows.
    private func themesButton(_ tab: ThemeSettingsModel.Tab) -> some View {
        Button("Show \(tab.rawValue)") {
            model.search = ""
            model.pane = .themes
            model.themes.tab = tab
        }
        .uiID("settings.show.\(tab.rawValue)")
    }

    private func choice<T: RawRepresentable & CaseIterable & Hashable>(_ value: Binding<T>, id: String) -> some View
    where T.RawValue == String, T.AllCases: RandomAccessCollection {
        Picker("", selection: value) {
            ForEach(T.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
        .labelsHidden()
        .frame(width: 240, alignment: .leading)
        .uiID(id, text: value.wrappedValue.rawValue)
    }

    /// A whole number, 0 or more; anything else keeps the old one.
    private func number(_ value: Binding<Int>, id: String) -> some View {
        TextField("", text: Binding(
            get: { String(value.wrappedValue) },
            set: { typed in
                let digits = typed.filter(\.isNumber)
                if let number = Int(digits.isEmpty ? "0" : digits), number <= 1_000_000_000 { value.wrappedValue = number }
            }
        ))
        .textFieldStyle(.roundedBorder)
        .multilineTextAlignment(.trailing)
        .frame(width: 130)
        .uiID(id, text: String(value.wrappedValue))
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func toggle(_ value: Binding<Bool>, id: String) -> some View {
        Toggle("", isOn: value)
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
            .uiID(id, text: value.wrappedValue ? "on" : "off")
    }

    private func stylePicker(_ selection: Binding<AppStyle>, dark: Bool) -> some View {
        Picker("", selection: Binding(
            get: { selection.wrappedValue.id },
            set: { id in
                if let style = appearance.themes.style(id) {
                    selection.wrappedValue = style
                }
            }
        )) {
            ThemeChoices(themes: appearance.themes, dark: dark)
        }
        .labelsHidden()
        .frame(width: 200, alignment: .leading)
    }

    private func slider(value: Binding<Double>, range: ClosedRange<Double>, text: String, id: String) -> some View {
        HStack(spacing: 10) {
            Slider(value: value, in: range)
                .frame(width: 220)
                .uiID(id)
            Text(text)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 44, alignment: .trailing)
                .uiID("\(id).value")
        }
    }
}
