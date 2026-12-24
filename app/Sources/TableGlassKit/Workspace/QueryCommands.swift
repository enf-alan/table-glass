import AppKit
import SwiftUI

/// The "Edit/Rename..." window of a saved query.
@MainActor
@Observable
public final class QueryEditorModel: Identifiable {
    public nonisolated let id = UUID()
    public let query: SavedQuery
    public var name: String
    public var text: String
    public var words: String
    public var suggests: Bool
    public var selection = NSRange(location: 0, length: 0)
    public var problem: String?

    init(query: SavedQuery, text: String, keywords: QueryKeywords) {
        self.query = query
        self.text = text
        name = query.name
        words = keywords.words
        suggests = keywords.suggests
    }
}

/// The open file of an editor is not as the editor left it.
public struct FileQuestion: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case changed(String)
        case missing
    }
    public let tab: UUID
    public let file: URL
    public let kind: Kind
}

extension WorkspaceModel {
    // MARK: The Edit/Rename window

    public func edit(_ query: SavedQuery) {
        guard let library, let text = text(of: query) else { return }
        queryEditor = QueryEditorModel(query: query, text: text, keywords: library.keywords(of: query.url))
    }

    public func finishQueryEditor() {
        guard let editor = queryEditor, let library else { return }
        do {
            let made = try library.rename(editor.query, to: editor.name)
            let open = queries.values.first { $0.fileURL?.standardizedFileURL == editor.query.url.standardizedFileURL }
            open?.fileMoved(to: made.url)
            try Data(editor.text.utf8).write(to: made.url, options: .atomic)
            library.setKeywords(QueryKeywords(words: editor.words.trimmingCharacters(in: .whitespaces), suggests: editor.suggests), of: made.url)
            library.reloadSaved()
            // An editor with changes of its own keeps them; it asks when it is shown next.
            if let open, !open.hasUnsavedChanges { open.attach(made.url, text: editor.text) }
            queryEditor = nil
        } catch {
            editor.problem = error.localizedDescription
        }
    }

    // MARK: Folders

    public func toggleQueryFolder(_ folder: QueryFolder) {
        if openQueryFolders.remove(folder.id) == nil { openQueryFolders.insert(folder.id) }
    }

    /// Editors that show a file of a moved query or folder follow it.
    private func filesMoved(from old: URL, to new: URL) {
        for query in queries.values {
            guard let path = query.fileURL?.standardizedFileURL.path else { continue }
            if path == old.path { query.fileMoved(to: new) }
            if path.hasPrefix(old.path + "/") { query.fileMoved(to: URL(fileURLWithPath: new.path + path.dropFirst(old.path.count))) }
        }
        openQueryFolders = Set(openQueryFolders.map { $0 == old.path || $0.hasPrefix(old.path + "/") ? new.path + $0.dropFirst(old.path.count) : $0 })
    }

    public func rename(_ folder: QueryFolder, to name: String) throws {
        guard let library else { return }
        filesMoved(from: folder.url, to: try library.rename(folder, to: name))
    }

    /// Dragged onto a folder, or "Move to"; `nil` is the top of the list.
    public func moveQuery(_ file: URL, into folder: QueryFolder?) {
        guard let library else { return }
        do {
            filesMoved(from: file, to: try library.move(file, into: folder?.url))
            if let folder { openQueryFolders.insert(folder.id) }
        } catch {
            libraryProblem = error.localizedDescription
        }
    }

    public func delete(_ folder: QueryFolder) {
        folderToDelete = nil
        do {
            try library?.delete(folder)
        } catch {
            libraryProblem = error.localizedDescription
        }
    }

    public func addSharedFolder() {
        Task {
            guard let url = await choosePanel(.folder) else { return }
            do { try library?.addShared(url) } catch { libraryProblem = error.localizedDescription }
        }
    }

    public func importQueries(into folder: QueryFolder?) {
        Task {
            guard let url = await choosePanel(.open(["sql"])) else { return }
            do {
                try library?.importQueries([url], into: folder?.url)
                if let folder { openQueryFolders.insert(folder.id) }
            } catch { libraryProblem = error.localizedDescription }
        }
    }

    // MARK: History

    public func importHistory() {
        Task {
            guard let url = await choosePanel(.open(["sql", "jsonl", "json"])) else { return }
            do {
                let count = try library?.importHistory(url) ?? 0
                log("-- Imported \(count) history \(count == 1 ? "entry" : "entries") from \(url.lastPathComponent)")
            } catch { libraryProblem = error.localizedDescription }
        }
    }

    public func saveAs(_ entry: HistoryEntry) {
        Task {
            guard let url = await choosePanel(.save("Query.sql")) else { return }
            do { try Data(entry.sql.utf8).write(to: url, options: .atomic) } catch {
                libraryProblem = "\(url.lastPathComponent) could not be saved: \(error.localizedDescription)"
            }
        }
    }

    /// "Keep History": asks first when entries would go.
    public func chooseKeep(_ keep: HistoryKeep) {
        guard let library else { return }
        if let limit = keep.limit(), library.countOlder(than: limit) > 0 {
            keepToConfirm = HistoryPrune(keep: keep, limit: limit, count: library.countOlder(than: limit), remembers: true)
        } else {
            library.settings.keep = keep
        }
    }

    public func askClearOlder(than keep: HistoryKeep) {
        guard let library, let limit = keep.limit() else { return }
        let count = library.countOlder(than: limit)
        if count == 0 {
            libraryProblem = "No entry of the history is older than \(keep.label)."
        } else {
            keepToConfirm = HistoryPrune(keep: keep, limit: limit, count: count, remembers: false)
        }
    }

    public func finishPrune() {
        guard let prune = keepToConfirm else { return }
        keepToConfirm = nil
        do {
            try library?.moveToTrash(olderThan: prune.limit)
            if prune.remembers { library?.settings.keep = prune.keep }
        } catch {
            libraryProblem = error.localizedDescription
        }
    }

    /// When the workspace opens: what is older than the chosen time goes, and a large history is asked about.
    func checkHistory() {
        guard let library else { return }
        if let limit = library.settings.keep.limit() {
            do { try library.moveToTrash(olderThan: limit) } catch { libraryProblem = error.localizedDescription }
        }
        if library.settings.keep == .forever, !library.settings.keepsLarge, library.history.count > QueryLibrary.largeHistory {
            asksLargeHistory = true
        }
    }

    /// A commit of the grid, for the history: its statements, and the values from before when that is wanted.
    func recordCommit(_ statements: [String], originals: [String]) {
        for statement in statements { logStatement(statement, outcome: "committed", kind: .query) }
        guard runsSQL, let library else { return }
        let wanted = library.settings.logsOriginals ? originals : []
        library.record((statements + wanted).joined(separator: "\n"))
    }

    // MARK: Files of the editors

    /// Writes the file of the editor by itself, when that is switched on. A file that was changed
    /// elsewhere is left alone.
    func autoSave(_ query: QueryTabModel) {
        guard let library, library.settings.autoSaves, query.hasUnsavedChanges, query.fileOnDisk == .same else { return }
        save(query, to: nil)
        if !library.settings.toldAutoSave { showsAutoSaveNotice = true }
    }

    /// Looks whether the file of the editor in front was changed or removed by another program.
    public func checkFile() {
        guard fileQuestion == nil, let tab = selectedTabID, let query = queries[tab], let file = query.fileURL else { return }
        switch query.fileOnDisk {
        case .same: break
        case .changed(let text): fileQuestion = FileQuestion(tab: tab, file: file, kind: .changed(text))
        case .missing: fileQuestion = FileQuestion(tab: tab, file: file, kind: .missing)
        }
    }

    /// `keepsMine`: the text of the editor is written to the file. Otherwise the text of the file is shown, or,
    /// when there is no file any more, the editor goes on without one.
    public func answerFileQuestion(keepsMine: Bool) {
        guard let question = fileQuestion else { return }
        fileQuestion = nil
        guard let query = queries[question.tab] else { return }
        if keepsMine {
            save(query, to: nil)
        } else if case .changed(let text) = question.kind {
            query.attach(question.file, text: text)
        } else {
            query.detach()
        }
    }
}

public struct HistoryPrune: Equatable, Sendable {
    public let keep: HistoryKeep
    public let limit: Date
    public let count: Int
    /// Also from now on ("Keep History").
    public let remembers: Bool
}

/// The files opened last, newest first (File > Open Recent).
@MainActor
public final class RecentFiles {
    public static var shared = RecentFiles(folder: QueryLibrary.standardFolder())
    static let limit = 10
    private let file: URL
    public private(set) var urls: [URL]

    public init(folder: URL) {
        file = folder.appendingPathComponent("recent-files.json")
        let paths = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? []
        urls = paths.map { URL(fileURLWithPath: $0) }
    }

    public func add(_ url: URL) {
        let url = url.standardizedFileURL
        urls = Array(([url] + urls.filter { $0 != url }).prefix(Self.limit))
        write()
    }

    public func clear() {
        urls = []
        write()
    }

    private func write() {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(urls.map(\.path)) { try? data.write(to: file, options: .atomic) }
    }
}

/// Which file panel to show.
enum FilePanel {
    case folder
    case open([String])
    case save(String)
}

@MainActor
func choosePanel(_ kind: FilePanel) async -> URL? {
    #if DEBUG
    if let url = DebugDriver.panelURL() { return url }
    #endif
    let panel: NSSavePanel
    switch kind {
    case .save(let name):
        panel = NSSavePanel()
        panel.nameFieldStringValue = name
    case .folder:
        let open = NSOpenPanel()
        open.canChooseDirectories = true
        open.canChooseFiles = false
        open.prompt = "Add"
        panel = open
    case .open(let extensions):
        let open = NSOpenPanel()
        open.allowedContentTypes = extensions.compactMap { .init(filenameExtension: $0) }
        panel = open
    }
    return await panel.begin() == .OK ? panel.url : nil
}

struct QueryEditorSheet: View {
    @Bindable var model: WorkspaceModel
    @Bindable var editor: QueryEditorModel
    let style: AppStyle

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 8) {
                GridRow {
                    Text("Name:").gridColumnAlignment(.trailing)
                    TextField("", text: $editor.name).uiID("queryEditor.name")
                }
                GridRow {
                    Text("Keywords:")
                    HStack {
                        TextField("", text: $editor.words, prompt: Text("Words with a space or a comma between them"))
                            .uiID("queryEditor.keywords")
                        Toggle("Use for auto suggestion", isOn: $editor.suggests)
                            .fixedSize()
                            .help("Typing a keyword in an editor offers this query.")
                            .uiID("queryEditor.suggests")
                    }
                }
            }
            .textFieldStyle(.roundedBorder)
            SQLTextView(
                text: $editor.text, selection: $editor.selection, style: style, backslashEscapes: false, sql: model.runsSQL,
                fontSize: EditorSettings.shared.fontSize, fonts: .chosen, identifier: "queryEditor.text"
            )
            .background(style.background.color, in: RoundedRectangle(cornerRadius: 8))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            if let problem = editor.problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(style[.failure])
                    .uiID("queryEditor.problem", text: problem)
            }
            HStack {
                Spacer()
                Button("Cancel") { model.queryEditor = nil }
                    .keyboardShortcut(.cancelAction)
                    .uiID("queryEditor.cancel")
                Button("Save") { model.finishQueryEditor() }
                    .keyboardShortcut("s")
                    .buttonStyle(.borderedProminent)
                    .help("Save (⌘S)")
                    .uiID("queryEditor.save")
            }
        }
        .padding(18)
        .frame(minWidth: 560, idealWidth: 660, minHeight: 380, idealHeight: 460)
    }
}

/// The questions about files, folders and the history.
struct LibraryDialogs: ViewModifier {
    @Bindable var model: WorkspaceModel
    let style: AppStyle

    private func shown<T>(_ path: ReferenceWritableKeyPath<WorkspaceModel, T?>) -> Binding<Bool> {
        Binding(get: { model[keyPath: path] != nil }, set: { if !$0 { model[keyPath: path] = nil } })
    }

    private func entries(_ count: Int) -> String { "\(count.formatted()) \(count == 1 ? "entry" : "entries")" }

    func body(content: Content) -> some View {
        content
            .sheet(item: $model.queryEditor) { QueryEditorSheet(model: model, editor: $0, style: style) }
            .background { folderAlert }
            .background { pruneAlert }
            .background { largeAlert }
            .background { fileAlert }
            .background {
                Color.clear.alert("Queries are now saved automatically", isPresented: $model.showsAutoSaveNotice) {
                    Button("OK") { model.library?.settings.toldAutoSave = true }
                    Button("Turn Off") { model.library?.settings.autoSaves = false }
                } message: {
                    Text("The file of a query is written after you run it, lay it out or close its tab. You can change this in the + menu of the Queries list or in the settings of the editor.")
                }
            }
    }

    private var folderAlert: some View {
        let folder = model.folderToDelete
        return Color.clear.alert(folder?.isShared == true ? "Remove \"\(folder?.name ?? "")\" from the list?" : "Delete the folder \"\(folder?.name ?? "")\"?", isPresented: shown(\.folderToDelete)) {
            Button("Cancel", role: .cancel) {}
            Button(folder?.isShared == true ? "Remove" : "Delete", role: .destructive) { if let folder { model.delete(folder) } }
        } message: {
            let count = folder.flatMap { model.library?.count(in: $0) } ?? 0
            let queries = "\(count) saved \(count == 1 ? "query" : "queries")"
            Text(folder?.isShared == true
                ? "\(folder?.url.path ?? "")\n\(queries). The folder and its files stay on the disk."
                : "\(queries). The folder is moved to the Trash with everything in it.")
        }
    }

    private var pruneAlert: some View {
        let prune = model.keepToConfirm
        return Color.clear.alert("Move \(entries(prune?.count ?? 0)) to the Trash?", isPresented: shown(\.keepToConfirm)) {
            Button("Cancel", role: .cancel) {}
            Button("Move to Trash", role: .destructive) { model.finishPrune() }
        } message: {
            Text("The history of \"\(model.connection.title)\" from before \(prune?.limit.formatted(date: .long, time: .omitted) ?? "") goes to the Trash as one file."
                + (prune?.remembers == true ? " From now on, older entries of every connection go there when it is opened." : ""))
        }
    }

    private var largeAlert: some View {
        Color.clear.alert("The history has grown large", isPresented: $model.asksLargeHistory) {
            Button("Keep 1 year (advised)") { model.chooseKeep(.oneYear) }
            Button("Keep 2 years") { model.chooseKeep(.twoYears) }
            Button("Keep 3 years") { model.chooseKeep(.threeYears) }
            Button("Keep everything") { model.library?.settings.keepsLarge = true }
            Button("Not Now", role: .cancel) {}
        } message: {
            Text("\"\(model.connection.title)\" has \(entries(model.library?.history.count ?? 0)). How long should the history of every connection be kept?")
        }
    }

    private var fileAlert: some View {
        let question = model.fileQuestion
        let missing = question?.kind == .missing
        return Color.clear.alert("\"\(question?.file.lastPathComponent ?? "")\" was \(missing ? "deleted or moved" : "changed") outside TableGlass", isPresented: shown(\.fileQuestion)) {
            if missing {
                Button("Save Again") { model.answerFileQuestion(keepsMine: true) }
                Button("Don't Save", role: .cancel) { model.answerFileQuestion(keepsMine: false) }
            } else {
                Button("Load Again") { model.answerFileQuestion(keepsMine: false) }
                Button("Overwrite", role: .destructive) { model.answerFileQuestion(keepsMine: true) }
            }
        } message: {
            Text((question?.file.path ?? "") + "\n" + (missing
                ? "Save the text of the editor to this place again?"
                : "Load the file again, and lose what was typed since the last save, or overwrite the file with the text of the editor?"))
        }
    }
}
