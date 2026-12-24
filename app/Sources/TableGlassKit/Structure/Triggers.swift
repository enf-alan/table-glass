import AppKit
import Observation
import SwiftUI

/// One trigger of a table, as its list shows it.
public struct TableTrigger: Equatable, Sendable, Identifiable {
    public var name: String
    /// "BEFORE", "AFTER" or "INSTEAD OF".
    public var timing: String
    /// "INSERT", "UPDATE", "DELETE"; several joined with " OR ".
    public var event: String
    public var id: String { name }

    public init(name: String, timing: String, event: String) {
        self.name = name
        self.timing = timing
        self.event = event
    }
}

/// Reads, makes, changes and deletes the triggers of a table.
public protocol TriggerEditing: Sendable {
    func triggers(table: String, schema: String?) async throws -> [TableTrigger]
    /// The whole CREATE TRIGGER statement of one trigger.
    func triggerText(table: String, schema: String?, name: String) async throws -> String
    /// The statements Save would run, as text. `oldName` is the trigger the text takes the place of.
    func previewTrigger(table: String, schema: String?, oldName: String?, text: String) throws -> [String]
    func saveTrigger(table: String, schema: String?, oldName: String?, text: String) async throws
    func previewTriggerDrop(table: String, schema: String?, name: String) -> String
    func dropTrigger(table: String, schema: String?, name: String) async throws
    /// What a new trigger of the table starts as.
    func triggerTemplate(table: String) -> String
}

/// The triggers of one table: the list, and the text of the one that is picked.
@MainActor
@Observable
public final class TriggersModel {
    /// The table's name; it follows a rename of the table.
    public internal(set) var table: String
    public let schema: String?
    public private(set) var triggers: [TableTrigger] = []
    /// The name of the trigger whose text is shown; `nil` for a new one or when there is none.
    public private(set) var selected: String?
    /// True while the text is a trigger that does not exist yet.
    public private(set) var isNew = false
    public var text = "" {
        didSet { if text != oldValue { problem = nil; if hasChanges { note = nil } } }
    }
    public var selection = NSRange(location: 0, length: 0)
    /// Counts up when the text was set from outside the editor.
    public private(set) var textRevision = 0
    public private(set) var savedText = ""
    /// Why something was refused.
    public var problem: String?
    /// Something to know about the last save that is not a refusal.
    public var note: String?
    public private(set) var isLoading = false
    public private(set) var isWorking = false
    public private(set) var hasLoaded = false
    /// True while the question "Delete the trigger?" is shown.
    public var asksDelete = false
    /// Asked before statements are sent; `false` keeps them here (the connection's safe mode).
    @ObservationIgnored public var confirm: (([String]) async -> Bool)?
    @ObservationIgnored private let backend: () -> TriggerEditing?
    @ObservationIgnored private var attempt = 0

    public init(table: String, schema: String?, backend: @escaping () -> TriggerEditing?) {
        self.table = table
        self.schema = schema
        self.backend = backend
    }

    public var hasChanges: Bool { text != savedText }
    public var showsEditor: Bool { isNew || selected != nil }
    public var canSave: Bool { !isWorking && showsEditor && (isNew || hasChanges) }
    public var canDelete: Bool { !isWorking && !isNew && selected != nil }
    /// "1 trigger", "3 triggers".
    public var countText: String { triggers.count == 1 ? "1 trigger" : "\(triggers.count) triggers" }

    private func show(_ shown: String) {
        savedText = shown
        text = shown
        textRevision += 1
        selection = NSRange(location: 0, length: 0)
    }

    /// Reads the list again; keeps the picked trigger when it is still there, else picks the first.
    public func load() async {
        guard let backend = backend() else { return }
        attempt += 1
        let mine = attempt
        isLoading = true
        defer { if mine == attempt { isLoading = false } }
        do {
            let read = try await backend.triggers(table: table, schema: schema)
            guard mine == attempt else { return }
            triggers = read
            hasLoaded = true
        } catch {
            guard mine == attempt else { return }
            problem = error.localizedDescription
            hasLoaded = true
            return
        }
        if isNew { return }
        if let selected, triggers.contains(where: { $0.name == selected }) {
            if !hasChanges { await readText(of: selected) }
        } else if let first = triggers.first {
            selected = first.name
            await readText(of: first.name)
        } else {
            selected = nil
            show("")
        }
    }

    private func readText(of name: String) async {
        guard let backend = backend() else { return }
        do {
            let read = try await backend.triggerText(table: table, schema: schema, name: name)
            guard selected == name, !isNew else { return }
            show(read)
        } catch {
            problem = error.localizedDescription
        }
    }

    /// Changes that wait are not thrown away by a click elsewhere.
    private func keepsChanges() -> Bool {
        guard hasChanges else { return false }
        problem = "Save or discard the changes to this trigger first."
        return true
    }

    public func pick(_ name: String) async {
        guard name != selected || isNew, !keepsChanges() else { return }
        isNew = false
        selected = name
        problem = nil
        note = nil
        show("")
        await readText(of: name)
    }

    /// "+ Trigger": the editor shows a trigger to fill in.
    public func add() {
        guard !keepsChanges(), let backend = backend() else { return }
        isNew = true
        selected = nil
        problem = nil
        note = nil
        show(backend.triggerTemplate(table: table))
    }

    /// Puts the text back as it was saved; a new trigger that was not saved goes away.
    public func discard() async {
        problem = nil
        if isNew {
            isNew = false
            show("")
            await load()
        } else {
            show(savedText)
        }
    }

    public func save() async {
        guard canSave, let backend = backend() else { return }
        let oldName = isNew ? nil : selected
        let statements: [String]
        do {
            // Written out first, so wrong input is named before anything runs.
            statements = try backend.previewTrigger(table: table, schema: schema, oldName: oldName, text: text)
        } catch {
            problem = error.localizedDescription
            return
        }
        isWorking = true
        defer { isWorking = false }
        if let confirm, !(await confirm(statements)) { return }
        let before = Set(triggers.map(\.name))
        do {
            try await backend.saveTrigger(table: table, schema: schema, oldName: oldName, text: text)
        } catch {
            problem = error.localizedDescription
            // What the server did with the old trigger shows in the list.
            if let read = try? await backend.triggers(table: table, schema: schema) { triggers = read }
            return
        }
        problem = nil
        note = nil
        savedText = text
        isNew = false
        guard let read = try? await backend.triggers(table: table, schema: schema) else { return }
        triggers = read
        let made = read.first { !before.contains($0.name) }?.name
        if let name = made ?? oldName.flatMap({ old in read.first { $0.name == old }?.name }) {
            selected = name
            await readText(of: name)
        } else {
            // The text made a trigger on another table: it is not in this list.
            selected = nil
            show("")
            note = "The trigger was saved, but it is not a trigger of \(table), so it is not listed here."
            await load()
        }
    }

    /// "Delete": removes the picked trigger, after the question was answered with Delete.
    public func delete() async {
        guard canDelete, let name = selected, let backend = backend() else { return }
        isWorking = true
        defer { isWorking = false }
        let statement = backend.previewTriggerDrop(table: table, schema: schema, name: name)
        if let confirm, !(await confirm([statement])) { return }
        do {
            try await backend.dropTrigger(table: table, schema: schema, name: name)
        } catch {
            problem = error.localizedDescription
            return
        }
        problem = nil
        note = nil
        selected = nil
        show("")
        await load()
    }
}

/// The triggers of a table: the list on the left, the text of the picked one on the right.
struct TriggersView: View {
    @Bindable var model: TriggersModel
    let style: AppStyle
    let close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Triggers of \(model.table)")
                    .font(.headline)
                    .uiID("triggers.title", text: "Triggers of \(model.table)")
                if model.isLoading || model.isWorking { ProgressView().controlSize(.small) }
                Spacer()
                Text(model.countText)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .uiID("triggers.count", text: model.countText)
            }
            .padding(.horizontal, 14)
            .frame(height: 40)
            Divider()
            HStack(spacing: 0) {
                list
                    .frame(width: 230)
                Divider()
                editor
            }
            Divider()
            HStack(spacing: 10) {
                Button { model.add() } label: {
                    Label("Trigger", systemImage: "plus")
                }
                .keyboardShortcut("i", modifiers: .command)
                .help("Add a trigger (⌘I)")
                .uiID("triggers.add")
                Button { model.asksDelete = true } label: {
                    Image(systemName: "trash")
                }
                .disabled(!model.canDelete)
                .help("Delete")
                .accessibilityLabel("Delete")
                .uiID("triggers.delete")
                Button { Task { await model.load() } } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .help("Refresh")
                .accessibilityLabel("Refresh")
                .uiID("triggers.reload")
                Spacer()
                Button("Discard") { Task { await model.discard() } }
                    .disabled(!(model.hasChanges || model.isNew))
                    .uiID("triggers.discard")
                Button("Save") { Task { await model.save() } }
                    .keyboardShortcut("s", modifiers: .command)
                    .disabled(!model.canSave)
                    .help(model.isNew ? "Create the trigger (⌘S)" : "Save the changed trigger (⌘S)")
                    .uiID("triggers.save")
                Button("Done") {
                    if model.hasChanges {
                        model.problem = "Save or discard the changes to this trigger first."
                    } else {
                        close()
                    }
                }
                .keyboardShortcut(.cancelAction)
                .uiID("triggers.done")
            }
            .padding(.horizontal, 14)
            .frame(height: 46)
        }
        .frame(width: 900, height: 520)
        .task { await model.load() }
        .alert("Delete the trigger \(model.selected ?? "")?", isPresented: $model.asksDelete) {
            Button("Delete", role: .destructive) { Task { await model.delete() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This cannot be undone.")
        }
    }

    private var list: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                if model.isNew {
                    row(title: "New trigger", detail: "not saved yet", isPicked: true)
                        .uiID("triggers.row.new")
                }
                ForEach(model.triggers) { trigger in
                    Button { Task { await model.pick(trigger.name) } } label: {
                        row(title: trigger.name, detail: "\(trigger.timing) \(trigger.event)", isPicked: !model.isNew && model.selected == trigger.name)
                    }
                    .buttonStyle(.plain)
                    .uiID("triggers.row.\(trigger.name)", text: "\(trigger.timing) \(trigger.event)")
                }
                if model.triggers.isEmpty, !model.isNew, model.hasLoaded {
                    Text("This table has no triggers.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(10)
                        .uiID("triggers.empty")
                }
            }
            .padding(6)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .uiID("triggers.names", text: model.triggers.map(\.name).joined(separator: ","))
    }

    private func row(title: String, detail: String, isPicked: Bool) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title)
                .lineLimit(1)
                .truncationMode(.middle)
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(isPicked ? Color.accentColor.opacity(0.22) : .clear, in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
    }

    @ViewBuilder private var editor: some View {
        if model.showsEditor {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Text(model.isNew ? "New trigger" : model.selected ?? "")
                        .fontWeight(.medium)
                        .lineLimit(1)
                        .uiID("triggers.name", text: model.isNew ? "" : model.selected ?? "")
                    if model.isNew || model.hasChanges {
                        let hint = model.isNew ? "⌘S creates it" : "Changed · ⌘S saves"
                        Text(hint)
                            .font(.callout)
                            .foregroundStyle(.orange)
                            .uiID("triggers.pending", text: hint)
                    }
                    Spacer()
                }
                .padding(.horizontal, 12)
                .frame(height: 30)
                Divider()
                ZStack(alignment: .bottom) {
                    SQLTextView(
                        text: $model.text, selection: $model.selection, style: style, backslashEscapes: false, revision: model.textRevision,
                        fontSize: EditorSettings.shared.fontSize, wrapLines: true, identifier: "triggers.editor"
                    )
                    .uiID("triggers.text", text: model.text)
                    message
                }
            }
        } else {
            VStack(spacing: 10) {
                Image(systemName: "bolt")
                    .font(.system(size: 30, weight: .light))
                    .foregroundStyle(.secondary)
                Text(model.hasLoaded ? "No trigger to show" : "Reading the triggers...")
                    .font(.headline)
                Text("Press + Trigger (⌘I) to add one.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                message
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder private var message: some View {
        if let problem = model.problem {
            Label(problem, systemImage: "exclamationmark.triangle.fill")
                .font(.callout)
                .foregroundStyle(.red)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(8)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                .padding(.horizontal, 16)
                .padding(.bottom, 10)
                .uiID("triggers.problem", text: problem)
        } else if let note = model.note {
            Label(note, systemImage: "info.circle")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
                .padding(8)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                .padding(.horizontal, 16)
                .padding(.bottom, 10)
                .uiID("triggers.note", text: note)
        }
    }
}
