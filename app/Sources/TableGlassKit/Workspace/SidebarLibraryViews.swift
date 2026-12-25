import AppKit
import SwiftUI

/// The History list of the left sidebar: the statements run from the editor, newest first.
struct HistoryList: View {
    @Bindable var model: WorkspaceModel
    let library: QueryLibrary
    let style: AppStyle

    private static let time: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()

    var body: some View {
        VStack(spacing: 4) {
            list
            HStack {
                if let app = model.settings, !app.showsStrip { StripFoldButton(settings: app) }
                Spacer()
                Menu {
                    Toggle("Log original values when updating or deleting data", isOn: Bindable(library.settings).logsOriginals)
                    Picker("Keep History", selection: Binding(get: { library.settings.keep }, set: { model.chooseKeep($0) })) {
                        ForEach(HistoryKeep.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    clearOlder
                    Divider()
                    Button("Import...") { model.importHistory() }
                } label: {
                    Image(systemName: "gearshape")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("History settings")
                .accessibilityLabel("History settings")
                .uiID("history.settings")
            }
            .padding(.bottom, 8)
        }
    }

    private var clearOlder: some View {
        Menu("Clear History Older Than") {
            ForEach(HistoryKeep.allCases.filter { $0 != .forever }, id: \.self) { age in
                Button(age.label + "...") { model.askClearOlder(than: age) }
            }
        }
    }

    @ViewBuilder
    private var list: some View {
        let entries = library.history(matching: model.sidebarFilter)
        if entries.isEmpty {
            if library.history.isEmpty {
                Placeholder(symbol: "clock", title: "No history yet", text: "Every query you run in the SQL editor is listed here.", style: style)
            } else {
                Placeholder(symbol: "magnifyingglass", title: "No match", text: "No query in the history has \"\(model.sidebarSearch)\" in it.", style: style)
            }
        } else {
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(Array(entries.enumerated()), id: \.element.id) { position, entry in
                        row(entry, position: position)
                    }
                }
                .padding(.bottom, 8)
            }
            .uiID("sidebar.history", text: "\(entries.count)")
        }
    }

    private func row(_ entry: HistoryEntry, position: Int) -> some View {
        let id = entry.id.uuidString
        return VStack(alignment: .leading, spacing: 2) {
            Text(SQLScanner.oneLine(entry.sql))
                .font(.system(size: 12, design: .monospaced))
                .lineLimit(2)
                .truncationMode(.tail)
            Text(Self.time.string(from: entry.time))
                .font(.caption)
                .foregroundStyle(style.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(model.selectedLibraryRow == id ? style.accent.color.opacity(0.26) : .clear)
        )
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { model.openQuery(text: entry.sql) }
        .onTapGesture { model.selectedLibraryRow = id }
        .help(entry.sql)
        .uiID("history.\(position + 1)", text: entry.sql)
        .contextMenu {
            Button("Run") { model.runInNewTab(entry.sql) }
            Button("Copy") { copy(entry.sql) }
            Divider()
            Button("Insert into SQL Editor") { model.insertIntoEditor(entry.sql) }
            Button("Open in New Tab") { model.openQuery(text: entry.sql) }
            Button("Add to Queries...") { model.askName(.addText(entry.sql)) }
            Divider()
            Button("Save As...") { model.saveAs(entry) }
            Button("Import...") { model.importHistory() }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([library.historyFile]) }
            Divider()
            Button("Delete") { library.deleteHistory(entry.id) }
            clearOlder
            Button("Clear all History...") { model.clearHistoryToConfirm = true }
        }
    }
}

/// The Queries list of the left sidebar: the saved queries, files in the queries folder.
struct SavedQueryList: View {
    @Bindable var model: WorkspaceModel
    let library: QueryLibrary
    let style: AppStyle

    var body: some View {
        let lines = library.lines(matching: model.sidebarFilter, open: model.openQueryFolders)
        VStack(spacing: 4) {
            if lines.isEmpty {
                if library.saved.isEmpty {
                    Placeholder(
                        symbol: "star", title: "No saved queries",
                        text: "Save the text of an editor with \"Add to Queries\" in the menu next to the run button, or make a new one with the + button below.",
                        style: style
                    )
                } else {
                    Placeholder(symbol: "magnifyingglass", title: "No match", text: "No saved query has \"\(model.sidebarSearch)\" in its name.", style: style)
                }
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(lines) { line in
                            Group {
                                switch line.kind {
                                case .folder(let folder, let isOpen): row(folder, isOpen: isOpen)
                                case .query(let query): row(query)
                                }
                            }
                            .padding(.leading, CGFloat(line.depth) * 14)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .top)
                }
                // Dropped beside the folders: to the top of the list.
                .dropDestination(for: URL.self) { urls, _ in _ = drop(urls, into: nil) }
                .contextMenu { newMenu(in: nil) }
                .uiID("sidebar.queries", text: "\(library.saved.count)")
            }
            HStack {
                if let app = model.settings, !app.showsStrip { StripFoldButton(settings: app) }
                Menu {
                    newItems(in: nil)
                    Divider()
                    Picker("Sort by", selection: Bindable(library.settings).querySort) {
                        ForEach(QuerySort.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    Menu("Settings") {
                        Toggle("Auto save Queries", isOn: Bindable(library.settings).autoSaves)
                    }
                } label: {
                    Image(systemName: "plus")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("New query or folder, and how the list is sorted")
                .accessibilityLabel("Add")
                .uiID("queries.new")
                Spacer()
            }
            .padding(.bottom, 8)
        }
    }

    private func drop(_ urls: [URL], into folder: QueryFolder?) -> Bool {
        // Only what is in the list is moved; a file from the Finder is left where it is.
        let known = urls.map(\.standardizedFileURL).filter { url in library.saved.contains { $0.url.path == url.path } }
        for url in known { model.moveQuery(URL(fileURLWithPath: url.path), into: folder) }
        return !known.isEmpty
    }

    @ViewBuilder
    private func newItems(in folder: QueryFolder?) -> some View {
        Button("New File...") { model.askName(folder.map { .newQueryIn($0) } ?? .newQuery) }
        Button("New Folder...") { model.askName(.newFolder(folder)) }
        Button("Add a shared Folder to Queries...") { model.addSharedFolder() }
    }

    private func newMenu(in folder: QueryFolder?) -> some View {
        Group {
            Menu("New") {
                Button("File...") { model.askName(folder.map { .newQueryIn($0) } ?? .newQuery) }
                Button("Folder...") { model.askName(.newFolder(folder)) }
                Button("Add a shared Folder to Queries...") { model.addSharedFolder() }
            }
            Button("Import...") { model.importQueries(into: folder) }
        }
    }

    private func background(_ id: String) -> some View {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(model.selectedLibraryRow == id ? style.accent.color.opacity(0.26) : .clear)
    }

    private func row(_ folder: QueryFolder, isOpen: Bool) -> some View {
        HStack(spacing: 4) {
            Image(systemName: isOpen ? "chevron.down" : "chevron.right")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(style.secondary)
                .frame(width: 12)
            Label(folder.name, systemImage: folder.isShared ? "folder.badge.person.crop" : "folder")
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(background(folder.id))
        .contentShape(Rectangle())
        .onTapGesture {
            model.selectedLibraryRow = folder.id
            model.toggleQueryFolder(folder)
        }
        .dropDestination(for: URL.self) { urls, _ in _ = drop(urls, into: folder) }
        .help(folder.url.path)
        .uiID("folder.\(folder.name)", text: isOpen ? "open" : "closed")
        .contextMenu {
            newMenu(in: folder)
            Divider()
            if !folder.isShared { Button("Rename...") { model.askName(.renameFolder(folder)) } }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([folder.url]) }
            Divider()
            Button(folder.isShared ? "Remove from Queries..." : "Delete...") { model.folderToDelete = folder }
        }
    }

    private func row(_ query: SavedQuery) -> some View {
        Label(query.name, systemImage: "doc.text")
            .lineLimit(1)
            .truncationMode(.middle)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 24)
            .padding(.trailing, 8)
            .padding(.vertical, 5)
            .background(background(query.id))
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { model.open(query) }
            .onTapGesture { model.selectedLibraryRow = query.id }
            .draggable(query.url)
            .uiID("saved.\(query.name)")
            .contextMenu {
                Button("Run") {
                    if let text = model.text(of: query) { model.runInNewTab(text) }
                }
                Button("Copy") {
                    if let text = model.text(of: query) { copy(text) }
                }
                Divider()
                Button("Open file in Tab") { model.open(query) }
                Button("Insert into SQL Editor") {
                    if let text = model.text(of: query) { model.insertIntoEditor(text) }
                }
                Button("Edit/Rename...") { model.edit(query) }
                Menu("Move to") {
                    Button("Queries") { model.moveQuery(query.url, into: nil) }
                    ForEach(library.allFolders) { folder in
                        Button(folder.name) { model.moveQuery(query.url, into: folder) }
                    }
                }
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([query.url]) }
                Divider()
                newMenu(in: library.folder(of: query))
                Divider()
                Button("Delete...") { model.deleteToConfirm = query }
            }
    }
}

@MainActor
private func copy(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}
