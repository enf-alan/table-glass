import SwiftUI

/// Preferences > Fonts & Themes: the themes, and the fonts and colours of each part of the app.
struct ThemesPane: View {
    @Bindable var model: ThemeSettingsModel
    @Bindable var appearance: AppearanceStore
    @Bindable var themes: ThemeStore
    @Bindable var fonts = FontSettings.shared
    @Bindable var editor = EditorSettings.shared
    @Environment(\.colorScheme) private var colorScheme

    /// The theme the tabs with colours show.
    private var edited: AppStyle {
        themes.style(model.editedID) ?? appearance.style(for: nil, dark: colorScheme == .dark)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Picker("", selection: $model.tab) {
                ForEach(ThemeSettingsModel.Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .uiID("themes.tab", text: model.tab.rawValue)
            if model.tab == .themes { themesTab } else { colorsTab }
            HStack {
                if let note = model.note {
                    Text(note).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        .uiID("themes.note", text: note)
                }
                Spacer()
                Button("Restore Defaults") { model.question = .restoreDefaults }
                    .uiID("themes.restore")
            }
        }
        .task { await model.checkForUpdates() }
        .sheet(isPresented: Binding(get: { model.git != nil }, set: { if !$0 { model.cancelGit() } })) { gitSheet }
        .sheet(isPresented: Binding(get: { model.info != nil }, set: { if !$0 { model.info = nil } })) { infoSheet }
        .alert(questionTitle, isPresented: Binding(get: { model.question != nil }, set: { if !$0 { model.question = nil } })) {
            Button("Cancel", role: .cancel) { model.question = nil }
            Button(model.question == .restoreDefaults ? "Restore" : "Delete", role: .destructive) { model.confirm(fonts: fonts, appearance: appearance) }
        } message: { Text(questionText) }
        .alert("Themes", isPresented: Binding(get: { themes.problem != nil }, set: { if !$0 { themes.problem = nil } })) {
            Button("OK", role: .cancel) { themes.problem = nil }
        } message: { Text(themes.problem ?? "") }
    }

    private var questionTitle: String {
        switch model.question {
        case .deleteTheme(_, let name, _): "Delete the theme \"\(name)\"?"
        case .deleteRepository(let id, _): "Delete the repository \"\(id)\" with all its themes?"
        case .restoreDefaults, nil: "Restore the defaults?"
        }
    }

    private var questionText: String {
        switch model.question {
        case .deleteTheme(_, _, let facts), .deleteRepository(_, let facts): facts
        case .restoreDefaults, nil:
            "The colors of the system, built-in and Git themes, the default themes, and all fonts and spacing go back to how they came. Custom themes keep their colors."
        }
    }

    // MARK: Themes

    private var themesTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 8) {
                GridRow {
                    Text("Appearance")
                    Picker("", selection: $appearance.mode) {
                        ForEach(AppearanceMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .labelsHidden().frame(width: 200, alignment: .leading)
                    .help("Auto follows macOS")
                    .uiID("settings.appearanceMode", text: appearance.mode.rawValue)
                }
                GridRow {
                    Text("Light theme")
                    themePicker($appearance.lightStyle, dark: false).uiID("settings.lightStyle", text: appearance.lightStyle.name)
                }
                GridRow {
                    Text("Dark theme")
                    themePicker($appearance.darkStyle, dark: true).uiID("settings.darkStyle", text: appearance.darkStyle.name)
                }
                GridRow {
                    Text("Opacity")
                    percent(value: Binding(
                        get: { appearance.appearance.opacity * 100 },
                        set: { appearance.appearance = WindowAppearance(opacity: $0 / 100, blur: appearance.appearance.blur) }
                    ), range: WindowAppearance.opacityRange.lowerBound * 100...WindowAppearance.opacityRange.upperBound * 100, unit: "%", id: "settings.opacity")
                }
                GridRow {
                    Text("Blur")
                    percent(value: Binding(
                        get: { appearance.appearance.blur },
                        set: { appearance.appearance = WindowAppearance(opacity: appearance.appearance.opacity, blur: $0) }
                    ), range: WindowAppearance.blurRange, unit: "", id: "settings.blur")
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    // One's own first: they are looked for more often than the ones that are always there.
                    if !themes.custom.isEmpty { section("Custom", themes.custom) }
                    ForEach(themes.repositories) { repository in
                        repositoryHeader(repository)
                        ForEach(repository.styles) { row($0) }
                    }
                    section("System", AppStyle.system)
                    section("Built-in", AppStyle.all)
                }
                .padding(8)
            }
            .scrollIndicators(.visible)
            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
            HStack {
                Menu("Add theme…") {
                    Button("Git…") { model.showGit() }
                    Button("File or folder…") { model.importFiles() }
                }
                .fixedSize()
                .uiID("themes.add")
                Text("A connection can have its own themes: set them in its form.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func themePicker(_ chosen: Binding<AppStyle>, dark: Bool) -> some View {
        Picker("", selection: Binding(get: { chosen.wrappedValue.id }, set: { if let style = themes.style($0) { chosen.wrappedValue = style } })) {
            ThemeChoices(themes: themes, dark: dark)
        }
        .labelsHidden().frame(width: 200, alignment: .leading)
    }

    private func percent(value: Binding<Double>, range: ClosedRange<Double>, unit: String, id: String) -> some View {
        HStack(spacing: 10) {
            Slider(value: value, in: range).frame(width: 200).uiID(id)
            Text("\(Int(value.wrappedValue.rounded()))\(unit)").monospacedDigit().foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func section(_ title: String, _ styles: [AppStyle]) -> some View {
        Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 6).padding(.leading, 6)
        ForEach(styles) { row($0) }
    }

    private func row(_ given: AppStyle) -> some View {
        let style = themes.style(given.id) ?? given
        let inUse = style.id == appearance.lightStyle.id || style.id == appearance.darkStyle.id
        return HStack(spacing: 8) {
            HStack(spacing: 0) {
                ForEach([ThemeColor.windowBackground, .mainText, .accent, .keyword, .singleQuoted, .number], id: \.self) { key in
                    Rectangle().fill(style[key]).frame(width: 12, height: 14)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 3))
            .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(.primary.opacity(0.2)))
            Text(style.name).lineLimit(1)
            Text(style.isDark ? "Dark" : "Light").font(.caption).foregroundStyle(.secondary)
            Spacer()
            if inUse { Image(systemName: "checkmark").foregroundStyle(.secondary).accessibilityLabel("In use") }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onTapGesture { use(style) }
        .contextMenu {
            Button("Use this theme") { use(style) }
            Button("Edit colors") {
                model.editedID = style.id
                model.tab = .editor
            }
            Divider()
            Button("Duplicate") { model.duplicate(style.id) }
            Button("Export this theme") { model.export(style) }
            Button("Export all themes") { model.exportAll() }
            Button("Import themes…") { model.importFiles() }
            if themes.isCustom(style.id) {
                Divider()
                Button("Delete", role: .destructive) { model.askDelete(style) }
            }
        }
        .help("Click to use this theme. Right-click for more.")
        .uiID("theme.\(style.name)", text: inUse ? "in use" : "")
    }

    private func use(_ style: AppStyle) {
        if style.isDark { appearance.darkStyle = style } else { appearance.lightStyle = style }
        appearance.show(style)
    }

    private func repositoryHeader(_ repository: ThemeRepository) -> some View {
        let state = model.states[repository.id]
        let words: String = switch state {
        case .checking: "Checking for an update…"
        case .updating: "Updating…"
        case .outdated: "Update available"
        case .current: "Up to date"
        case .failed(let problem): problem
        case nil: ""
        }
        return HStack(spacing: 6) {
            Image(systemName: "arrow.triangle.branch").font(.caption)
            Text(repository.name).font(.caption.weight(.semibold)).lineLimit(1)
            Text(words).font(.caption).lineLimit(2).help(words)
                .foregroundStyle(state == .outdated ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                .uiID("repository.\(repository.name).state", text: words)
            Spacer()
            if state == .checking || state == .updating { ProgressView().controlSize(.mini) }
            icon("arrow.clockwise", "Update", "repository.\(repository.name).update") { Task { await model.update(repository) } }
                .disabled(state == .updating)
            icon("info.circle", "Information", "repository.\(repository.name).info") { model.showInfo(repository) }
            icon("trash", "Delete", "repository.\(repository.name).delete") { model.askDelete(repository) }
                .disabled(state == .updating)
        }
        .foregroundStyle(.secondary)
        .padding(.top, 8)
        .padding(.horizontal, 6)
    }

    private func icon(_ symbol: String, _ label: String, _ id: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).frame(width: 18, height: 18).contentShape(Rectangle()) }
            .buttonStyle(.plain).help(label).accessibilityLabel(label).uiID(id)
    }

    // MARK: Git

    private func pullFields(_ source: Binding<ThemeRepository.Source>, kinds: [ThemePull], id: String) -> some View {
        Group {
            GridRow {
                Text("Pull from")
                Picker("", selection: source.pull) {
                    ForEach(kinds, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden().frame(width: 200, alignment: .leading).uiID("\(id).pull", text: source.wrappedValue.pull.rawValue)
            }
            if source.wrappedValue.pull != .standard {
                GridRow {
                    Text(source.wrappedValue.pull == .revision ? "Revision" : source.wrappedValue.pull.rawValue)
                    TextField("", text: source.ref, prompt: Text(source.wrappedValue.pull == .branch ? "main" : source.wrappedValue.pull == .tag ? "v1.0" : "Commit, like 1a2b3c4"))
                        .textFieldStyle(.roundedBorder).uiID("\(id).ref")
                }
            }
        }
    }

    private var gitSheet: some View {
        let form = model.git ?? ThemeSettingsModel.GitForm()
        return VStack(alignment: .leading, spacing: 14) {
            Text("Import themes from Git").font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    Text("Git repository")
                    TextField("", text: Binding(get: { form.source.url }, set: { model.git?.source.url = $0 }), prompt: Text("https://github.com/name/themes"))
                        .textFieldStyle(.roundedBorder).uiID("git.url")
                }
                pullFields(Binding(get: { form.source }, set: { model.git?.source = $0 }), kinds: [.standard, .branch, .tag], id: "git")
            }
            .disabled(form.isWorking)
            if form.isWorking {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Cloning the repository…").foregroundStyle(.secondary)
                }
                .uiID("git.progress")
            }
            if let problem = form.problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).font(.callout)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    .uiID("git.problem", text: problem)
            }
            HStack {
                Spacer()
                Button("Cancel") { model.cancelGit() }.keyboardShortcut(.cancelAction).uiID("git.cancel")
                Button("Install") { model.install() }.keyboardShortcut(.defaultAction)
                    .disabled(form.isWorking || form.source.url.trimmingCharacters(in: .whitespaces).isEmpty)
                    .uiID("git.install")
            }
        }
        .padding(20)
        .frame(width: 480)
    }

    private var infoSheet: some View {
        let source = model.info ?? ThemeRepository.Source(url: "")
        let repository = themes.repositories.first { $0.id == model.infoID }
        return VStack(alignment: .leading, spacing: 14) {
            Text(repository?.name ?? "").font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    Text("Repository")
                    HStack {
                        Text(source.url).lineLimit(1).truncationMode(.middle).textSelection(.enabled).uiID("info.repository", text: source.url)
                        if let page = repository?.page { Button("Visit") { NSWorkspace.shared.open(page) }.uiID("info.visit") }
                    }
                }
                GridRow {
                    Text("Author")
                    Text(source.author ?? "Not named").uiID("info.author", text: source.author ?? "")
                }
                pullFields(Binding(get: { source }, set: { model.info = $0 }), kinds: ThemePull.allCases, id: "info")
            }
            HStack {
                Spacer()
                Button("Cancel") { model.info = nil }.keyboardShortcut(.cancelAction).uiID("info.cancel")
                Button("Apply & Update") { Task { await model.applyInfo() } }.keyboardShortcut(.defaultAction).uiID("info.apply")
            }
        }
        .padding(20)
        .frame(width: 480)
    }

    // MARK: Fonts and colours

    private var colorsTab: some View {
        let style = edited
        return VStack(alignment: .leading, spacing: 10) {
            fontRows
            if model.tab == .editor { preview(style) }
            HStack {
                Text("Colors of")
                Picker("", selection: Binding(get: { style.id }, set: { model.editedID = $0 })) {
                    Section("Light") { ForEach(themes.all.filter { !$0.isDark }) { Text($0.name).tag($0.id) } }
                    Section("Dark") { ForEach(themes.all.filter(\.isDark)) { Text($0.name).tag($0.id) } }
                }
                .labelsHidden().frame(width: 200)
                .uiID("themes.edited", text: style.name)
                if themes.isCustom(style.id) {
                    CommitText(text: style.name, id: "themes.name") { themes.rename(style.id, to: $0) }
                }
            }
            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(model.tab.group.map(ThemeColor.all(in:)) ?? [], id: \.self) { colorRow($0, style) }
                }
                .padding(8)
            }
            .scrollIndicators(.visible)
            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
        }
    }

    private func colorRow(_ key: ThemeColor, _ style: AppStyle) -> some View {
        HStack(spacing: 8) {
            Text(key.label).frame(maxWidth: .infinity, alignment: .leading)
                .help(key == .evenRow ? "Shown with \"Alternating row background colors\" on, in Table" : key.label)
            ColorPicker("", selection: Binding(
                get: { style[key] },
                set: { themes.set(key, to: HexColor(NSColor($0)), in: style.id); model.drafts[key] = nil }
            ), supportsOpacity: key != .windowBackground)
            .labelsHidden()
            .accessibilityLabel(key.label)
            TextField("", text: Binding(get: { model.text(of: key, in: style) }, set: { model.type($0, for: key, in: style.id) }))
                .textFieldStyle(.roundedBorder)
                .font(.callout.monospaced())
                .foregroundStyle(model.isWrong(key) ? Color.red : .primary)
                .frame(width: 100)
                .onSubmit { model.endTyping(key) }
                .help("Six hex digits, or eight with the opacity last")
                .uiID("color.\(key.rawValue)", text: model.text(of: key, in: style))
            Button("Reset") {
                model.drafts[key] = nil
                themes.set(key, to: nil, in: style.id)
            }
            .controlSize(.small)
            .disabled(!themes.isChanged(key, in: style.id))
            .uiID("color.\(key.rawValue).reset")
        }
    }

    @ViewBuilder private var fontRows: some View {
        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 8) {
            switch model.tab {
            case .editor:
                GridRow { Text("Font"); fontPicker($fonts.editorFont, standard: "System monospaced", id: "fonts.editor"); size($editor.fontSize, id: "fonts.editor.size") }
                GridRow { Text("Line height"); stepper($fonts.editorLineHeight, FontSettings.lineHeights, step: 0.1, id: "fonts.editor.lineHeight") }
            case .table:
                GridRow { Text("Font"); fontPicker($fonts.tableFont, standard: "System", id: "fonts.table"); stepper($fonts.tableSize, FontSettings.sizes, step: 1, id: "fonts.table.size") }
                GridRow { Text("Padding"); stepper($fonts.tablePadding, FontSettings.paddings, step: 1, id: "fonts.table.padding") }
            case .application:
                GridRow { Text("Left Sidebar").font(.callout.weight(.semibold)) }
                GridRow { Text("Font"); fontPicker($fonts.sidebarFont, standard: "System", id: "fonts.sidebar"); stepper($fonts.sidebarSize, FontSettings.sizes, step: 1, id: "fonts.sidebar.size") }
                GridRow { Text("Padding"); stepper($fonts.sidebarPadding, FontSettings.paddings, step: 1, id: "fonts.sidebar.padding") }
            case .themes: EmptyView()
            }
        }
    }

    private func fontPicker(_ family: Binding<String>, standard: String, id: String) -> some View {
        Picker("", selection: family) {
            Text(standard).tag("")
            Divider()
            ForEach(FontSettings.families, id: \.self) { Text($0).tag($0) }
        }
        .labelsHidden().frame(width: 220, alignment: .leading)
        .uiID(id, text: family.wrappedValue.isEmpty ? standard : family.wrappedValue)
    }

    private func size(_ value: Binding<Double>, id: String) -> some View {
        Picker("", selection: value) { ForEach(EditorSettings.fontSizes, id: \.self) { Text("\(Int($0))").tag($0) } }
            .labelsHidden().frame(width: 70).uiID(id, text: "\(Int(value.wrappedValue))")
    }

    private func stepper(_ value: Binding<Double>, _ range: ClosedRange<Double>, step: Double, id: String) -> some View {
        let text = step < 1 ? String(format: "%.1f", value.wrappedValue) : "\(Int(value.wrappedValue))"
        // Rounded, so that ten steps of 0.1 are exactly 1.
        return Stepper(text, value: Binding(get: { value.wrappedValue }, set: { value.wrappedValue = ($0 / step).rounded() * step }), in: range, step: step)
            .monospacedDigit().fixedSize().uiID(id, text: text)
    }

    static let sample = """
    -- Orders of this week
    SELECT o.id, "status", count(*) AS items
    FROM orders o
    WHERE o.total > 99.5 AND note = 'gift';
    SELEC 1;
    """

    private func preview(_ style: AppStyle) -> some View {
        SQLTextView(
            text: .constant(Self.sample), selection: .constant(NSRange(location: 0, length: 0)), style: style, backslashEscapes: false,
            fontSize: editor.fontSize, fonts: .chosen, failure: (Self.sample as NSString).range(of: "SELEC 1;"), wrapLines: false,
            identifier: "themes.preview", readOnly: true, showsGutter: true, showsInvisibles: editor.showsInvisibles,
            currentStatement: { text, _ in
                let whole = text as NSString
                let start = whole.range(of: "SELECT").location
                return NSRange(location: start, length: whole.range(of: "'gift';").upperBound - start)
            }
        )
        .frame(height: 120)
        .background(style.background.color, in: RoundedRectangle(cornerRadius: 8))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.primary.opacity(0.15)))
    }
}

/// A field whose text counts when Return is pressed or the field is left.
private struct CommitText: NSViewRepresentable {
    let text: String
    let id: String
    let commit: (String) -> Void

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var commit: (String) -> Void = { _ in }
        func controlTextDidEndEditing(_ notification: Notification) {
            if let field = notification.object as? NSTextField { commit(field.stringValue) }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField(string: text)
        field.delegate = context.coordinator
        field.setAccessibilityIdentifier(id)
        field.toolTip = "The name of this theme"
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.commit = commit
        if field.currentEditor() == nil, field.stringValue != text { field.stringValue = text }
    }
}
