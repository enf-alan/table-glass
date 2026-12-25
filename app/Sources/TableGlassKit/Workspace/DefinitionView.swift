import AppKit
import SwiftUI

/// Reads and saves how a view, function or procedure is defined.
public protocol DefinitionReading: Sendable {
    /// Whether this database writes out a definition for this kind of item.
    func hasDefinition(_ item: SidebarItem) -> Bool
    /// The definition, as a statement that could be run again.
    func definition(of item: SidebarItem) async throws -> String
    /// The statements Save would run, as text. `isNew` makes the item; otherwise it replaces `item`.
    func previewDefinition(of item: SidebarItem, text: String, isNew: Bool) throws -> [String]
    func saveDefinition(of item: SidebarItem, text: String, isNew: Bool) async throws
    /// The sections an item can be made in from a definition ("Views", "Functions", ...).
    var newItemGroups: [String] { get }
    /// What a new item of that section starts as.
    func newItemTemplate(_ group: String) -> String?
}

extension DefinitionReading {
    public func previewDefinition(of item: SidebarItem, text: String, isNew: Bool) throws -> [String] { [text] }
    public func saveDefinition(of item: SidebarItem, text: String, isNew: Bool) async throws {
        throw ConnectionFailure("This kind of database does not save definitions.")
    }
    public var newItemGroups: [String] { [] }
    public func newItemTemplate(_ group: String) -> String? { nil }
}

/// The definition of a view, function or procedure, as its tab shows and changes it.
@MainActor
@Observable
public final class DefinitionModel {
    public private(set) var item: SidebarItem
    /// The text in the editor.
    public var text = "" {
        didSet { if text != oldValue { changed() } }
    }
    public var selection = NSRange(location: 0, length: 0)
    /// Counts up when the text was set from outside the editor.
    public private(set) var textRevision = 0
    /// The text as the database has it (or, for a new item, as the tab started).
    public private(set) var savedText = ""
    /// True while the item does not exist yet: Save makes it.
    public private(set) var isNew = false
    public private(set) var error: String?
    /// Why a save was refused.
    public var problem: String?
    /// Something to know about the last save that is not a refusal.
    public var note: String?
    public private(set) var isLoading = false
    public private(set) var isSaving = false
    public private(set) var isFirstLoad = true
    /// Told when changes start or stop waiting for Save.
    @ObservationIgnored public var onPendingChanged: ((Bool) -> Void)?
    /// Told after a save; `true` when the save made a new item.
    @ObservationIgnored public var onSaved: ((Bool) async -> Void)?
    /// Asked before the statements are sent; `false` keeps them here (the connection's safe mode).
    @ObservationIgnored public var confirm: (([String]) async -> Bool)?
    @ObservationIgnored private var reader: DefinitionReading
    /// Goes on over a new connection, with the text as it is.
    func use(_ reader: DefinitionReading) { self.reader = reader }
    @ObservationIgnored private var attempt = 0
    @ObservationIgnored private var wasPending = false

    public init(item: SidebarItem, reader: DefinitionReading) {
        self.item = item
        self.reader = reader
    }

    /// An item that is still to be made, in this section of the list.
    public init(newIn group: String, schema: String?, template: String, reader: DefinitionReading) {
        item = SidebarItem(name: "", kind: group.hasSuffix("Views") ? .view : .function, group: group, schema: schema)
        self.reader = reader
        isNew = true
        isFirstLoad = false
        // The saved text first: the text's observer must not count the template as a change.
        savedText = template
        text = template
        selection = NSRange(location: 0, length: 0)
        wasPending = false
    }

    /// "View", "Materialized view", "Function" or "Procedure".
    public var kindName: String {
        switch item.group {
        case "Views": "View"
        case "Materialized Views": "Materialized view"
        case "Procedures": "Procedure"
        default: "Function"
        }
    }

    public var hasChanges: Bool { text != savedText }
    /// A new item can be saved as it stands; an old one when its text changed.
    public var canSave: Bool { !isSaving && !isFirstLoad && error == nil && (isNew || hasChanges) }

    private func changed() {
        problem = nil
        if hasChanges { note = nil }
        let pending = hasChanges
        if pending != wasPending {
            wasPending = pending
            onPendingChanged?(pending)
        }
    }

    private func show(_ read: String) {
        savedText = read
        text = read
        textRevision += 1
        selection = NSRange(location: 0, length: 0)
        changed()
    }

    public func load() async {
        if isNew { return }
        attempt += 1
        let mine = attempt
        isLoading = true
        defer { if mine == attempt { isLoading = false } }
        do {
            let read = try await reader.definition(of: item)
            guard mine == attempt else { return }
            show(read)
            error = nil
        } catch {
            guard mine == attempt else { return }
            self.error = error.localizedDescription
        }
        isFirstLoad = false
    }

    /// Reads the definition again. Changes that wait are kept safe: it asks to save or discard them first.
    public func reload() async {
        if isNew { return }
        if hasChanges {
            problem = "Save or discard the changes before reading the definition again."
            return
        }
        problem = nil
        await load()
    }

    public func discard() {
        guard hasChanges else { return }
        show(savedText)
        problem = nil
    }

    /// The new item now exists under this entry of the list.
    public func became(_ made: SidebarItem) {
        item = made
        isNew = false
    }

    /// "Save" (⌘S): makes the item, or puts the changed definition in place of the old one.
    public func save() async {
        guard canSave else { return }
        let wasNew = isNew
        let statements: [String]
        do {
            // Written out first, so wrong input is named before anything runs.
            statements = try reader.previewDefinition(of: item, text: text, isNew: wasNew)
        } catch {
            problem = error.localizedDescription
            return
        }
        isSaving = true
        defer { isSaving = false }
        if let confirm, !(await confirm(statements)) { return }
        do {
            try await reader.saveDefinition(of: item, text: text, isNew: wasNew)
        } catch {
            problem = error.localizedDescription
            return
        }
        problem = nil
        note = nil
        // What was saved is what the database has now; its own wording is read below.
        savedText = text
        changed()
        await onSaved?(wasNew)
        // The database's own wording of what was saved.
        if !isNew { await load() }
    }
}

extension WorkspaceModel {
    var definitionReader: DefinitionReading? { backend as? DefinitionReading }

    /// Whether "Copy Script As > Creation" has something to copy for this item.
    public func hasDefinition(_ item: SidebarItem) -> Bool {
        definitionReader?.hasDefinition(item) == true
    }

    /// The definition of the tab in front, when that tab shows a function or procedure.
    public var currentDefinition: DefinitionModel? {
        if let grid = currentGrid, grid.showsDefinition { return grid.viewDefinition }
        return selectedTabID.flatMap { definitions[$0] }
    }

    /// Puts the item's CREATE statement on the clipboard.
    public func copyCreation(of item: SidebarItem) async {
        guard let reader = definitionReader else { return }
        do {
            let text = try await reader.definition(of: item)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            copiedScript = text
        } catch {
            itemProblem = error.localizedDescription
        }
    }

    /// Opens the definition in a SQL editor, where it can be changed and run.
    public func editDefinition(_ definition: DefinitionModel) {
        guard !definition.text.isEmpty else { return }
        _ = openQuery(text: definition.text)
    }

    /// The sections "New >" can make an item in from a definition: "Views", "Functions", ...
    public var newItemGroups: [String] {
        link == .connected ? definitionReader?.newItemGroups ?? [] : []
    }

    /// What "New >" calls an item of that section.
    public static func newItemTitle(_ group: String) -> String {
        switch group {
        case "Views": "View"
        case "Materialized Views": "Materialized View"
        case "Procedures": "Procedure"
        default: "Function"
        }
    }

    /// Opens a tab with a definition to fill in; Save there makes the item.
    public func newItem(group: String) {
        guard link == .connected, let reader = definitionReader, let template = reader.newItemTemplate(group) else { return }
        // In the schema the list shows.
        let schema = currentSchema
        let definition = DefinitionModel(newIn: group, schema: schema, template: template, reader: reader)
        let tab = newTab(.definition(title: "New " + Self.newItemTitle(group)))
        definitions[tab] = definition
        wire(definition, tab: tab)
    }

    /// Opens the definition of a view in a tab of its own, to read and change it.
    public func openDefinition(of item: SidebarItem) {
        if let open = tabs.first(where: { $0.kind == .definition(title: item.name) && definitions[$0.id]?.item.id == item.id }) {
            select(open.id)
            return
        }
        guard let reader = definitionReader, reader.hasDefinition(item) else { return }
        let tab = newTab(.definition(title: item.name))
        let definition = DefinitionModel(item: item, reader: reader)
        definitions[tab] = definition
        wire(definition, tab: tab)
    }

    /// Ties a definition to its tab: the dot for waiting changes, the safe mode question, what follows a save.
    /// `onReplaced` takes over when the definition sits under a view's own tab and now names another view.
    func wire(_ definition: DefinitionModel, tab: UUID, onReplaced: ((SidebarItem) -> Void)? = nil, onSame: (() -> Void)? = nil) {
        definition.confirm = { [weak self] statements in await self?.confirmSending(statements) ?? true }
        definition.onPendingChanged = { [weak self] pending in
            guard let self, let index = self.tabs.firstIndex(where: { $0.id == tab }) else { return }
            self.tabs[index].hasPendingChanges = pending
        }
        definition.onSaved = { [weak self, weak definition] wasNew in
            guard let self, let definition else { return }
            // The item that is in the list now and was not there before is the one just made.
            let old = definition.item
            let before = Set(self.sections.flatMap(\.items).map(\.id))
            await self.reloadItems()
            let now = self.sections.flatMap(\.items)
            let fresh = now.filter { !before.contains($0.id) }
            let made = fresh.first(where: { $0.group == old.group }) ?? fresh.first
            if !wasNew {
                guard let made else {
                    self.log("-- Saved the definition of \(old.name)")
                    onSame?()
                    return
                }
                // The text named another item than the one in the tab.
                if now.contains(where: { $0.id == old.id }) {
                    self.log("-- Created \(made.name); \(old.name) is as it was")
                    definition.note = "The text names \(made.name), so that was created. \(old.name) is as it was and is shown here."
                    return
                }
                self.log("-- Saved \(old.name) as \(made.name)")
            }
            guard let made else {
                self.log("-- Ran the definition; no new item appeared in the list")
                return
            }
            if wasNew { self.log("-- Created \(made.name)") }
            if let onReplaced {
                onReplaced(made)
                return
            }
            definition.became(made)
            if let index = self.tabs.firstIndex(where: { $0.id == tab }) {
                self.tabs[index].kind = .definition(title: made.name)
                self.tabs[index].hasPendingChanges = false
            }
        }
    }
}

/// The tab of a view, function or procedure: its name and its definition, to read, change and save.
struct DefinitionView: View {
    @Bindable var model: DefinitionModel
    /// `nil` where the definition is shown under the tab of its view.
    let workspace: WorkspaceModel?
    let style: AppStyle

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text("Name")
                    .foregroundStyle(style.secondary)
                Text(model.isNew ? "Not saved yet" : model.item.name)
                    .fontWeight(.medium)
                    .foregroundStyle(model.isNew ? style.secondary : style.foreground.color)
                    .textSelection(.enabled)
                    .uiID("definition.name", text: model.item.name)
                Text(model.kindName)
                    .font(.caption)
                    .foregroundStyle(style.secondary)
                    .uiID("definition.kind", text: model.kindName)
                if model.hasChanges || model.isNew {
                    let hint = model.isNew ? "⌘S creates it" : "Changed · ⌘S saves"
                    Text(hint)
                        .font(.callout)
                        .foregroundStyle(style[.warning])
                        .uiID("definition.pending", text: hint)
                }
                Spacer()
                if (model.isLoading && !model.isFirstLoad) || model.isSaving {
                    ProgressView().controlSize(.small)
                }
                Button("Save") { Task { await model.save() } }
                    .disabled(!model.canSave)
                    .help(model.isNew ? "Create it (⌘S)" : "Save the changed definition (⌘S)")
                    .uiID("definition.save")
                if let workspace {
                    Button("Open in SQL Editor") { workspace.editDefinition(model) }
                        .disabled(model.text.isEmpty)
                        .help("Open the definition in an editor tab, to run it as a query")
                        .uiID("definition.edit")
                }
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(model.text, forType: .string)
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                .disabled(model.text.isEmpty)
                .help("Copy")
                .accessibilityLabel("Copy")
                .uiID("definition.copy")
                Button { Task { await model.reload() } } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(model.isNew)
                .help("Refresh")
                .accessibilityLabel("Refresh")
                .uiID("definition.reload")
            }
            .controlSize(.small)
            .padding(.horizontal, 10)
            .frame(height: 34)
            Divider()
            content
        }
        .task(id: ObjectIdentifier(model)) {
            if model.isFirstLoad { await model.load() }
        }
    }

    @ViewBuilder private var content: some View {
        if model.isFirstLoad {
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let error = model.error {
            VStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 30, weight: .light))
                    .foregroundStyle(style[.failure])
                Text("The definition of \(model.item.name) could not be read")
                    .font(.headline)
                Text(error)
                    .font(.callout)
                    .foregroundStyle(style.secondary)
                    .multilineTextAlignment(.center)
                    .textSelection(.enabled)
                    .frame(maxWidth: 520)
                    .uiID("definition.failure", text: error)
                Button("Try again") { Task { await model.load() } }
                    .uiID("definition.retry")
            }
            .padding(30)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ZStack(alignment: .bottom) {
                SQLTextView(
                    text: $model.text, selection: $model.selection, style: style, backslashEscapes: false, revision: model.textRevision,
                    fontSize: EditorSettings.shared.fontSize, fonts: .chosen, wrapLines: false, catalog: { workspace?.completionCatalog ?? CompletionCatalog() },
                    identifier: "definition.editor"
                )
                .uiID("definition.text", text: model.text)
                if let problem = model.problem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(style[.failure])
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(8)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                        .padding(.horizontal, 20)
                        .padding(.bottom, 12)
                        .onTapGesture { model.problem = nil }
                        .uiID("definition.problem", text: problem)
                } else if let note = model.note {
                    Label(note, systemImage: "info.circle")
                        .font(.callout)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(8)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                        .padding(.horizontal, 20)
                        .padding(.bottom, 12)
                        .onTapGesture { model.note = nil }
                        .uiID("definition.note", text: note)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}
