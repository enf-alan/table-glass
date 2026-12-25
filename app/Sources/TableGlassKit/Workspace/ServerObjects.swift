import AppKit
import SwiftUI

/// A sequence as its tab shows it. The numbers are kept as typed; they are read when the change is sent.
public struct SequenceFields: Equatable, Sendable {
    public var name = "new_sequence"
    public var owner = ""
    public var comment = ""
    public var dataType = "bigint"
    /// Empty while no value was given out yet.
    public var current = ""
    public var minimum = "1"
    public var maximum = "9223372036854775807"
    public var start = "1"
    public var increment = "1"
    public var cache = "1"
    public var cycles = false
    /// The columns that take their values from it.
    public var usedBy: [String] = []

    public init() {}
}

/// A user defined type as its tab shows it.
public struct TypeFields: Equatable, Sendable {
    public enum Kind: String, CaseIterable, Sendable {
        case enumeration = "Enum"
        case composite = "Composite"
        case domain = "Domain"
        case range = "Range"
    }

    /// A value of an enum, an attribute of a composite type or a check of a domain.
    public struct Entry: Identifiable, Equatable, Sendable {
        public let id: UUID
        public var name: String
        public var detail: String
        /// The name in the database; `nil` for a new one.
        public let original: String?

        public init(name: String, detail: String = "", original: String? = nil) {
            id = UUID()
            self.name = name
            self.detail = detail
            self.original = original
        }
    }

    public var name = "new_type"
    public var kind = Kind.enumeration
    public var owner = ""
    public var comment = ""
    public var entries: [Entry] = []
    /// What a domain or a range is made from.
    public var base = ""
    public var defaultValue = ""
    public var notNull = false

    public init() {}
}

public enum ObjectFields: Equatable, Sendable {
    case sequence(SequenceFields)
    case type(TypeFields)

    public var name: String {
        switch self {
        case .sequence(let fields): fields.name
        case .type(let fields): fields.name
        }
    }
}

/// Reads and changes sequences and user defined types.
public protocol ObjectEditing: Sendable {
    /// The kinds this server has: "Sequences", "Types".
    var objectGroups: [String] { get }
    func loadObject(_ item: SidebarItem) async throws -> ObjectFields
    /// The statements that make the object (`from` is `nil`) or change it.
    func previewObject(schema: String?, from: ObjectFields?, to: ObjectFields) throws -> [String]
    func saveObject(schema: String?, from: ObjectFields?, to: ObjectFields) async throws
}

/// The tab of a sequence or a type.
@MainActor
@Observable
public final class ServerObjectModel {
    public private(set) var item: SidebarItem
    public private(set) var isNew: Bool
    /// As in the database; `nil` while it is being made or was not read yet.
    public private(set) var saved: ObjectFields?
    public var fields: ObjectFields? { didSet { if fields != oldValue { changed() } } }
    public private(set) var error: String?
    public var problem: String?
    /// The statements ⌘S would run, while their preview is shown.
    public var preview: [String]?
    public private(set) var isBusy = false
    public var showsDefinition = false
    public private(set) var definition = ""
    public private(set) var definitionRevision = 0
    public var definitionSelection = NSRange(location: 0, length: 0)
    /// The lines of the list that are picked.
    public var picked: Set<UUID> = []

    @ObservationIgnored private(set) var backend: ObjectEditing
    @ObservationIgnored private(set) var reader: DefinitionReading?
    /// Goes on over a new connection, with the fields as they are.
    func use(_ backend: ObjectEditing, _ reader: DefinitionReading?) { (self.backend, self.reader) = (backend, reader) }
    @ObservationIgnored public var confirm: (([String]) async -> Bool)?
    @ObservationIgnored public var onPendingChanged: ((Bool) -> Void)?
    /// Told the name after a save.
    @ObservationIgnored public var onSaved: ((String) async -> Void)?
    @ObservationIgnored private var wasPending = false
    @ObservationIgnored private var template: ObjectFields?

    public init(item: SidebarItem, backend: ObjectEditing, reader: DefinitionReading?) {
        self.item = item
        self.backend = backend
        self.reader = reader
        isNew = false
    }

    /// One that is still to be made.
    public init(newIn group: String, schema: String?, backend: ObjectEditing, reader: DefinitionReading?) {
        let made: ObjectFields = group == "Sequences" ? .sequence(SequenceFields()) : .type(TypeFields())
        item = SidebarItem(name: "", kind: group == "Sequences" ? .sequence : .type, group: group, schema: schema)
        self.backend = backend
        self.reader = reader
        isNew = true
        template = made
        fields = made
    }

    public var hasChanges: Bool { fields != nil && fields != (isNew ? template : saved) }
    public var canSave: Bool { !isBusy && fields != nil && (isNew || hasChanges) }

    private func changed() {
        problem = nil
        let pending = hasChanges
        if pending != wasPending {
            wasPending = pending
            onPendingChanged?(pending)
        }
    }

    public func load() async {
        guard !isNew else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            let read = try await backend.loadObject(item)
            saved = read
            fields = read
            error = nil
            changed()
            await loadDefinition()
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Reads it again, unless changes wait: they are not thrown away unasked.
    public func reload() async {
        if hasChanges {
            problem = "Commit or discard the changes before reading it again."
            return
        }
        await load()
    }

    private func loadDefinition() async {
        do {
            definition = try await reader?.definition(of: item) ?? ""
        } catch {
            definition = "-- " + error.localizedDescription
        }
        definitionRevision += 1
    }

    public func discard() {
        picked = []
        fields = isNew ? template : saved
        problem = nil
    }

    public func showPreview() {
        guard let fields, canSave else { return }
        do {
            preview = try backend.previewObject(schema: item.schema, from: saved, to: fields)
        } catch {
            problem = error.localizedDescription
        }
    }

    public func commit() async {
        guard let fields, canSave else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            let statements = try backend.previewObject(schema: item.schema, from: saved, to: fields)
            if let confirm, !(await confirm(statements)) { return }
            try await backend.saveObject(schema: item.schema, from: saved, to: fields)
        } catch {
            problem = error.localizedDescription
            return
        }
        let name = fields.name.trimmingCharacters(in: .whitespaces)
        item = SidebarItem(name: name, kind: item.kind, group: item.group, schema: item.schema)
        isNew = false
        saved = fields
        picked = []
        changed()
        await onSaved?(name)
        await load()
    }

    // MARK: The parts of the fields

    public var sequence: SequenceFields {
        get { if case .sequence(let fields)? = fields { fields } else { SequenceFields() } }
        set { fields = .sequence(newValue) }
    }

    public var type: TypeFields {
        get { if case .type(let fields)? = fields { fields } else { TypeFields() } }
        set { fields = .type(newValue) }
    }

    /// What one line of the list is called.
    public var entryName: String {
        switch type.kind {
        case .composite: "Attribute"
        case .domain: "Check"
        default: "Value"
        }
    }

    public func addEntry() {
        guard case .type? = fields, type.kind != .range else { return }
        let base = type.kind == .enumeration ? "new_value" : type.kind == .composite ? "new_attribute" : "new_check"
        var name = base
        var number = 2
        while type.entries.contains(where: { $0.name == name }) {
            name = "\(base)_\(number)"
            number += 1
        }
        let entry = TypeFields.Entry(name: name, detail: type.kind == .composite ? "text" : "")
        type.entries.append(entry)
        picked = [entry.id]
    }

    /// Why this line cannot be deleted; `nil` when it can.
    public func reasonToKeep(_ entry: TypeFields.Entry) -> String? {
        type.kind == .enumeration && entry.original != nil ? "PostgreSQL cannot remove a value from an enum" : nil
    }

    /// Deletes the picked lines, or that one when it is not among them.
    public func deleteEntries(_ entry: TypeFields.Entry? = nil) {
        let ids = lines(for: entry)
        let going = type.entries.filter { ids.contains($0.id) }
        if let reason = going.lazy.compactMap({ self.reasonToKeep($0) }).first {
            problem = reason + ". Make a new type without it and change the columns to that type."
            return
        }
        type.entries.removeAll { ids.contains($0.id) }
        picked = []
    }

    private func lines(for entry: TypeFields.Entry?) -> Set<UUID> {
        guard let entry, !picked.contains(entry.id) else { return picked }
        return [entry.id]
    }

    public func pick(_ entry: TypeFields.Entry, extending: Bool) {
        if !extending {
            picked = [entry.id]
        } else if picked.contains(entry.id) {
            picked.remove(entry.id)
        } else {
            picked.insert(entry.id)
        }
    }

    /// The names, or what stands behind them, of the picked lines.
    public func copyCells(_ entry: TypeFields.Entry? = nil, details: Bool) -> String {
        let ids = lines(for: entry)
        return type.entries.filter { ids.contains($0.id) }.map { GridCopy.oneLine(details ? $0.detail : $0.name) }.joined(separator: "\n")
    }

    public func copyText(_ entry: TypeFields.Entry? = nil, as format: GridCopyFormat = .plainText) -> String {
        let ids = lines(for: entry)
        let heads: [String]
        switch type.kind {
        case .enumeration, .range: heads = ["value"]
        case .composite: heads = ["attribute", "type"]
        case .domain: heads = ["check", "condition"]
        }
        let rows = type.entries.filter { ids.contains($0.id) }.map { entry -> [GridValue?] in
            heads.count == 1 ? [.text(entry.name)] : [.text(entry.name), .text(entry.detail)]
        }
        return GridCopy.text(format, columns: heads, rows: rows)
    }
}

extension WorkspaceModel {
    var objectEditor: ObjectEditing? { backend as? ObjectEditing }

    /// The kinds of object the "New" menus offer: "Sequences", "Types".
    public var newObjectGroups: [String] { link == .connected ? objectEditor?.objectGroups ?? [] : [] }

    /// The sequence or type of the tab in front.
    public var currentObject: ServerObjectModel? { selectedTabID.flatMap { objects[$0] } }

    /// "New > Sequence", "New > Type": a tab to fill in; ⌘S makes it.
    public func newObject(group: String) {
        guard let editor = objectEditor, link == .connected else { return }
        let schema = currentSchema
        let model = ServerObjectModel(newIn: group, schema: schema, backend: editor, reader: definitionReader)
        let tab = newTab(.definition(title: group == "Sequences" ? "New Sequence" : "New Type"))
        objects[tab] = model
        wire(model, tab: tab)
    }

    func wire(_ object: ServerObjectModel, tab: UUID) {
        object.confirm = { [weak self] statements in await self?.confirmSending(statements) ?? true }
        object.onPendingChanged = { [weak self] pending in
            guard let self, let index = self.tabs.firstIndex(where: { $0.id == tab }) else { return }
            self.tabs[index].hasPendingChanges = pending
        }
        object.onSaved = { [weak self, weak object] name in
            guard let self, let object else { return }
            self.log("-- Saved \(name)")
            // What was just made is shown in the list, also when its section was switched off.
            if object.item.kind == .sequence { SidebarSettings.shared.showsSequences = true } else { SidebarSettings.shared.showsTypes = true }
            await self.reloadItems()
            self.objectSaved(object.item, inTab: tab)
        }
    }
}

/// The tab of a sequence or a user defined type.
struct ServerObjectView: View {
    @Bindable var model: ServerObjectModel
    let style: AppStyle

    var body: some View {
        VStack(spacing: 0) {
            Group {
                if let error = model.error {
                    VStack(spacing: 10) {
                        Placeholder(symbol: "exclamationmark.triangle", title: "\(model.item.name) could not be read", text: error, style: style)
                            .uiID("object.failure", text: error)
                        Button("Try again") { Task { await model.load() } }
                            .uiID("object.retry")
                            .padding(.bottom, 30)
                    }
                } else if model.fields == nil {
                    ProgressView().controlSize(.small)
                } else if model.showsDefinition {
                    SQLTextView(
                        text: .constant(model.definition), selection: $model.definitionSelection, style: style, backslashEscapes: false,
                        revision: model.definitionRevision, fontSize: EditorSettings.shared.fontSize, fonts: .chosen, wrapLines: true,
                        identifier: "object.editor", readOnly: true
                    )
                    .uiID("object.definition", text: model.definition)
                } else if model.item.kind == .sequence {
                    SequenceForm(model: model, style: style)
                } else {
                    TypeForm(model: model, style: style)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if let problem = model.problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(style[.failure])
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .uiID("object.problem", text: problem)
            }
            Divider()
            HStack(spacing: 10) {
                Picker("", selection: $model.showsDefinition) {
                    Text(model.item.kind == .sequence ? "Sequence" : "Type").tag(false)
                    Text("DDL").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .disabled(model.isNew)
                .uiID("object.mode")
                if model.item.kind == .type, !model.showsDefinition {
                    Button { model.addEntry() } label: { Label(model.entryName, systemImage: "plus") }
                        .disabled(model.type.kind == .range)
                        .help("Add a \(model.entryName.lowercased())")
                        .uiID("object.add")
                }
                if model.hasChanges || model.isNew {
                    let hint = model.isNew ? "⌘S creates it" : "Changed · ⌘S commits"
                    Text(hint)
                        .foregroundStyle(style[.warning])
                        .uiID("object.pending", text: hint)
                }
                Spacer()
                if model.isBusy { ProgressView().controlSize(.small) }
                if model.showsDefinition {
                    iconButton("doc.on.doc", "Copy", "object.copy") { copyToClipboard(model.definition) }
                }
                iconButton("arrow.clockwise", "Refresh", "object.reload") { Task { await model.reload() } }
                    .disabled(model.isNew)
            }
            .font(.callout)
            .controlSize(.small)
            .padding(.horizontal, 10)
            .frame(height: 34)
        }
        .task(id: ObjectIdentifier(model)) {
            if model.fields == nil { await model.load() }
        }
        .sheet(isPresented: Binding(get: { model.preview != nil }, set: { if !$0 { model.preview = nil } })) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Statements that wait for Commit").font(.headline)
                ScrollView {
                    Text((model.preview ?? []).joined(separator: "\n"))
                        .font(.system(.callout, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .uiID("object.preview", text: (model.preview ?? []).joined(separator: "\n"))
                }
                HStack {
                    Spacer()
                    Button("Close") { model.preview = nil }.keyboardShortcut(.cancelAction).uiID("object.previewClose")
                    Button("Commit") {
                        model.preview = nil
                        Task { await model.commit() }
                    }
                    .keyboardShortcut(.defaultAction)
                    .uiID("object.previewCommit")
                }
            }
            .padding(18)
            .frame(width: 560, height: 300)
        }
    }

    private func iconButton(_ symbol: String, _ label: String, _ id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol) }
            .buttonStyle(.borderless)
            .help(label)
            .accessibilityLabel(label)
            .uiID(id)
    }
}

@MainActor
func copyToClipboard(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}

/// One labelled line of the forms below.
private struct FormLine<Content: View>: View {
    let label: String
    let style: AppStyle
    @ViewBuilder let content: Content

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label)
                .foregroundStyle(style.secondary)
                .frame(width: 110, alignment: .trailing)
            content
        }
    }
}

private struct SequenceForm: View {
    @Bindable var model: ServerObjectModel
    let style: AppStyle

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                field("Name", $model.sequence.name, "name")
                field("Owner", $model.sequence.owner, "owner", prompt: "You")
                field("Comment", $model.sequence.comment, "comment")
                FormLine(label: "Type", style: style) {
                    Picker("", selection: $model.sequence.dataType) {
                        ForEach(["smallint", "integer", "bigint"], id: \.self) { Text($0).tag($0) }
                    }
                    .labelsHidden()
                    .frame(width: 160, alignment: .leading)
                    .uiID("sequence.type")
                }
                field("Current value", $model.sequence.current, "current", prompt: "No value given out yet")
                field("Minimum", $model.sequence.minimum, "minimum")
                field("Maximum", $model.sequence.maximum, "maximum")
                field("Start", $model.sequence.start, "start")
                field("Increment", $model.sequence.increment, "increment")
                field("Cache size", $model.sequence.cache, "cache")
                FormLine(label: "", style: style) {
                    Toggle("Begin again after the last value", isOn: $model.sequence.cycles)
                        .toggleStyle(.checkbox)
                        .uiID("sequence.cycles")
                }
                FormLine(label: "Tables", style: style) {
                    let used = model.sequence.usedBy.isEmpty ? "No column uses it" : model.sequence.usedBy.joined(separator: "\n")
                    Text(used)
                        .foregroundStyle(model.sequence.usedBy.isEmpty ? style.secondary : style.foreground.color)
                        .textSelection(.enabled)
                        .uiID("sequence.tables", text: used)
                }
            }
            .padding(20)
            .frame(maxWidth: 620, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func field(_ label: String, _ text: Binding<String>, _ id: String, prompt: String = "") -> some View {
        FormLine(label: label, style: style) {
            TextField("", text: text, prompt: Text(prompt))
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel(label)
                .uiID("sequence.\(id)")
        }
    }
}

private struct TypeForm: View {
    @Bindable var model: ServerObjectModel
    let style: AppStyle

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                field("Name", $model.type.name, "name")
                FormLine(label: "Kind", style: style) {
                    if model.isNew {
                        Picker("", selection: Binding(get: { model.type.kind }, set: { kind in
                            // The lines of one kind mean nothing in another.
                            model.type.kind = kind
                            model.type.entries = []
                        })) {
                            ForEach(TypeFields.Kind.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }
                        .labelsHidden()
                        .frame(width: 160, alignment: .leading)
                        .uiID("type.kind")
                    } else {
                        Text(model.type.kind.rawValue)
                            .help("The kind of a type that exists cannot be changed")
                            .uiID("type.kindName", text: model.type.kind.rawValue)
                    }
                }
                if model.type.kind == .domain || model.type.kind == .range {
                    FormLine(label: "Made from", style: style) {
                        TextField("", text: $model.type.base, prompt: Text("integer"))
                            .textFieldStyle(.roundedBorder)
                            .accessibilityLabel("Made from")
                            .disabled(!model.isNew)
                            .uiID("type.base")
                    }
                }
                if model.type.kind == .domain {
                    field("Default", $model.type.defaultValue, "default", prompt: "NULL")
                    FormLine(label: "", style: style) {
                        Toggle("Not null", isOn: $model.type.notNull).toggleStyle(.checkbox).uiID("type.notNull")
                    }
                }
                field("Owner", $model.type.owner, "owner", prompt: "You")
                field("Comment", $model.type.comment, "comment")
            }
            .padding(20)
            .frame(maxWidth: 620, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            Divider()
            if model.type.kind == .range {
                Placeholder(symbol: "arrow.left.and.right", title: "Range", text: "A range type has no values of its own.", style: style)
            } else {
                list
            }
        }
    }

    private var list: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                HStack(spacing: 8) {
                    Text("#").frame(width: 34, alignment: .trailing)
                    Text(model.entryName.lowercased()).frame(width: 240, alignment: .leading)
                    if model.type.kind != .enumeration { Text(model.type.kind == .composite ? "type" : "condition") }
                    Spacer()
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(style.secondary)
                .frame(height: 24)
                Divider()
                ForEach($model.type.entries) { $entry in
                    let index = model.type.entries.firstIndex { $0.id == entry.id } ?? 0
                    line($entry, index: index)
                    Divider().opacity(0.5)
                }
                if model.type.entries.isEmpty {
                    Text("Nothing here yet. \"+ \(model.entryName)\" adds one.")
                        .font(.callout)
                        .foregroundStyle(style.secondary)
                        .padding(24)
                }
            }
        }
    }

    private func line(_ entry: Binding<TypeFields.Entry>, index: Int) -> some View {
        let value = entry.wrappedValue
        let before = savedEntry(value)
        return HStack(spacing: 8) {
            Text("\(index + 1)")
                .foregroundStyle(style.secondary)
                .frame(width: 34, height: 26, alignment: .trailing)
                .contentShape(Rectangle())
                .onTapGesture { model.pick(value, extending: NSApp.currentEvent?.modifierFlags.contains(.command) == true) }
                .uiID("type.row.\(index)", text: value.original == nil ? "new" : before == value ? "same" : "changed")
            TextField("Name", text: entry.name)
                .textFieldStyle(.plain)
                .frame(width: 240)
                .uiID("type.entry.\(index)")
            if model.type.kind != .enumeration {
                TextField(model.type.kind == .composite ? "Type" : "Condition, as in VALUE > 0", text: entry.detail)
                    .textFieldStyle(.plain)
                    .uiID("type.detail.\(index)")
            }
            Spacer(minLength: 0)
            Button(role: .destructive) { model.deleteEntries(value) } label: { Image(systemName: "trash") }
                .buttonStyle(.borderless)
                .disabled(model.reasonToKeep(value) != nil)
                .opacity(model.reasonToKeep(value) != nil ? 0.35 : 1)
                .help(model.reasonToKeep(value) ?? "Delete")
                .accessibilityLabel("Delete")
                .uiID("type.delete.\(index)")
        }
        .padding(.trailing, 10)
        .background(
            model.picked.contains(value.id) ? style.accent.color.opacity(0.26)
                : value.original == nil ? Color.green.opacity(0.25) : before == value ? .clear : Color.yellow.opacity(0.25)
        )
        .contextMenu {
            if model.type.kind == .composite || model.type.kind == .domain {
                Menu("Copy Selected Cells") {
                    Button("Name") { copyToClipboard(model.copyCells(value, details: false)) }
                    Button(model.type.kind == .composite ? "Type" : "Condition") { copyToClipboard(model.copyCells(value, details: true)) }
                }
            } else {
                Button("Copy Selected Cells") { copyToClipboard(model.copyCells(value, details: false)) }
            }
            Button("Copy Rows") { copyToClipboard(model.copyText(value)) }
            Menu("Copy Rows As") {
                ForEach(GridCopyFormat.allCases.filter { $0 != .insert }, id: \.self) { format in
                    Button(format.rawValue) { copyToClipboard(model.copyText(value, as: format)) }
                }
            }
            Divider()
            Button("New \(model.entryName)") { model.addEntry() }
            Button("Delete") { model.deleteEntries(value) }.disabled(model.reasonToKeep(value) != nil)
        }
    }

    private func savedEntry(_ entry: TypeFields.Entry) -> TypeFields.Entry? {
        guard case .type(let saved)? = model.saved else { return nil }
        return saved.entries.first { $0.id == entry.id }
    }

    private func field(_ label: String, _ text: Binding<String>, _ id: String, prompt: String = "") -> some View {
        FormLine(label: label, style: style) {
            TextField("", text: text, prompt: Text(prompt))
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel(label)
                .uiID("type.\(id)")
        }
    }
}
