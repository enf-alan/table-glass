import SwiftUI

/// The content of a workspace window: item list on the left, tabs with their
/// content in the middle, row detail on the right, console log at the bottom.
struct WorkspaceView: View {
    @Bindable var model: WorkspaceModel
    let appearance: AppearanceStore

    @Environment(\.colorScheme) private var colorScheme

    private var style: AppStyle {
        appearance.style(for: model.connection.look, dark: colorScheme == .dark)
    }

    var body: some View {
        HSplitView {
            if model.showsSidebar {
                WorkspaceSidebar(model: model, style: style)
                    .background(style[.sidebarBackground])
                    .keepsSize(.sidebar, in: model.panes)
                    .frame(minWidth: 230, idealWidth: 250, maxWidth: 420)
            }
            VSplitView {
                HSplitView {
                    pane(0)
                    if model.isSplit { pane(1) }
                }
                .frame(minWidth: 320, minHeight: 160)
                .background(style[.contentBackground])
                if model.showsConsole {
                    ConsoleLogView(model: model, style: style)
                        .keepsSize(.console, in: model.panes)
                        .frame(minHeight: 80, idealHeight: 170, maxHeight: 500)
                }
            }
            .layoutPriority(1)
            if model.showsDetail {
                RightSidebar(model: model, style: style)
                    .background(style[.sidebarBackground])
                    .keepsSize(.detail, in: model.panes)
                    .frame(minWidth: 240, idealWidth: 280, maxWidth: 640)
            }
        }
        .foregroundStyle(style.foreground.color)
        .tint(style.accent.color)
        .frame(minWidth: 760, minHeight: 440)
        .overlay(alignment: .top) {
            if model.showsAnything {
                ZStack(alignment: .top) {
                    // A click beside the panel closes it.
                    Color.black.opacity(0.001)
                        .onTapGesture { model.closeAnything() }
                    OpenAnythingView(model: model, style: style)
                        .padding(.top, 60)
                }
            }
        }
        .alert("The referenced row cannot be opened", isPresented: Binding(
            get: { model.followProblem != nil },
            set: { if !$0 { model.followProblem = nil } }
        )) {
            Button("OK", role: .cancel) { model.followProblem = nil }
        } message: {
            Text(model.followProblem ?? "")
        }
        .alert("Close this tab and lose its changes?", isPresented: Binding(
            get: { model.closeToConfirm != nil },
            set: { if !$0 { model.closeToConfirm = nil } }
        )) {
            Button("Cancel", role: .cancel) { model.closeToConfirm = nil }
            Button("Discard Changes", role: .destructive) {
                if let id = model.closeToConfirm {
                    model.closeTab(id, discardingChanges: true)
                }
            }
        } message: {
            Text(model.closeToConfirm.flatMap { model.queries[$0] }.map(\.changedResults.isEmpty) == true
                ? "The changes in this file are not saved yet. Save them with ⌘S first to keep them."
                : "The changes in this tab are not committed yet. Commit them with ⌘S first to keep them.")
        }
        .alert(model.namePrompt?.title ?? "Name", isPresented: Binding(
            get: { model.namePrompt != nil },
            set: { if !$0 { model.namePrompt = nil } }
        )) {
            TextField("Name", text: $model.namePromptText)
            .uiID("query.name")
            Button("Cancel", role: .cancel) { model.namePrompt = nil }
            Button("Save") { model.finishNamePrompt() }
                .keyboardShortcut(.defaultAction)
        } message: {
            Text("Saved queries are .sql files, and their folders are folders, in the queries folder. They are listed for every connection.")
        }
        .alert("The query or file could not be used", isPresented: Binding(
            get: { model.libraryProblem != nil },
            set: { if !$0 { model.libraryProblem = nil } }
        )) {
            Button("OK", role: .cancel) { model.libraryProblem = nil }
        } message: {
            Text(model.libraryProblem ?? "")
        }
        .alert("Delete \"\(model.deleteToConfirm?.name ?? "")\"?", isPresented: Binding(
            get: { model.deleteToConfirm != nil },
            set: { if !$0 { model.deleteToConfirm = nil } }
        )) {
            Button("Cancel", role: .cancel) { model.deleteToConfirm = nil }
            Button("Delete", role: .destructive) {
                if let query = model.deleteToConfirm { model.delete(query) }
            }
        } message: {
            Text((model.deleteToConfirm?.url.path ?? "") + "\nThe file is moved to the Trash.")
        }
        .alert("Clear all history of this connection?", isPresented: $model.clearHistoryToConfirm) {
            Button("Cancel", role: .cancel) {}
            Button("Clear History", role: .destructive) { model.library?.clearHistory() }
        } message: {
            Text("This cannot be undone. Saved queries are kept.")
        }
        .sheet(isPresented: Binding(get: { model.safePrompt != nil }, set: { if !$0 { model.answerSafePrompt(send: false) } })) {
            if let prompt = model.safePrompt {
                SafePromptView(model: model, prompt: prompt)
                    .interactiveDismissDisabled()
            }
        }
        .sheet(isPresented: $model.showsProcesses) {
            ProcessListView(model: model, style: style)
        }
        .modifier(TransferSheets(model: model))
        .modifier(LibraryDialogs(model: model, style: style))
        .modifier(CareDialogs(model: model))
        .modifier(SlowTableDialog(model: model))
        .onChange(of: model.selectedTabID) { model.checkFile() }
        .sheet(isPresented: $model.showsNewSchema) { NewSchemaSheet(model: model) }
        .sheet(isPresented: $model.showsUsers) {
            if let users = model.users {
                UsersView(model: users, connectionName: model.connection.name) { model.showsUsers = false }
            }
        }
        .sheet(isPresented: $model.showsDatabases) {
            DatabaseSwitcherView(model: model)
        }
        .sheet(item: $model.connectionPicker) { picker in
            ConnectionPickerView(model: picker, style: style) { model.connectionPicker = nil }
        }
        .sheet(isPresented: Binding(get: { model.itemDialog != nil }, set: { if !$0 { model.itemDialog = nil } })) {
            if let dialog = model.itemDialog {
                ItemDialogView(model: model, dialog: dialog)
            }
        }
        .sheet(isPresented: Binding(get: { model.itemPreview != nil }, set: { if !$0 { model.itemPreview = nil } })) {
            itemPreviewSheet
        }
        .alert("This could not be done", isPresented: Binding(
            get: { model.itemProblem != nil }, set: { if !$0 { model.itemProblem = nil } }
        )) {
            Button("OK") { model.itemProblem = nil }
        } message: {
            Text(model.itemProblem ?? "")
        }
        .alert("This could not be done", isPresented: Binding(
            get: { model.lastProblem != nil }, set: { if !$0 { model.lastProblem = nil } }
        )) {
            Button("OK") { model.lastProblem = nil }
        } message: {
            Text(model.lastProblem ?? "")
        }
        .alert("Rename Tab", isPresented: Binding(
            get: { model.renaming != nil },
            set: { if !$0 { model.renaming = nil } }
        )) {
            TextField("Tab name", text: Binding(
                get: { model.renaming?.text ?? "" },
                set: { model.renaming?.text = $0 }
            ))
            .uiID("rename.name")
            Button("Cancel", role: .cancel) { model.renaming = nil }
            Button("OK") { model.finishRename() }
                .keyboardShortcut(.defaultAction)
        } message: {
            Text("Leave the name empty to show the tab's own title again.")
        }
    }

    /// Tabs with their content; two of them side by side in a split window.
    private func pane(_ number: Int) -> some View {
        VStack(spacing: 0) {
            WorkspaceTabBar(model: model, style: style, pane: number)
            ThemeSeparator(style: style)
            content(of: model.shownTab(in: number))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: model.isSplit ? 240 : 320, maxWidth: .infinity, maxHeight: .infinity)
        .background(PaneArea(pane: number))
    }

    @ViewBuilder private func content(of shown: WorkspaceTab?) -> some View {
        if let tab = shown {
            switch tab.kind {
            case .empty:
                Placeholder(
                    symbol: "square.dashed", title: "Empty tab",
                    text: "Choose an item in the list on the left, or press ⌘E for \(model.queryLanguage == .sql ? "a SQL editor" : "a query editor").", style: style
                )
            case .query:
                if let query = model.queries[tab.id] {
                    QueryTabView(
                        model: query, style: style, canRun: model.runsSQL || model.link != .connected,
                        panes: model.panes, addToQueries: { model.askName(.addCurrent) },
                        saveAs: { NSApp.sendAction(#selector(AppCommands.saveAs(_:)), to: nil, from: nil) }
                    )
                        .id(ObjectIdentifier(query))
                }
            case .newTable:
                if let structure = model.newTables[tab.id] {
                    StructureView(model: structure, grid: nil, style: style)
                        .id(ObjectIdentifier(structure))
                }
            case .definition:
                if let object = model.objects[tab.id] {
                    ServerObjectView(model: object, style: style)
                        .id(ObjectIdentifier(object))
                } else if let definition = model.definitions[tab.id] {
                    DefinitionView(model: definition, workspace: model, style: style)
                        .id(ObjectIdentifier(definition))
                }
            case .overview:
                ItemOverviewView(model: model, style: style)
            case .diagram:
                if let diagram = model.diagrams[tab.id] {
                    DiagramView(model: diagram, workspace: model, style: style)
                        .id(ObjectIdentifier(diagram))
                }
            case .item(let name):
                if let grid = model.grids[tab.id] {
                    TableContentView(model: grid, style: style)
                        .id(ObjectIdentifier(grid))
                } else if let object = model.objects[tab.id] {
                    ServerObjectView(model: object, style: style)
                        .id(ObjectIdentifier(object))
                } else if let definition = model.definitions[tab.id] {
                    DefinitionView(model: definition, workspace: model, style: style)
                        .id(ObjectIdentifier(definition))
                } else if model.link != .connected {
                    Placeholder(
                        symbol: "bolt.slash", title: name,
                        text: "Not connected. Press ⇧⌘R to connect again.", style: style
                    )
                } else {
                    Placeholder(
                        symbol: "tablecells", title: name,
                        text: "This kind of item has no screen yet. It comes with a later part of TableGlass.", style: style
                    )
                }
            }
        } else {
            Placeholder(
                symbol: "rectangle.on.rectangle", title: "No tab is open",
                text: "Press ⌘T for a new tab, or ⌘P to open anything by name.", style: style
            )
        }
    }
}

/// The text shown in the middle of a pane that has nothing to show yet.
struct Placeholder: View {
    let symbol: String
    let title: String
    let text: String
    let style: AppStyle

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(style.secondary)
            Text(title)
                .font(.headline)
            Text(text)
                .font(.callout)
                .foregroundStyle(style.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// A thin line between two parts of the window.
struct ThemeSeparator: View {
    let style: AppStyle
    var body: some View { Rectangle().fill(style[.sectionSeparator]).frame(height: 1) }
}

extension View {
    /// The ground and edge of a search field.
    func themedControl(_ style: AppStyle) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        return background(style[.controlBackground], in: shape).overlay(shape.strokeBorder(style[.controlBorder], lineWidth: 1))
    }
}

// MARK: Left sidebar

struct WorkspaceSidebar: View {
    @Bindable var model: WorkspaceModel
    let style: AppStyle

    @FocusState private var searchFocused: Bool
    @Environment(\.controlActiveState) private var activity
    private var isInFront: Bool { activity != .inactive }

    var body: some View {
        if let search = model.rowSearch {
            DatabaseSearchPanel(search: search, workspace: model, style: style)
        } else {
            lists
        }
    }

    private var showsItemList: Bool { model.sidebarMode == .items && (!model.sections.isEmpty || model.hasSchemas) }

    private var lists: some View {
        VStack(spacing: 8) {
            Picker("", selection: $model.sidebarMode) {
                ForEach(SidebarMode.allCases, id: \.self) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .uiID("sidebar.mode")

            HStack(spacing: 6) {
                SearchOptionsMenu(search: $model.sidebarOptions, modes: model.sidebarMode == .history ? [] : [.loose, .contains], id: "sidebar.searchOptions")
                TextField("", text: $model.sidebarSearch, prompt: Text(searchPrompt).foregroundStyle(style.secondary))
                    .textFieldStyle(.plain)
                    .focused($searchFocused)
                    .onExitCommand { model.sidebarSearch = "" }
                    .uiID("sidebar.search")
                if model.sidebarMode == .items, model.canCreateTable {
                    Button { model.newTable() } label: {
                        Image(systemName: "plus")
                    }
                    .buttonStyle(.borderless)
                    .help("New \(model.tableWord)")
                    .accessibilityLabel("New \(model.tableWord)")
                    .uiID("sidebar.newTable")
                    Menu {
                        Button("New \(model.tableWord)") { model.newTable() }
                        ForEach(ItemMenu.newOrder(model.newItemGroups), id: \.self) { group in
                            Button("New \(WorkspaceModel.newItemTitle(group))") { model.newItem(group: group) }
                        }
                        ForEach(model.newObjectGroups, id: \.self) { group in
                            Button(group == "Sequences" ? "New Sequence" : "New Type") { model.newObject(group: group) }
                        }
                        if model.hasSchemas { Button("New Schema...") { model.askNewSchema() } }
                        Divider()
                        Button("New Group...") { model.newGroup() }.disabled(!model.canGroupItems)
                    } label: {
                        Image(systemName: "chevron.down")
                            .font(.caption2)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("New view, function or group")
                    .accessibilityLabel("More kinds of new item")
                    .uiID("sidebar.newMenu")
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .themedControl(style)

            if let problem = model.sidebarFilter.problem {
                Text(problem)
                    .font(.caption)
                    .foregroundStyle(style[.failure])
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .uiID("sidebar.searchProblem", text: problem)
            }
            if showsItemList {
                itemList
            } else if model.sidebarMode == .items, model.link == .connecting || model.isLoadingItems {
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.sidebarMode == .history, let library = model.library {
                HistoryList(model: model, library: library, style: style)
            } else if model.sidebarMode == .queries, let library = model.library {
                SavedQueryList(model: model, library: library, style: style)
            } else {
                Placeholder(symbol: emptySymbol, title: emptyTitle, text: emptyText, style: style)
            }
        }
        // The lists have this button in their own foot; here it is for a window that has no list (yet).
        .overlay(alignment: .bottomLeading) {
            if let app = model.settings, !app.showsStrip, !showsItemList, model.sidebarMode == .items || model.library == nil {
                StripFoldButton(settings: app).padding(.bottom, 8)
            }
        }
        .padding(.horizontal, 10)
        // Below the toolbar, which the content runs under.
        .padding(.top, 8)
        .onChange(of: model.sidebarSearchFocus) { searchFocused = true }
    }

    /// One item of the list. `inGroup` names the group whose copy of the item this is.
    @ViewBuilder private func itemRow(_ item: SidebarItem, inGroup: String?) -> some View {
            let waiting = model.pendingAction(for: item)
            let pinned = model.isPinned(item)
            HStack(spacing: 4) {
                if SidebarSettings.shared.showsColumns, inGroup == nil {
                    let open = model.expandedItems.contains(item.id)
                    Button { model.toggleColumns(of: item) } label: {
                        Image(systemName: open ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9, weight: .bold))
                            .frame(width: 12, height: 18)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(style.secondary)
                    .opacity(item.kind == .table || item.kind == .view ? 1 : 0)
                    .disabled(!(item.kind == .table || item.kind == .view))
                    .accessibilityLabel(open ? "Hide columns" : "Show columns")
                    .uiID("columns.\(item.name)", text: open ? "open" : "closed")
                }
                Label(item.isOverloaded ? "\(item.name)(\(item.arguments ?? ""))" : item.name, systemImage: symbol(item))
                    // Red and struck through: deleted by Commit. Orange: emptied by Commit.
                    .foregroundStyle(waiting.map { if case .delete = $0 { style[.failure] } else { style[.warning] } } ?? style.foreground.color)
                    .strikethrough(waiting.map { if case .delete = $0 { true } else { false } } ?? false)
                    .font(FontSettings.shared.sidebar)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.vertical, FontSettings.shared.sidebarPadding)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    // A click on the item that is already selected shows its tab again.
                    // With ⌘ or ⇧ it only selects.
                    .simultaneousGesture(TapGesture().onEnded {
                        let keys = NSApp.currentEvent?.modifierFlags ?? []
                        if !keys.contains(.command), !keys.contains(.shift) { model.openItem(item) }
                    })
                    // A double-click keeps the tab from being used for other items.
                    .simultaneousGesture(TapGesture(count: 2).onEnded { model.keepItemOpen(item) })
                if pinned {
                    Image(systemName: "pin.fill")
                        .font(.caption2)
                        .foregroundStyle(style.secondary)
                        .help("Pinned to the top. Right-click to unpin.")
                        .accessibilityLabel("Pinned")
                        .uiID(inGroup == nil ? "pin.\(item.name)" : "group.pin.\(item.name)")
                }
            }
                .contentShape(Rectangle())
                .contextMenu { ItemMenu(model: model, item: item) }
                .uiID(inGroup.map { "group.\($0).item.\(item.name)" } ?? "item.\(item.name)", text: waiting.map { if case .delete = $0 { "delete" } else { "truncate" } } ?? "")
                .tag(inGroup.map { "group:\($0)/" + item.id } ?? item.id)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 0, leading: 8, bottom: 0, trailing: 8))
                // The same soft selection as the connection list; the system's solid bar is off.
                .listRowBackground(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(model.selectedItemIDs.contains(item.id) ? style[isInFront ? .cellSelection : .selectedInactive] : .clear)
                        .background(SystemSelectionHider())
                )
    }

    private func heading(_ title: String) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(style.secondary)
            .padding(.top, 6)
            .selectionDisabled()
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 0, leading: 8, bottom: 0, trailing: 8))
            .listRowBackground(Color.clear)
    }

    /// A column under its table; a key marks the primary key, an arrow a foreign key.
    private func columnRow(_ column: GridColumnInfo, of item: SidebarItem) -> some View {
        HStack(spacing: 6) {
            Image(systemName: column.isPrimaryKey ? "key.fill" : column.reference != nil ? "arrow.turn.down.right" : "circle.fill")
                .font(.system(size: column.isPrimaryKey || column.reference != nil ? 9 : 4))
                .foregroundStyle(column.isPrimaryKey ? Color.yellow : style.secondary)
                .frame(width: 14)
            Text(column.name)
                .font(.callout)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .foregroundStyle(style.secondary)
        .contentShape(Rectangle())
        .contextMenu { Button("Copy name") { copyToClipboard(column.name) } }
        .help(column.isPrimaryKey ? "Primary key" : column.reference.map { "Points at \($0.table).\($0.column)" } ?? column.name)
        .uiID("column.\(item.name).\(column.name)", text: column.isPrimaryKey ? "key" : "")
        .selectionDisabled()
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 0, leading: 40, bottom: 0, trailing: 8))
        .listRowBackground(Color.clear)
    }

    /// The heading of a group: a folder that folds, with the group's own menu.
    private func groupHeader(_ group: ItemGroup, count: Int) -> some View {
        let folded = model.foldedGroups.contains(group.id)
        return HStack(spacing: 6) {
            Image(systemName: folded ? "chevron.right" : "chevron.down")
                .font(.caption2.weight(.bold))
                .frame(width: 10)
            Label(group.name, systemImage: "folder")
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text("\(count)")
                .font(.caption)
                .foregroundStyle(style.secondary)
        }
        .foregroundStyle(style.foreground.color)
        .contentShape(Rectangle())
        .onTapGesture { model.toggleFold(group) }
        .contextMenu {
            Button("Edit group...") { model.editGroup(group) }
            Button("Delete group") { model.deleteGroup(group) }
        }
        .help("A group kept on this Mac. Right-click to edit or delete it.")
        .uiID("group.\(group.name)", text: "\(count)")
        .selectionDisabled()
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 0, leading: 8, bottom: 0, trailing: 8))
        .listRowBackground(Color.clear)
    }

    @ViewBuilder private var itemList: some View {
        let sections = model.visibleSections
        if sections.isEmpty {
            if model.sidebarSearch.isEmpty {
                Placeholder(symbol: emptySymbol, title: "No items", text: model.hasSchemas ? "This schema has no tables, views or functions yet." : emptyText, style: style)
            } else {
                Placeholder(symbol: "magnifyingglass", title: "No match", text: "No item has \"\(model.sidebarSearch)\" in its name.", style: style)
            }
            SidebarFooter(model: model, style: style)
        } else {
            List(selection: $model.selectedItemIDs) {
                ForEach(model.visibleGroups, id: \.group.id) { entry in
                    groupHeader(entry.group, count: entry.items.count)
                    if !model.foldedGroups.contains(entry.group.id) {
                        ForEach(entry.items, id: \.id) { item in
                            itemRow(item, inGroup: entry.group.name)
                                .id("group:\(entry.group.id)/\(item.id)")
                                .padding(.leading, 16)
                        }
                    }
                }
                let recent = model.recentItems
                if !recent.isEmpty {
                    heading("Recent")
                    ForEach(recent) { item in
                        itemRow(item, inGroup: "Recent").id("recent/" + item.id)
                    }
                }
                ForEach(sections) { section in
                    // A plain row, not a section header: a pinned header draws a line under itself.
                    // A list with no heading (MongoDB collections) has no such row.
                    if !section.title.isEmpty {
                    heading(section.title)
                    }
                    Group {
                        ForEach(section.items) { item in
                            itemRow(item, inGroup: nil)
                            if SidebarSettings.shared.showsColumns, model.expandedItems.contains(item.id) {
                                ForEach(model.columns(under: item), id: \.name) { columnRow($0, of: item) }
                            }
                        }
                    }
                }
            }
            // Plain, not sidebar: the sidebar style keeps a row bold after the selection moves on.
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .onChange(of: model.selectedItemIDs) { _, selected in
                // A row inside a group selects under its own tag; the item is the same.
                let plain = Set(selected.map(WorkspaceModel.itemID(ofTag:)))
                if plain.count == 1, let item = sections.flatMap(\.items).first(where: { $0.id == plain.first }) {
                    model.openItem(item)
                } else if plain.count > 1, plain != selected {
                    model.selectedItemIDs = plain
                }
            }
            // Space opens the selected item. ⌘⌫ and ⌥⌫ are taken by the window (WorkspaceWindow).
            .onKeyPress(.space) {
                guard let item = model.selectedItem else { return .ignored }
                model.openItem(item)
                return .handled
            }
            .uiID("sidebar.items")
            // The Delete key, with the list holding the keyboard.
            .onDeleteCommand {
                model.askSelected(.delete)
            }
            SidebarFooter(model: model, style: style)
            if model.hasPendingItemOperations {
                let count = model.pendingItemOperations.count
                Text(count == 1 ? "1 item change · ⌘S commits" : "\(count) item changes · ⌘S commits")
                    .font(.callout)
                    .foregroundStyle(style[.warning])
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 8)
                    .padding(.bottom, 6)
                    .uiID("items.pending", text: "\(count)")
            }
        }
    }

    /// Views sit among the tables and procedures among the functions, so each kind has its own picture.
    private func symbol(_ item: SidebarItem) -> String {
        switch item.group {
        case "Materialized Views": return "eye.square"
        case "Procedures": return "curlybraces"
        default: break
        }
        switch item.kind {
        case .table: return "tablecells"
        case .view: return "eye"
        case .function: return "function"
        case .key: return "key"
        case .database: return "cylinder"
        case .sequence: return "number"
        case .type: return "textformat"
        }
    }

    private var searchPrompt: String {
        switch model.sidebarMode {
        case .items: "Search for item..."
        case .queries: "Search for query..."
        case .history: "Search for history..."
        }
    }

    private var emptySymbol: String {
        switch model.sidebarMode {
        case .items: "cylinder.split.1x2"
        case .queries: "star"
        case .history: "clock"
        }
    }

    private var emptyTitle: String {
        switch model.sidebarMode {
        case .items:
            switch model.link {
            case .connected: "No items"
            case .failed: "Could not connect"
            case .connecting: "Connecting"
            case .notConnected: "Not connected"
            }
        case .queries: "No saved queries"
        case .history: "No history yet"
        }
    }

    private var emptyText: String {
        switch model.sidebarMode {
        case .items:
            switch model.link {
            case .connected where model.statusDatabase.isEmpty && [.mysql, .mariadb].contains(model.connection.driver):
                "No database is chosen. Press ⌘K to open one."
            case .connected: "This database has no tables, views or functions yet."
            case .failed(let message): message + "\n\nPress ⇧⌘R to try again."
            case .connecting: ""
            case .notConnected: "Press ⇧⌘R to connect."
            }
        case .queries: "Queries you save as favorites are listed here."
        case .history: "Every query you run is listed here."
        }
    }
}

// MARK: Tab bar

struct WorkspaceTabBar: View {
    @Bindable var model: WorkspaceModel
    let style: AppStyle
    var pane = 0

    var body: some View {
        HStack(spacing: 4) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(model.tabs(in: pane)) { tab in
                            TabButton(model: model, tab: tab, style: style)
                                .id(tab.id)
                        }
                    }
                    .padding(.horizontal, 6)
                }
                // With many tabs, the one that is shown is always in view.
                .onChange(of: model.shownTab(in: pane)?.id) { _, selected in
                    if let selected {
                        withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(selected) }
                    }
                }
            }
            Button {
                model.activate(pane: pane)
                model.newTab()
            } label: {
                Image(systemName: "plus")
                    .frame(width: 24, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("New Tab (⌘T)")
            .accessibilityLabel("New Tab")
            .uiID(pane == 0 ? "tabs.new" : "tabs.new.1")
            .padding(.trailing, model.isSplit ? 0 : 8)
            if model.isSplit {
                Button {
                    model.closePane(pane)
                } label: {
                    Image(systemName: "xmark")
                        .frame(width: 24, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Close Pane (its tabs move to the other one)")
                .accessibilityLabel("Close Pane")
                .uiID("pane.close.\(pane)")
                .padding(.trailing, 8)
            }
        }
        .frame(height: 32)
        .contentShape(Rectangle())
        .dropDestination(for: String.self) { ids, _ in
            guard let id = ids.first.flatMap(UUID.init), model.tabs.contains(where: { $0.id == id }) else { return false }
            model.move(id, toPane: pane, before: nil)
            return true
        }
        .contextMenu {
            Button("New Tab") {
                model.activate(pane: pane)
                model.newTab()
            }
            Divider()
            Button("Split Pane Right") { model.splitPaneRight() }.disabled(model.isSplit)
            Button("Close Pane") { model.closePane(pane) }.disabled(!model.isSplit)
        }
    }
}

private struct TabButton: View {
    @Bindable var model: WorkspaceModel
    let tab: WorkspaceTab
    let style: AppStyle

    @Environment(\.controlActiveState) private var activity

    /// Shown in its pane.
    private var isSelected: Bool { model.shownTab(in: tab.pane)?.id == tab.id }
    /// Shown in the pane that commands go to.
    private var isInFront: Bool { model.selectedTabID == tab.id }
    private var textColor: ThemeColor {
        guard isSelected else { return .unselectedTabText }
        return activity == .inactive ? .selectedTextWindowInactive : isInFront ? .mainText : .selectedTextBarInactive
    }
    private var background: ThemeColor {
        if isSelected { return activity == .inactive || !isInFront ? .selectedInactive : .selectedTab }
        return hovering ? .tabHover : .tabBackground
    }
    private var hovering: Bool { model.hoveredTabID == tab.id }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.caption)
                .foregroundStyle(style.secondary)
            Text(tab.title)
                .lineLimit(1)
                .foregroundStyle(style[textColor])
            if tab.hasPendingChanges {
                Circle()
                    .fill(style.accent.color)
                    .frame(width: 6, height: 6)
                    .accessibilityLabel("Has changes that are not committed")
            }
            Button {
                model.closeTab(tab.id)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .frame(width: 16, height: 16)
                    .background(model.hoveredCloseID == tab.id ? style[.tabButtonHover] : .clear, in: RoundedRectangle(cornerRadius: 4))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { inside in
                if inside { model.hoveredCloseID = tab.id } else if model.hoveredCloseID == tab.id { model.hoveredCloseID = nil }
            }
            .foregroundStyle(style.secondary)
            .opacity(isSelected || hovering ? 1 : 0)
            .help("Close Tab (⌘W)")
            .accessibilityLabel("Close Tab")
            .uiID("tab.close.\(tab.title)")
        }
        .padding(.leading, 10)
        .padding(.trailing, 5)
        .frame(height: 24)
        .frame(minWidth: 90, maxWidth: 220)
        .background(
            style[background],
            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
        )
        .contentShape(Rectangle())
        .onTapGesture { model.select(tab.id) }
        .overlay(MiddleClick { model.closeTab(tab.id) })
        .onHover { inside in
            if inside {
                model.hoveredTabID = tab.id
            } else if model.hoveredTabID == tab.id {
                model.hoveredTabID = nil
            }
        }
        .draggable(tab.id.uuidString)
        .dropDestination(for: String.self) { ids, _ in
            guard let id = ids.first.flatMap(UUID.init) else { return false }
            model.moveTab(id, to: tab.id)
            return true
        }
        .contextMenu {
            Button("New Tab") { model.newTab() }
            Button("Rename Tab") { model.beginRename(tab.id) }
            Button(model.isSplit ? "Move to Other Pane" : "Move to New Pane") { model.moveToOtherPane(tab.id) }
                .disabled(!model.canMoveToOtherPane(tab.id))
            Divider()
            Button("Close Tab") { model.closeTab(tab.id) }
            Button("Close other Tabs") { model.closeOtherTabs(than: tab.id) }
                .disabled(model.tabs(in: tab.pane).count < 2)
            Button("Close Tabs to the Right") { model.closeTabs(rightOf: tab.id) }
                .disabled(model.tabs(in: tab.pane).last?.id == tab.id)
            Button("Close All Tabs") { model.closeAllTabs() }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .uiID("tab.\(tab.title)")
    }

    private var symbol: String {
        switch tab.kind {
        case .empty: "square.dashed"
        case .query: "text.cursor"
        case .item: "tablecells"
        case .newTable: "tablecells.badge.ellipsis"
        case .definition: "curlybraces"
        case .overview: "list.bullet.rectangle"
        case .diagram: "rectangle.connected.to.line.below"
        }
    }
}

// MARK: Console log

/// The statements of the log in the colours of the editor.
enum ConsoleColors {
    static func text(_ entry: ConsoleEntry, style: AppStyle?, sql: Bool) -> AttributedString {
        var text = AttributedString(entry.text)
        guard let style, sql, entry.kind != .note else { return text }
        let source = entry.text as NSString
        for token in SQLScanner.tokens(in: entry.text) {
            let color: Color? = switch token.kind {
            case .word: SQLScanner.keywords.contains(source.substring(with: token.range).lowercased()) ? style[.keyword] : nil
            case .string: style[.singleQuoted]
            case .number: style[.number]
            case .comment: style[.comment]
            case .quotedName: style[EditorColors.quoted(source.character(at: token.range.location))]
            default: nil
            }
            if let color, let range = Range(token.range, in: text) { text[range].foregroundColor = color }
        }
        return text
    }
}

struct ConsoleLogView: View {
    @Bindable var model: WorkspaceModel
    let style: AppStyle

    private static let time: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return formatter
    }()

    private func bar(tight: Bool) -> some View {
        HStack {
            if !tight {
                Text("Console log")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(style.secondary)
                    .fixedSize()
            }
            Picker("", selection: $model.consoleFilter) {
                ForEach(WorkspaceModel.ConsoleFilter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .controlSize(.small)
            .labelsHidden()
            .fixedSize()
            .help("Queries: sent by you. Background: sent by TableGlass itself, to show rows, names and structure.")
            .uiID("console.filter", text: model.consoleFilter.rawValue)
            Spacer()
            if let settings = model.settings {
                Toggle(tight ? "" : "Highlight syntax", isOn: Bindable(settings).consoleColors)
                    .fixedSize()
                    .help("Highlight syntax")
                    .accessibilityLabel("Highlight syntax")
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
                    .font(.caption)
                    .uiID("console.colors", text: settings.consoleColors ? "on" : "off")
            }
            Button {
                model.clearConsole()
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.plain)
            .foregroundStyle(style.secondary)
            .disabled(model.console.isEmpty)
            .help("Clear")
            .accessibilityLabel("Clear")
            .uiID("console.clear")
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            ViewThatFits(in: .horizontal) {
                bar(tight: false)
                // A narrow pane: the title gives way, and the check box keeps its tooltip.
                bar(tight: true)
            }
            .padding(.horizontal, 10)
            .frame(height: 28)
            ThemeSeparator(style: style)
            if model.shownConsole.isEmpty {
                Text(model.console.isEmpty ? "Statements sent to the server are listed here." : "No statements of this kind yet.")
                    .font(.callout)
                    .foregroundStyle(style.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 3) {
                            ForEach(model.shownConsole) { entry in
                                let took = entry.elapsedMs.map { " · " + NetworkStats.text($0) } ?? ""
                                let head = Text("-- \(Self.time.string(from: entry.time))\(took)").foregroundStyle(style.secondary)
                                let end = Text(entry.failed ? " · failed\n" : "\n").foregroundStyle(style[.failure])
                                let sql = Text(ConsoleColors.text(entry, style: model.settings?.consoleColors == false ? nil : style, sql: model.queryLanguage == .sql))
                                Text("\(head)\(end)\(sql)")
                                    .font(.system(.caption, design: .monospaced))
                                    .foregroundStyle(style[.commandLog])
                                    .textSelection(.enabled)
                                    .id(entry.id)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                    }
                    .defaultScrollAnchor(.bottom, for: .initialOffset)
                    .onChange(of: model.shownConsole.last?.id) { _, last in
                        if let last {
                            proxy.scrollTo(last, anchor: .bottom)
                        }
                    }
                }
            }
        }
        .uiID("console")
    }
}

extension WorkspaceView {
    /// The statements Commit would run for the items marked in the list.
    var itemPreviewSheet: some View {
        let text = (model.itemPreview ?? []).joined(separator: "\n")
        return VStack(alignment: .leading, spacing: 12) {
            Text("Preview of the changes")
                .font(.headline)
            ScrollView {
                Text(text)
                    .font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .uiID("preview.sql", text: text)
            }
            .frame(minHeight: 160)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
            HStack {
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                }
                .uiID("preview.copy")
                Spacer()
                Button("Close") { model.itemPreview = nil }
                    .keyboardShortcut(.cancelAction)
                    .uiID("preview.close")
                Button("Commit") {
                    model.itemPreview = nil
                    Task { await model.commitItemOperations() }
                }
                .keyboardShortcut(.defaultAction)
                .uiID("preview.commit")
            }
        }
        .padding(18)
        .frame(width: 620, height: 340)
    }
}

/// The right-click menu of an item in the list.
struct ItemMenu: View {
    let model: WorkspaceModel
    let item: SidebarItem

    /// A function TablePlus has here that is not built yet: in its place, greyed out.
    private func later(_ title: String) -> some View {
        Button(title) {}.disabled(true)
    }

    var body: some View {
        // The menu of a selected item is about everything that is selected.
        let several = model.items(for: item)
        let one = several.count == 1
        let manages = model.canDelete(item)
        let empties = model.managesItems && several.contains { $0.kind == .table }
        Button("Open in new tab") { model.openItem(item, inNewTab: true) }
        Button("Open structure") { model.openStructure(of: item) }
            .disabled(!(item.hasRows && model.backendEditsStructure))
        if item.kind == .view, model.hasDefinition(item) {
            Button("Edit Definition") { model.openDefinition(of: item) }
        }
        Divider()
        Button("Item overview") { model.openItemOverview() }.disabled(!model.hasItemOverview)
        Button("Show Diagram") { model.openDiagram() }.disabled(!model.hasDiagram)
        Divider()
        Button("Copy name") {
            copyToClipboard(several.map(\.name).joined(separator: "\n"))
        }
        Divider()
        Button(model.isPinned(item) ? "Unpin from top" : "Pin to top") { model.togglePin(item) }
        Divider()
        Menu("Export") {
            Button("Export Tables...") { model.exportTables(ticking: item) }
                .disabled(model.exportableItems.isEmpty)
            Button("Export this Table with Column Selection...") { model.exportTable(item) }
                .disabled(!(item.kind == .table || item.kind == .view))
        }
        Menu("Import") {
            Button("From CSV...") { model.startImport(.csv, into: item) }.disabled(!model.canImportRows)
            Button("From JSON...") { model.startImport(.json, into: item) }.disabled(!model.canImportRows)
            Divider()
            Button("From SQL Dump...") { model.startImport(.sqlDump) }.disabled(!model.canImportSQL)
        }
        Divider()
        Menu("New") {
            Button(model.tableWord) { model.newTable() }.disabled(!model.canCreateTable)
            ForEach(ItemMenu.newOrder(model.newItemGroups), id: \.self) { group in
                Button(WorkspaceModel.newItemTitle(group)) { model.newItem(group: group) }
            }
            ForEach(model.newObjectGroups, id: \.self) { group in
                Button(group == "Sequences" ? "Sequence" : "Type") { model.newObject(group: group) }
            }
            Divider()
            Button("New Group...") { model.newGroup() }.disabled(!model.canGroupItems)
        }
        Menu("Copy Script As") {
            Button("Creation") { Task { await model.copyCreation(of: item) } }
                .disabled(!model.hasDefinition(item))
            Button("Drop") { model.copyScript(.drop, for: several) }.disabled(!manages)
            Button("Truncate") { model.copyScript(.truncate, for: several) }.disabled(!empties)
            Divider()
            Button("Select top 100") { model.copyScript(.selectTop100, for: several) }.disabled(!(model.managesItems && item.hasRows))
        }
        Divider()
        Button("Clone...") { model.ask(.clone, for: item) }.disabled(!(manages && one && item.kind == .table))
        if model.importsIntoTables {
            Button("Reset auto increment...") { model.ask(.resetCounter, for: item) }.disabled(!(manages && one && item.kind == .table))
        }
        Button("Truncate...") { model.ask(.truncate, for: several) }.disabled(!empties)
        Button("Delete...") { model.ask(.delete, for: several) }.disabled(!manages)
    }

    /// "New >" in TablePlus's order: views, then functions and procedures, then materialized views.
    static func newOrder(_ groups: [String]) -> [String] {
        let order = ["Views", "Functions", "Procedures", "Materialized Views"]
        return groups.sorted { (order.firstIndex(of: $0) ?? order.count) < (order.firstIndex(of: $1) ?? order.count) }
    }
}

/// The export and import windows of a workspace, apart from the main view so the compiler can check each in time.
struct TransferSheets: ViewModifier {
    @Bindable var model: WorkspaceModel

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: showsExport) {
                if let export = model.tablesExport {
                    TablesExportSheet(model: export) { model.tablesExport = nil }
                }
            }
            .sheet(isPresented: showsDump) {
                if let window = model.dumpImport {
                    SQLDumpImportSheet(model: window) { model.dumpImport = nil }
                }
            }
            .sheet(isPresented: showsGroup) {
                if let editor = model.groupEditor {
                    ItemGroupSheet(model: editor, save: { model.saveGroup() }, cancel: { model.groupEditor = nil })
                }
            }
            .sheet(isPresented: showsImport) {
                if let wizard = model.fileImport {
                    FileImportSheet(model: wizard) { model.fileImport = nil }
                }
            }
    }

    private var showsExport: Binding<Bool> {
        Binding(get: { model.tablesExport != nil }, set: { if !$0 { model.tablesExport = nil } })
    }

    private var showsDump: Binding<Bool> {
        Binding(get: { model.dumpImport != nil }, set: { if !$0 { model.dumpImport = nil } })
    }

    private var showsGroup: Binding<Bool> {
        Binding(get: { model.groupEditor != nil }, set: { if !$0 { model.groupEditor = nil } })
    }

    private var showsImport: Binding<Bool> {
        Binding(get: { model.fileImport != nil }, set: { if !$0 { model.fileImport = nil } })
    }
}
