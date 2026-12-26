import SwiftUI

/// The welcome window: the app's name and buttons on the left, the saved
/// connections on the right.
struct WelcomeView: View {
    // Model objects, not `@State`: SwiftUI's `@State` needs a compiler plugin that
    // only Xcode ships, and this project also builds with the Command Line Tools.
    @Bindable var model: WelcomeModel
    let info: CoreInfoModel
    let appearance: AppearanceStore
    @Environment(\.colorScheme) private var colorScheme

    private var style: AppStyle {
        appearance.style(for: nil, dark: colorScheme == .dark)
    }

    var body: some View {
        HStack(spacing: 0) {
            identity
                .frame(width: 270)
                .frame(maxHeight: .infinity)

            VStack(spacing: 0) {
                if let tasks = model.tasks, let settings = model.settings, tasks.isShown {
                    TaskListView(model: tasks, settings: settings, style: style)
                } else {
                    listHeader
                    content
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .padding([.vertical, .trailing], 14)
        }
        .frame(minWidth: 780, minHeight: 480)
        .ignoresSafeArea()
        .foregroundStyle(style.foreground.color)
        .tint(style.accent.color)
        .task { await info.load() }
        .sheet(item: Binding(
            // The connection form is a window of its own, not a sheet.
            get: { if case .form = model.sheet { nil } else { model.sheet } },
            set: { model.sheet = $0 }
        )) { sheet in
            sheetView(sheet)
                .tint(style.accent.color)
        }
        .alert(
            model.alert?.title ?? "",
            isPresented: Binding(get: { model.alert != nil }, set: { if !$0 { model.alert = nil } }),
            presenting: model.alert
        ) { alert in
            if let label = alert.confirmLabel {
                Button(label, role: alert.isDestructive ? .destructive : nil) { alert.confirm() }
                Button("Cancel", role: .cancel) {}
            } else {
                Button("OK", role: .cancel) {}
            }
        } message: { alert in
            Text(alert.message)
        }
    }

    @ViewBuilder
    private func sheetView(_ sheet: WelcomeModel.Sheet) -> some View {
        switch sheet {
        case .driverChooser(let chooser):
            DriverChooserView(model: chooser, style: style) { model.sheet = nil }
        case .form:
            EmptyView()
        case .group(let editor):
            GroupEditorView(model: editor) { model.sheet = nil }
        case .importURL(let importer):
            ImportURLView(model: importer) { model.sheet = nil }
        case .export(let exporter):
            ExportView(model: exporter) { model.sheet = nil }
        case .importFile(let importer):
            ImportFileView(model: importer) { model.sheet = nil }
        }
    }

    // MARK: Left side

    private var identity: some View {
        VStack(spacing: 10) {
            if let tasks = model.tasks {
                Button { tasks.isShown.toggle() } label: {
                    Image(systemName: tasks.isShown ? "powerplug" : "clock")
                        .frame(width: 20, height: 16)
                        .foregroundStyle(style.foreground.color)
                        .overlay(alignment: .topTrailing) {
                            if tasks.center.hasNews { Circle().fill(.red).frame(width: 8, height: 8).accessibilityLabel("A task failed") }
                        }
                }
                .buttonStyle(.glass)
                .tint(nil)
                .help(tasks.isShown ? "Connections" : "Scheduled tasks")
                .accessibilityLabel(tasks.isShown ? "Connections" : "Scheduled tasks")
                .uiID("welcome.tasks", text: (tasks.isShown ? "shown" : "hidden") + (tasks.center.hasNews ? " news" : ""))
                .frame(maxWidth: .infinity, alignment: .leading)
                // Beside the window's own buttons.
                .padding(.leading, 84)
                .padding(.top, 4)
            }
            Spacer()
            // The app's own icon; a build without one (a bare `swift run`) shows a symbol in its place.
            if Bundle.main.url(forResource: "AppIcon", withExtension: "icns") != nil {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 128, height: 128)
                    .accessibilityLabel("TableGlass icon")
            } else {
                Image(systemName: "tablecells")
                    .font(.system(size: 64, weight: .light))
                    .foregroundStyle(style.accent.color)
                    .accessibilityHidden(true)
            }
            Text("TableGlass")
                .font(.largeTitle.weight(.semibold))
            VStack(spacing: 2) {
                Text("Version \(TableGlassApp.version) · core \(info.coreVersion)")
                Text("SQLite \(info.sqliteVersion.text)")
                    .uiID("welcome.sqliteVersion")
            }
            .font(.callout)
            .foregroundStyle(style.secondary)
            Spacer()
            Button {
                model.newConnection()
            } label: {
                Label("Create a new connection...", systemImage: "plus")
                    .frame(maxWidth: .infinity)
                    .foregroundStyle(style.foreground.color)
            }
            .buttonStyle(.glass)
            // Clear glass, not accent-coloured glass, unless the theme has a colour for it.
            .tint(style.hex(.welcomeButton).alpha > 0 ? style[.welcomeButton] : nil)
            .controlSize(.large)
            .uiID("welcome.create")
            .padding(.horizontal, 28)
            Menu {
                Button("Sync database") { model.syncDatabase(0) }
                Divider()
                Button("Backup database (Legacy)...") { model.syncDatabase(1) }
                Button("Restore database (Legacy)...") { model.syncDatabase(2) }
            } label: { Label("Sync database", systemImage: "arrow.triangle.2.circlepath") }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .foregroundStyle(style.secondary)
            .uiID("welcome.sync")
            .padding(.bottom, 20)
        }
    }

    // MARK: Right side
    @FocusState private var searching: Bool

    private var listHeader: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(style.secondary)
                TextField("", text: $model.search, prompt: Text("Search for connection...").foregroundStyle(style.secondary))
                    .textFieldStyle(.plain)
                    .focused($searching)
                    .onChange(of: model.searchRequest) { searching = true }
                    // Escape empties the search and shows every connection again.
                    .onExitCommand { model.search = "" }
                    .uiID("welcome.search")
                if !model.search.isEmpty {
                    Button {
                        model.search = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(style.secondary)
                    .help("Clear")
                    .accessibilityLabel("Clear")
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 30)
            .themedControl(style)

            Button {
                model.newConnection()
            } label: {
                Image(systemName: "plus")
                    .frame(width: 20, height: 20)
                    .foregroundStyle(style.foreground.color)
            }
            .buttonStyle(.glass)
            // Clear glass, not accent-coloured glass, also while the window is active.
            .tint(nil)
            .help("New connection")
            .accessibilityLabel("New connection")
            .uiID("welcome.add")
        }
        .padding(.horizontal, 14)
        .padding(.top, 14)
        .padding(.bottom, 8)
    }

    @ViewBuilder
    private var content: some View {
        if let error = model.store.loadError {
            unreadable(error)
        } else if model.store.items.isEmpty, model.store.sources.isEmpty {
            hint(
                symbol: "cylinder.split.1x2",
                title: "No connections yet",
                text: "Press + or \"Create a new connection...\" to add your first database."
            )
            .contextMenu { emptyAreaMenu }
        } else if model.rows.isEmpty {
            hint(
                symbol: "magnifyingglass",
                title: "No connection named \"\(model.search.trimmingCharacters(in: .whitespaces))\"",
                text: "Search looks at connection names."
            )
        } else {
            list
        }
    }

    private var list: some View {
        ScrollViewReader { proxy in
        List(selection: $model.selection) {
            ForEach(model.rows) { row in
                ConnectionRowView(
                    row: row, style: style, sourceState: row.isSource ? model.store.source(row.id)?.state : nil,
                    tagColor: tagColor(row),
                    isSearching: model.isSearching,
                    toggle: { model.open(row.id) }
                )
                .uiID("row.\(row.item.name)")
                .tag(row.id)
                .listRowSeparator(.hidden)
                // The app draws the selection itself: a soft tint of the style's accent, on
                // which a row's own colours stay readable. The system's solid one is off.
                .listRowBackground(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(row.id == model.selection ? style.accent.color.opacity(0.26) : .clear)
                        .padding(.horizontal, 6)
                        .background(SystemSelectionHider())
                )
                .draggable(row.id.uuidString)
                .dropDestination(for: String.self) { ids, _ in
                    _ = drop(ids, on: row)
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        // Rows never show through the search field above while the list is scrolled.
        .clipped()
        .contextMenu(forSelectionType: UUID.self) { ids in
            if let id = ids.first {
                rowMenu(id)
            } else {
                emptyAreaMenu
            }
        } primaryAction: { ids in
            if let id = ids.first {
                model.open(id)
            }
        }
        .onDeleteCommand {
            if let id = model.selection {
                model.requestDelete(id)
            }
        }
        .dropDestination(for: String.self) { ids, _ in
            // Dropped on the empty part of the list: move to the top level.
            guard let id = ids.first.flatMap(UUID.init) else { return false }
            model.move(id, to: nil)
            return true
        }
        .padding(.bottom, 6)
        .uiID("welcome.list")
        // A connection that was just saved, duplicated or selected is brought into view.
        .onChange(of: model.selection) { _, selected in
            if let selected {
                withAnimation { proxy.scrollTo(selected) }
            }
        }
        }
    }

    private func tagColor(_ row: ConnectionStore.Row) -> HexColor? {
        guard case .connection(let connection) = row.item, !connection.tag.isEmpty else { return nil }
        return model.store.tagColor(connection.tag).map(HexColor.init)
    }

    private func drop(_ ids: [String], on row: ConnectionStore.Row) -> Bool {
        guard let id = ids.first.flatMap(UUID.init), id != row.id else { return false }
        switch row.item {
        case .group(let group):
            model.move(id, to: group.id)
        case .connection(let connection):
            // Dropped on a connection: go where that connection is.
            model.move(id, to: model.store.parent(of: connection.id))
        }
        return true
    }

    // MARK: Menus

    @ViewBuilder
    private func rowMenu(_ id: UUID) -> some View {
        if let source = model.store.source(id) {
            sourceMenu(source)
        } else {
            itemMenu(id)
        }
    }

    @ViewBuilder
    private func sourceMenu(_ source: ConnectionSource) -> some View {
        openAllButton(source.id)
        Divider()
        newMenu
        Divider()
        Button("Reload") { source.store.load() }
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([source.folder]) }
        Button("Rename...") { model.edit(source.id) }
        Divider()
        Button("Remove from the List...") { model.requestDelete(source.id) }
    }

    private func openAllButton(_ group: UUID) -> some View {
        Button("Open All") { model.openAll(group) }
            .disabled(model.connectingID != nil || model.store.connections(inGroup: group).isEmpty)
    }

    @ViewBuilder
    private func itemMenu(_ id: UUID) -> some View {
        let isGroup = model.store.group(id) != nil
        if isGroup {
            openAllButton(id)
        } else {
            Button("Connect") { model.open(id) }
        }
        Divider()
        newMenu
        Divider()
        Button("Edit...") { model.edit(id) }
        if !isGroup {
            Button("Duplicate") { model.duplicate(id) }
            Button("Copy as URL") { model.copyAsURL(id) }
        }
        if !model.store.sources.isEmpty {
            let holder = model.store.holder(of: id)
            Menu("Move To") {
                Button("This Mac") { model.move(id, to: nil) }.disabled(holder == nil)
                ForEach(model.store.sources) { source in
                    Button(source.name) { model.move(id, to: source.id) }.disabled(holder === source || source.state != .ready)
                }
            }
        }
        Divider()
        sortMenu
        Menu("Export Connections") {
            Button("Export all...") { model.export(nil) }
            Button(isGroup ? "Export this group..." : "Export this connection..") { model.export(id) }
        }
        Divider()
        Button("Delete", role: .destructive) { model.requestDelete(id) }
    }

    @ViewBuilder
    private var emptyAreaMenu: some View {
        newMenu
        Divider()
        sortMenu
        Menu("Export Connections") {
            Button("Export all...") { model.export(nil) }
                .disabled(model.store.items.isEmpty)
        }
    }

    private var newMenu: some View {
        Menu("New") {
            Button("Connection...") { model.newConnection() }
            Button("Group...") { model.newGroup() }
            Button("Connection Source...") { model.addSource() }
            Divider()
            Menu("Import Connection") {
                Button("From URL...") { model.importFromURL() }
                Button("From File...") { model.importFromFile() }
            }
        }
    }

    private var sortMenu: some View {
        Menu("Sort By") {
            ForEach(ConnectionSort.allCases, id: \.self) { order in
                Button(order.label) { model.sort(by: order) }
            }
        }
    }

    // MARK: Empty and error states

    private func hint(symbol: String, title: String, text: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(style.secondary)
                .accessibilityHidden(true)
            Text(title)
                .font(.headline)
            Text(text)
                .font(.callout)
                .foregroundStyle(style.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
    }

    private func unreadable(_ error: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(style.error.color)
                .accessibilityHidden(true)
            Text("The saved connection list cannot be read")
                .font(.headline)
            Text(error)
                .font(.callout)
                .foregroundStyle(style.secondary)
                .multilineTextAlignment(.center)
                .textSelection(.enabled)
            HStack {
                Button("Retry") { model.retryLoad() }
                Button("Reset…") { model.requestReset() }
                Button("Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([model.store.fileURL])
                }
            }
            .padding(.top, 4)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// One line of the connection list.
struct ConnectionRowView: View {
    let row: ConnectionStore.Row
    let style: AppStyle
    var sourceState: ConnectionSource.State?
    let tagColor: HexColor?
    let isSearching: Bool
    let toggle: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            switch row.item {
            case .group(let group):
                Button(action: toggle) {
                    Image(systemName: group.isExpanded || isSearching ? "chevron.down" : "chevron.right")
                        .font(.caption.weight(.semibold))
                        .frame(width: 12)
                }
                .buttonStyle(.plain)
                .foregroundStyle(style.secondary)
                .accessibilityLabel(group.isExpanded ? "Close group" : "Open group")
                Image(systemName: group.icon.isEmpty ? "folder" : group.icon)
                    .font(.system(size: 17))
                    .frame(width: 30, height: 30)
                    .foregroundStyle(style.accent.color)
                VStack(alignment: .leading, spacing: 1) {
                    Text(group.name)
                        .fontWeight(.medium)
                    switch sourceState {
                    case .unavailable(let reason):
                        Label(reason, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(style.error.color).lineLimit(2)
                    case .readOnly:
                        Label("Read only", systemImage: "lock").font(.caption).foregroundStyle(style.secondary)
                    case .ready, nil:
                        EmptyView()
                    }
                }
                Spacer()
                Text("\(ConnectionStore.count(in: group))")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(style.secondary)
            case .connection(let connection):
                DriverBadge(driver: connection.driver, statusColor: connection.statusColor, size: 30)
                VStack(alignment: .leading, spacing: 1) {
                    Text(connection.title)
                        .fontWeight(.medium)
                        .lineLimit(1)
                    Text(connection.subtitle)
                        .font(.caption)
                        .foregroundStyle(style.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 8)
                if !connection.tag.isEmpty {
                    TagPill(name: connection.tag, color: tagColor ?? HexColor("8E8E93"))
                }
            }
        }
        .padding(.leading, CGFloat(row.depth) * 22)
        .padding(.vertical, 3)
        .contentShape(Rectangle())
    }
}

/// The small rounded square that stands for a database type.
struct DriverBadge: View {
    let driver: Driver
    /// The connection's status colour; empty uses the driver's own colour.
    var statusColor = ""
    var size: CGFloat = 30

    static func color(_ driver: Driver) -> HexColor {
        switch driver {
        case .postgres: HexColor("336791")
        case .mysql: HexColor("E48E00")
        case .mariadb: HexColor("A0624F")
        case .sqlite: HexColor("3A7EBF")
        case .redis: HexColor("D82C20")
        case .valkey: HexColor("6983FF")
        case .mongodb: HexColor("13AA52")
        }
    }

    var body: some View {
        let fill = HexColor(statusColor).isValid ? HexColor(statusColor) : Self.color(driver)
        Text(driver.badge)
            .font(.system(size: size * 0.42, weight: .bold, design: .rounded))
            .foregroundStyle(fill.luminance > 0.55 ? Color.black.opacity(0.8) : Color.white)
            .frame(width: size, height: size)
            .background(fill.color, in: RoundedRectangle(cornerRadius: size * 0.27, style: .continuous))
            .accessibilityLabel(driver.displayName)
    }
}

/// A tag such as "production", drawn in its colour.
struct TagPill: View {
    let name: String
    let color: HexColor

    var body: some View {
        Text(name)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .foregroundStyle(color.luminance > 0.45 ? Color.black.opacity(0.85) : Color.white)
            .background(color.color, in: Capsule())
    }
}

/// Switches off the solid selection bar of the table a list row sits in.
struct SystemSelectionHider: NSViewRepresentable {
    func makeNSView(context: Context) -> Finder { Finder() }
    func updateNSView(_ view: Finder, context: Context) { view.apply() }

    final class Finder: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply()
        }

        func apply() {
            var ancestor = superview
            while let view = ancestor {
                // The row view draws the bar; the table tells new row views not to.
                if let row = view as? NSTableRowView {
                    row.selectionHighlightStyle = .none
                }
                if let table = view as? NSTableView {
                    table.selectionHighlightStyle = .none
                    return
                }
                ancestor = view.superview
            }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
