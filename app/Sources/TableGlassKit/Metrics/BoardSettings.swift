import SwiftUI

/// The settings of the chosen object, on the right.
struct BoardSettings: View {
    @Bindable var model: MetricsBoardModel
    let style: AppStyle

    var body: some View {
        if let object = model.draft {
            let draft = Binding(get: { model.draft ?? object }, set: { model.draft = $0 })
            VStack(spacing: 0) {
                HStack {
                    Label(object.kind.title, systemImage: object.kind.symbol).font(.headline).uiID("settings.kind", text: object.kind.title)
                    Spacer()
                    Button { model.cancelDraft() } label: { Image(systemName: "xmark") }
                        .buttonStyle(.borderless).help("Close without keeping changes").accessibilityLabel("Close").uiID("settings.close")
                }
                .padding(.horizontal, 14)
                .frame(height: 44)
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        form(draft)
                        arrows(object)
                    }
                    .padding(.horizontal, 14).padding(.bottom, 14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                ThemeSeparator(style: style)
                HStack {
                    Button("Delete...") { model.deleting = object.id }.uiID("settings.delete")
                    Spacer()
                    Button("Cancel") { model.cancelDraft() }.uiID("settings.cancel")
                    Button("OK") { model.keepDraft() }.keyboardShortcut(.return, modifiers: .command).buttonStyle(.borderedProminent)
                        .help("Keep these settings (⌘↩)").disabled(!model.draftIsChanged).uiID("settings.ok")
                }
                .padding(12)
            }
            .controlSize(.small)
            .id(object.id)
        }
    }

    @ViewBuilder private func form(_ draft: Binding<BoardObject>) -> some View {
        let object = draft.wrappedValue
        field("Label") { TextField("", text: draft.label, prompt: Text(object.kind.title)).textFieldStyle(.roundedBorder).uiID("settings.label") }
        if object.kind.holdsValue {
            field("Name", "Queries write $\(object.variable.isEmpty ? "name" : object.variable) where its value goes.") {
                TextField("", text: Binding(get: { object.variable }, set: { draft.wrappedValue.variable = Self.name($0) }))
                    .textFieldStyle(.roundedBorder).uiID("settings.variable")
            }
            field("Sends its value") {
                Picker("", selection: draft.submit) { ForEach(BoardObject.Submit.choices(object.kind), id: \.self) { Text($0.rawValue).tag($0) } }
                    .labelsHidden().uiID("settings.submit", text: object.submit.rawValue)
            }
            field("Starts with") { TextField("", text: draft.value).textFieldStyle(.roundedBorder).uiID("settings.value") }
        }
        if object.kind == .dropdown {
            field("Values") {
                Picker("", selection: draft.readsChoices) {
                    Text("Fixed").tag(false)
                    Text("From a query").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().uiID("settings.readsChoices", text: object.readsChoices ? "query" : "fixed")
            }
            if !object.readsChoices {
                field("One value on each line") { editor(draft.choices, sql: false, "settings.choices").frame(height: 110) }
            }
        }
        if object.hasQuery {
            field("Query", object.kind == .dropdown ? "The first column gives the values." : nil) { editor(draft.query, sql: true, "settings.query").frame(height: 170) }
        }
        if object.kind.showsRows {
            field("Refresh rate") {
                Picker("", selection: draft.refresh) { ForEach(BoardObject.Refresh.all, id: \.self) { Text($0.title).tag($0) } }
                    .labelsHidden().uiID("settings.refresh", text: object.refresh.title)
            }
        }
        if object.kind == .score || object.kind.chart != nil { columns(draft) }
        if object.kind == .exporter {
            field("Format") {
                Picker("", selection: draft.format) { ForEach(BoardObject.ExportFormatName.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                    .pickerStyle(.segmented).labelsHidden().uiID("settings.format", text: object.format.rawValue)
            }
            if object.format == .sql {
                field("Table to insert into") { TextField("", text: draft.table).textFieldStyle(.roundedBorder).uiID("settings.table") }
            }
        }
        if object.kind == .importer {
            field("Format") {
                Picker("", selection: draft.importKind) { ForEach(BoardObject.ImportName.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                    .pickerStyle(.segmented).labelsHidden().uiID("settings.importKind", text: object.importKind.rawValue)
            }
            if object.importKind != .sql {
                field("Table", "Leave it empty to choose the table for each file.") { TextField("", text: draft.table).textFieldStyle(.roundedBorder).uiID("settings.table") }
            }
        }
        if object.kind == .connection { connection(draft) }
    }

    /// Letters, digits and underscores: what can follow the $ in a query.
    static func name(_ text: String) -> String {
        let kept = text.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }
        return String(kept.drop(while: \.isNumber))
    }

    @ViewBuilder private func columns(_ draft: Binding<BoardObject>) -> some View {
        let object = draft.wrappedValue
        if let table = model.state(object.id).table {
            let names = table.columns
            if object.kind == .score {
                field("Score") { column(draft.score, names, "First column", "settings.score") }
                field("Detail") { column(draft.detail, names, "Second column", "settings.detail") }
            } else if let kind = object.kind.chart {
                let spec = MetricsBoardModel.spec(object, kind, table)
                let numbers = names.indices.filter { table.kind(of: $0) == .number }.map { names[$0] }
                field(kind == .pie ? "Slices" : "X axis") { column(draft.chart.x, names, "Automatic (\(spec.x))", "settings.x") }
                if kind == .pie {
                    field("Size") {
                        column(Binding(get: { object.chart.ys.first ?? "" }, set: { draft.wrappedValue.chart.ys = $0.isEmpty ? [] : [$0] }), numbers, "Automatic (\(spec.ys.first ?? "none"))", "settings.y")
                    }
                } else {
                    field("Y axis", numbers.isEmpty ? "The result has no column with numbers." : nil) {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(numbers, id: \.self) { name in
                                Toggle(name, isOn: Binding(get: { spec.ys.contains(name) }, set: { on in
                                    var ys = spec.ys
                                    if on { ys.append(name) } else { ys.removeAll { $0 == name } }
                                    draft.wrappedValue.chart.ys = ys
                                }))
                                .disabled(spec.ys == [name] || (!spec.ys.contains(name) && spec.ys.count >= ChartSpec.mostSeries))
                                .uiID("settings.y.\(name)", text: spec.ys.contains(name) ? "on" : "off")
                            }
                        }
                    }
                }
                DisclosureGroup("Style") {
                    ChartStyleForm(
                        spec: Binding(get: { spec }, set: { new in
                            // Only what the form holds; the columns stay as they are.
                            var kept = new
                            kept.x = object.chart.x
                            kept.ys = object.chart.ys
                            draft.wrappedValue.chart = kept
                        }),
                        series: spec.ys, style: style,
                        minimum: Binding(
                            get: { object.chart.minimum.map(ChartTable.text) ?? "" },
                            set: { text in if text.isEmpty { draft.wrappedValue.chart.minimum = nil } else if let number = Double(text) { draft.wrappedValue.chart.minimum = number } }
                        )
                    )
                    .padding(.top, 8)
                }
            }
        } else {
            Button("Read the columns") { Task { await model.readColumns() } }
                .disabled(object.query.isEmpty)
                .help("Keeps these settings and runs the query, so its columns can be chosen")
                .uiID("settings.readColumns")
        }
    }

    private func column(_ choice: Binding<String>, _ names: [String], _ standard: String, _ id: String) -> some View {
        Picker("", selection: choice) {
            Text(standard).tag("")
            ForEach(names, id: \.self) { Text($0).tag($0) }
            if !choice.wrappedValue.isEmpty, !names.contains(choice.wrappedValue) { Text("\(choice.wrappedValue) (not in the result)").tag(choice.wrappedValue) }
        }
        .labelsHidden()
        .uiID(id, text: choice.wrappedValue)
    }

    @ViewBuilder private func connection(_ draft: Binding<BoardObject>) -> some View {
        let all = model.environment.connections()
        let object = draft.wrappedValue
        field("Connection", "Objects this one points to run on that connection, with its Safe Mode.") {
            Picker("", selection: Binding(get: { object.connectionID }, set: { id in
                draft.wrappedValue.connectionID = id
                draft.wrappedValue.connectionName = all.first { $0.id == id }?.title ?? ""
            })) {
                Text("Choose...").tag(UUID?.none)
                ForEach(all) { Text($0.title).tag(Optional($0.id)) }
                if let id = object.connectionID, !all.contains(where: { $0.id == id }) { Text("\(object.connectionName) (not on this Mac)").tag(Optional(id)) }
            }
            .labelsHidden().uiID("settings.connection", text: object.connectionName)
        }
        field("Database", "Leave it empty for the connection's own.") { TextField("", text: draft.database).textFieldStyle(.roundedBorder).uiID("settings.database") }
    }

    /// The arrows of the object, and a menu that adds one without dragging.
    @ViewBuilder private func arrows(_ object: BoardObject) -> some View {
        if let board = model.board {
            let links = board.links.filter { $0.from == object.id || $0.to == object.id }
            let targets = board.objects.filter { board.canLink(object.id, $0.id) }
            if !links.isEmpty || object.kind.sends {
                field("Connections") {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(links, id: \.self) { link in
                            let leaves = link.from == object.id
                            let other = board[leaves ? link.to : link.from]?.title ?? ""
                            HStack(spacing: 5) {
                                Image(systemName: leaves ? "arrow.right" : "arrow.left").font(.caption).foregroundStyle(style.secondary)
                                Text(other).lineLimit(1)
                                Spacer(minLength: 0)
                                Button { model.unlink(link) } label: { Image(systemName: "xmark") }
                                    .buttonStyle(.borderless).help("Remove the connection \(leaves ? "to" : "from") \(other)").accessibilityLabel("Remove").uiID("settings.unlink.\(other)")
                            }
                        }
                        if object.kind.sends {
                            Menu("Connect to") { ForEach(targets) { target in Button(target.title) { model.link(object.id, target.id) } } }
                                .fixedSize().disabled(targets.isEmpty).uiID("settings.connect")
                        }
                    }
                }
            }
        }
    }

    private func field(_ title: String, _ help: String? = nil, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.callout).foregroundStyle(style.secondary)
            content()
            if let help { Text(help).font(.caption).foregroundStyle(style.secondary).fixedSize(horizontal: false, vertical: true) }
        }
    }

    private func editor(_ text: Binding<String>, sql: Bool, _ id: String) -> some View {
        BoardEditor(
            text: text, isSQL: sql, id: id, style: style, catalog: { model.origin?.completionCatalog ?? CompletionCatalog() },
            selection: Binding(get: { model.selections[id] ?? NSRange() }, set: { model.selections[id] = $0 })
        )
            .background(style[.controlBackground])
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(style.foreground.color.opacity(0.2), lineWidth: 1))
    }
}

/// The query editor of the settings.
private struct BoardEditor: View {
    @Binding var text: String
    let isSQL: Bool
    let id: String
    let style: AppStyle
    let catalog: () -> CompletionCatalog
    @Binding var selection: NSRange

    var body: some View {
        SQLTextView(
            text: $text, selection: $selection, style: style, backslashEscapes: false, sql: isSQL,
            fontSize: 12, fonts: .chosen, catalog: catalog,
            completion: isSQL ? EditorSettings.shared.completionOptions : CompletionOptions(tables: false, functions: false, keywords: false), identifier: id
        )
    }
}
