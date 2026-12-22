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
        let entries = library.history(matching: model.sidebarSearch)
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
            Text(entry.sql.replacingOccurrences(of: "\n", with: " "))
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
            Button("Delete") { library.deleteHistory(entry.id) }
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
        let queries = library.saved(matching: model.sidebarSearch)
        VStack(spacing: 4) {
            if queries.isEmpty {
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
                        ForEach(queries) { query in
                            row(query)
                        }
                    }
                }
                .uiID("sidebar.queries", text: "\(queries.count)")
            }
            HStack {
                Button { model.askName(.newQuery) } label: {
                    Image(systemName: "plus")
                        .frame(width: 24, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("New Query")
                .accessibilityLabel("New Query")
                .uiID("queries.new")
                Spacer()
            }
            .padding(.bottom, 6)
        }
    }

    private func row(_ query: SavedQuery) -> some View {
        Label(query.name, systemImage: "doc.text")
            .lineLimit(1)
            .truncationMode(.middle)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(model.selectedLibraryRow == query.id ? style.accent.color.opacity(0.26) : .clear)
            )
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { model.open(query) }
            .onTapGesture { model.selectedLibraryRow = query.id }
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
                Button("Rename...") { model.askName(.rename(query)) }
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([query.url]) }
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
