import AppKit
import SwiftUI

/// How Open Anything compares what is typed with a name.
public enum AnythingMatcher {
    /// A lower number is a better match; `nil` is no match.
    /// `^text` matches at the start of the name, `text$` at its end; otherwise the
    /// letters only need to come in order, not next to each other.
    public static func score(_ name: String, query: String) -> Int? {
        var text = query.trimmingCharacters(in: .whitespaces).lowercased()
        let name = name.lowercased()
        if text.isEmpty { return 0 }
        let atStart = text.hasPrefix("^")
        if atStart { text.removeFirst() }
        let atEnd = text.hasSuffix("$") && text.count > 1 || text == "$"
        if atEnd { text.removeLast() }
        if text.isEmpty { return 0 }
        if atStart || atEnd {
            if atStart, atEnd { return name == text ? 0 : nil }
            if atStart { return name.hasPrefix(text) ? name.count - text.count : nil }
            return name.hasSuffix(text) ? name.count - text.count : nil
        }
        if name == text { return 0 }
        if name.hasPrefix(text) { return 1 }
        if let range = name.range(of: text) {
            return 100 + name.distance(from: name.startIndex, to: range.lowerBound)
        }
        // Letters in order: the tighter they sit together, the better.
        var position = name.startIndex
        var first: String.Index?
        var last = name.startIndex
        for letter in text {
            guard let found = name[position...].firstIndex(of: letter) else { return nil }
            if first == nil { first = found }
            last = found
            position = name.index(after: found)
        }
        return 1000 + name.distance(from: first ?? name.startIndex, to: last)
    }
}

/// An app command Open Anything can run.
public struct AnythingCommand: Equatable, Sendable {
    public let title: String
    /// As the menus write it ("⌘K"); empty for none.
    public let shortcut: String
    public let action: Selector

    public init(_ title: String, _ shortcut: String, _ action: Selector) {
        self.title = title
        self.shortcut = shortcut
        self.action = action
    }
}

extension Selector: @retroactive @unchecked Sendable {}

/// One line of Open Anything.
public struct AnythingEntry: Identifiable, Equatable, Sendable {
    public enum Target: Equatable, Sendable {
        case item(SidebarItem)
        case database(String)
        case schema(String)
        case query(SavedQuery)
        case command(AnythingCommand)
    }

    public let target: Target

    public var id: String {
        switch target {
        case .item(let item): "item/" + item.id
        case .database(let name): "database/" + name
        case .schema(let name): "schema/" + name
        case .query(let query): "query/" + query.id
        case .command(let command): "command/" + command.title
        }
    }

    public var title: String {
        switch target {
        case .item(let item): item.name
        case .database(let name), .schema(let name): name
        case .query(let query): query.name
        case .command(let command): command.title
        }
    }

    /// What kind of thing the line is, or the shortcut of a command.
    public var detail: String {
        switch target {
        case .item(let item):
            switch item.group {
            case "Tables": "Table"
            case "Views": "View"
            case "Materialized Views": "Materialized view"
            case "Functions": "Function"
            case "Procedures": "Procedure"
            case "Sequences": "Sequence"
            case "Types": "Type"
            default: item.group
            }
        case .database: "Database"
        case .schema: "Schema"
        case .query: "Saved query"
        case .command(let command): command.shortcut.isEmpty ? "Command" : command.shortcut
        }
    }

    public var symbol: String {
        switch target {
        case .item(let item):
            switch item.kind {
            case .table: "tablecells"
            case .view: "eye"
            case .function: "function"
            case .key: "key"
            case .database: "cylinder"
            case .sequence: "number"
            case .type: "textformat"
            }
        case .database: "cylinder"
        case .schema: "square.stack.3d.up"
        case .query: "star"
        case .command: "command"
        }
    }
}

extension WorkspaceModel {
    /// ⌘P: shows the field, with the commands this window can run now.
    public func openAnything(commands: [AnythingCommand]) {
        anythingCommands = commands
        anythingQuery = ""
        anythingSelection = nil
        showsAnything = true
        library?.reloadSaved()
        // The databases come a moment later; the list fills in when they arrive.
        if switchesDatabases { Task { await loadDatabases() } }
    }

    public func closeAnything() {
        showsAnything = false
    }

    /// Everything that can be found, in the order it is listed with nothing typed.
    var anythingPool: [AnythingEntry] {
        var pool = sections.flatMap(\.items).map { AnythingEntry(target: .item($0)) }
        pool += databases.filter { !$0.isCurrent }.map { AnythingEntry(target: .database($0.name)) }
        pool += schemas.filter { $0.name != currentSchema }.map { AnythingEntry(target: .schema($0.name)) }
        pool += (library?.saved ?? []).map { AnythingEntry(target: .query($0)) }
        pool += anythingCommands.map { AnythingEntry(target: .command($0)) }
        return pool
    }

    /// The lines for what is typed, best match first.
    public var anythingResults: [AnythingEntry] {
        let scored = anythingPool.enumerated().compactMap { index, entry in
            AnythingMatcher.score(entry.title, query: anythingQuery).map { (entry, $0, index) }
        }
        return scored.sorted { a, b in
            if a.1 != b.1 { return a.1 < b.1 }
            if a.1 != 0, a.0.title.count != b.0.title.count { return a.0.title.count < b.0.title.count }
            return a.2 < b.2
        }
        .prefix(60).map(\.0)
    }

    /// The picked line: the one chosen with the arrows, else the first.
    public var anythingPicked: AnythingEntry? {
        let results = anythingResults
        return results.first { $0.id == anythingSelection } ?? results.first
    }

    public func moveAnythingSelection(by step: Int) {
        let results = anythingResults
        guard !results.isEmpty else { return }
        let index = results.firstIndex { $0.id == anythingPicked?.id } ?? 0
        anythingSelection = results[min(max(index + step, 0), results.count - 1)].id
    }

    /// Tab: the typed text becomes the name of the picked line.
    public func completeAnything() {
        guard let picked = anythingPicked else { return }
        anythingQuery = picked.title
        anythingSelection = picked.id
    }

    /// Return: opens the picked line. `inNewTab` (⌘↩) opens a table in a tab of its own.
    public func openAnythingSelection(inNewTab: Bool = false) {
        guard let picked = anythingPicked else { return }
        open(picked, inNewTab: inNewTab)
    }

    public func open(_ entry: AnythingEntry, inNewTab: Bool = false) {
        showsAnything = false
        switch entry.target {
        case .item(let item):
            openItem(item, inNewTab: inNewTab)
            selectedItemID = item.id
        case .schema(let name):
            Task { await showSchema(name) }
        case .database(let name):
            if inNewTab, openBeside != nil {
                Task { await openDatabaseInNewTab(name) }
                return
            }
            Task {
                await switchDatabase(to: name)
                // A refusal (changes that wait) is shown in the database list.
                if databaseProblem != nil { showsDatabases = true }
            }
        case .query(let query):
            open(query)
        case .command(let command):
            onCommand?(command.action)
        }
    }
}

/// The field and the list of Open Anything, shown over the top of the workspace.
struct OpenAnythingView: View {
    @Bindable var model: WorkspaceModel
    let style: AppStyle
    @FocusState private var focused: Bool

    var body: some View {
        let results = model.anythingResults
        let picked = model.anythingPicked?.id
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Open anything: a table, a view, a schema, a database, a saved query, a command", text: $model.anythingQuery)
                    .textFieldStyle(.plain)
                    .font(.title3)
                    .focused($focused)
                    .onSubmit { model.openAnythingSelection() }
                    .onKeyPress(.downArrow) { model.moveAnythingSelection(by: 1); return .handled }
                    .onKeyPress(.upArrow) { model.moveAnythingSelection(by: -1); return .handled }
                    .onKeyPress(.tab) { model.completeAnything(); return .handled }
                    .onKeyPress(.escape) { model.closeAnything(); return .handled }
                    .onKeyPress(keys: ["n", "p"]) { press in
                        guard press.modifiers.contains(.control) else { return .ignored }
                        model.moveAnythingSelection(by: press.key == "n" ? 1 : -1)
                        return .handled
                    }
                    .onChange(of: model.anythingQuery) { model.anythingSelection = nil }
                    .uiID("anything.field")
            }
            .padding(.horizontal, 14)
            .frame(height: 46)
            Divider()
            if results.isEmpty {
                let text = "Nothing has \"\(model.anythingQuery)\" in its name"
                Text(text)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 60)
                    .uiID("anything.empty", text: text)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 1) {
                            ForEach(Array(results.enumerated()), id: \.element.id) { index, entry in
                                let isPicked = entry.id == picked
                                HStack(spacing: 10) {
                                    Image(systemName: entry.symbol)
                                        .frame(width: 18)
                                        .foregroundStyle(isPicked ? .white : .secondary)
                                    Text(entry.title)
                                        .lineLimit(1)
                                    Spacer(minLength: 12)
                                    Text(entry.detail)
                                        .font(.callout)
                                        .foregroundStyle(isPicked ? .white.opacity(0.85) : .secondary)
                                }
                                .foregroundStyle(isPicked ? .white : .primary)
                                .padding(.horizontal, 10)
                                .frame(height: 28)
                                .background(isPicked ? Color.accentColor : .clear, in: RoundedRectangle(cornerRadius: 6))
                                .contentShape(Rectangle())
                                .onTapGesture { model.open(entry) }
                                .id(entry.id)
                                .uiID("anything.row.\(index)", text: (isPicked ? "> " : "") + entry.title + " · " + entry.detail)
                            }
                        }
                        .padding(6)
                    }
                    .frame(height: min(CGFloat(results.count) * 29 + 12, 330))
                    .onChange(of: picked) { _, id in
                        if let id { proxy.scrollTo(id) }
                    }
                }
            }
            Divider()
            Text("↩ open   ⌘↩ open in a new tab   ⇥ complete   ^ start   $ end   esc close")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .frame(height: 26)
        }
        .frame(width: 580)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.separator))
        .shadow(color: .black.opacity(0.28), radius: 24, y: 10)
        .onAppear { focused = true }
    }
}
