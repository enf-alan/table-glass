import AppKit
import SwiftUI

/// A group of items in the list. Groups are kept on this Mac, per connection and database;
/// nothing of them goes to the server, and deleting a group leaves its items alone.
public struct ItemGroup: Codable, Identifiable, Equatable, Sendable {
    public enum Mode: String, Codable, Sendable, CaseIterable {
        case manual
        case rules

        public var title: String {
            switch self {
            case .manual: "Add items manually"
            case .rules: "Use filter rules"
            }
        }
    }

    public struct Rule: Codable, Identifiable, Equatable, Sendable {
        public enum Kind: String, Codable, Sendable, CaseIterable {
            case contains, notContains, prefix, suffix
            case containsAnyCase, notContainsAnyCase, prefixAnyCase, suffixAnyCase
            case isTable, isView

            public var title: String {
                switch self {
                case .contains: "Name contains"
                case .notContains: "Name does not contain"
                case .prefix: "Name has prefix"
                case .suffix: "Name has suffix"
                case .containsAnyCase: "Name contains (ignore case)"
                case .notContainsAnyCase: "Name does not contain (ignore case)"
                case .prefixAnyCase: "Name has prefix (ignore case)"
                case .suffixAnyCase: "Name has suffix (ignore case)"
                case .isTable: "Is a table"
                case .isView: "Is a view"
                }
            }

            /// Whether the rule compares the name with a text.
            public var takesText: Bool { self != .isTable && self != .isView }
        }

        public var id = UUID()
        public var kind: Kind
        public var text: String

        public init(kind: Kind = .contains, text: String = "") {
            self.kind = kind
            self.text = text
        }

        public func matches(_ item: SidebarItem) -> Bool {
            let name = item.name
            switch kind {
            case .contains: return name.contains(text)
            case .notContains: return !name.contains(text)
            case .prefix: return name.hasPrefix(text)
            case .suffix: return name.hasSuffix(text)
            case .containsAnyCase: return name.lowercased().contains(text.lowercased())
            case .notContainsAnyCase: return !name.lowercased().contains(text.lowercased())
            case .prefixAnyCase: return name.lowercased().hasPrefix(text.lowercased())
            case .suffixAnyCase: return name.lowercased().hasSuffix(text.lowercased())
            case .isTable: return item.kind == .table
            case .isView: return item.kind == .view
            }
        }

        /// A rule with an empty text says nothing yet and is passed over.
        public var isBlank: Bool { kind.takesText && text.isEmpty }
    }

    public var id = UUID()
    public var name: String
    public var mode: Mode
    /// The names of the items, for a group filled by hand.
    public var items: [String]
    public var rules: [Rule]

    public init(id: UUID = UUID(), name: String, mode: Mode = .manual, items: [String] = [], rules: [Rule] = []) {
        self.id = id
        self.name = name
        self.mode = mode
        self.items = items
        self.rules = rules
    }

    /// Whether the item belongs to the group. With rules, an item must pass every rule.
    public func holds(_ item: SidebarItem) -> Bool {
        switch mode {
        case .manual:
            return items.contains(item.name)
        case .rules:
            let said = rules.filter { !$0.isBlank }
            return !said.isEmpty && said.allSatisfy { $0.matches(item) }
        }
    }
}

/// The group window: a new group, or one being changed.
@MainActor
@Observable
public final class ItemGroupEditor {
    // A message about what was wrong goes away as soon as something is changed.
    public var name: String { didSet { if name != oldValue { problem = nil } } }
    public var mode: ItemGroup.Mode { didSet { if mode != oldValue { problem = nil } } }
    public var items: [String] { didSet { if items != oldValue { problem = nil } } }
    public var rules: [ItemGroup.Rule] { didSet { if rules != oldValue { problem = nil } } }
    public private(set) var problem: String?

    /// The group being changed; `nil` for a new one.
    public let editing: UUID?
    /// Every item of the database, for the name suggestions and the count.
    public let allItems: [SidebarItem]
    private let otherNames: [String]

    public init(group: ItemGroup?, allItems: [SidebarItem], otherNames: [String]) {
        editing = group?.id
        name = group?.name ?? ""
        mode = group?.mode ?? .manual
        items = group?.items ?? []
        rules = group.map { $0.rules.isEmpty ? [ItemGroup.Rule()] : $0.rules } ?? [ItemGroup.Rule()]
        self.allItems = allItems
        self.otherNames = otherNames
    }

    public var title: String { editing == nil ? "New Group" : "Edit Group" }

    /// The + of a rule row: a copy of the row under it.
    public func cloneRule(at index: Int) {
        guard rules.indices.contains(index) else { return }
        rules.insert(ItemGroup.Rule(kind: rules[index].kind, text: rules[index].text), at: index + 1)
    }

    /// The − of a rule row. The last row stays.
    public func removeRule(at index: Int) {
        guard rules.indices.contains(index), rules.count > 1 else { return }
        rules.remove(at: index)
    }

    private var draft: ItemGroup {
        ItemGroup(id: editing ?? UUID(), name: name.trimmingCharacters(in: .whitespaces), mode: mode, items: cleanItems, rules: rules)
    }

    private var cleanItems: [String] {
        var seen = Set<String>()
        return items.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// The names typed by hand that no item of the database has.
    public var unknownItems: [String] {
        let known = Set(allItems.map(\.name))
        return cleanItems.filter { !known.contains($0) }
    }

    /// "3 items" of the database are in the group as it stands.
    public var matchText: String {
        let group = draft
        let count = allItems.filter { group.holds($0) }.count
        return "\(count) item\(count == 1 ? "" : "s") of this database \(count == 1 ? "is" : "are") in the group"
    }

    /// The group to save, or `nil` with `problem` saying what is wrong.
    public func finished() -> ItemGroup? {
        let group = draft
        if group.name.isEmpty {
            problem = "Give the group a name."
            return nil
        }
        if otherNames.contains(where: { $0.caseInsensitiveCompare(group.name) == .orderedSame }) {
            problem = "There is already a group named \"\(group.name)\"."
            return nil
        }
        if group.mode == .manual, !unknownItems.isEmpty {
            problem = "No item is named \(unknownItems.map { "\"\($0)\"" }.joined(separator: ", ")). Correct or remove \(unknownItems.count == 1 ? "it" : "them")."
            return nil
        }
        if group.mode == .rules, group.rules.allSatisfy(\.isBlank) {
            problem = "Fill in at least one rule."
            return nil
        }
        problem = nil
        return group
    }
}

extension WorkspaceModel {
    static let groupsKey = "sidebar.itemGroups"

    private var allItems: [SidebarItem] { sections.flatMap(\.items) }

    /// Reads the groups of the open database.
    func loadGroups() {
        let all = pinDefaults.dictionary(forKey: Self.groupsKey) as? [String: Data] ?? [:]
        itemGroups = all[localListsPlace].flatMap { try? JSONDecoder().decode([ItemGroup].self, from: $0) } ?? []
    }

    private func saveGroups() {
        var all = pinDefaults.dictionary(forKey: Self.groupsKey) as? [String: Data] ?? [:]
        all[localListsPlace] = itemGroups.isEmpty ? nil : try? JSONEncoder().encode(itemGroups)
        pinDefaults.set(all, forKey: Self.groupsKey)
    }

    /// Whether the list can have groups: an item list is on screen.
    public var canGroupItems: Bool { link == .connected && !sections.isEmpty }

    /// "New Group...".
    public func newGroup() {
        guard canGroupItems else { return }
        groupEditor = ItemGroupEditor(group: nil, allItems: allItems, otherNames: itemGroups.map(\.name))
    }

    /// "Edit group..." of a group's menu.
    public func editGroup(_ group: ItemGroup) {
        groupEditor = ItemGroupEditor(group: group, allItems: allItems, otherNames: itemGroups.filter { $0.id != group.id }.map(\.name))
    }

    /// "Save" of the group window. With something wrong the window stays and says what.
    public func saveGroup() {
        guard let editor = groupEditor, let group = editor.finished() else { return }
        if let index = itemGroups.firstIndex(where: { $0.id == group.id }) {
            itemGroups[index] = group
        } else {
            itemGroups.append(group)
        }
        saveGroups()
        groupEditor = nil
    }

    /// "Delete group": the group goes, its items stay.
    public func deleteGroup(_ group: ItemGroup) {
        itemGroups.removeAll { $0.id == group.id }
        foldedGroups.remove(group.id)
        saveGroups()
    }

    public func toggleFold(_ group: ItemGroup) {
        if foldedGroups.contains(group.id) { foldedGroups.remove(group.id) } else { foldedGroups.insert(group.id) }
    }

    /// The groups with their items as the list shows them: by name, narrowed by the search text.
    public var visibleGroups: [(group: ItemGroup, items: [SidebarItem])] {
        let query = sidebarFilter.text
        let matcher = sidebarFilter.matcher()
        return itemGroups.compactMap { group in
            var items = SidebarLayout.sorted(allItems.filter { group.holds($0) })
            if !query.isEmpty {
                items = items.filter { matcher?.matches($0.name) ?? false }
                if items.isEmpty { return nil }
            }
            return (group, items)
        }
    }
}

/// The group window.
struct ItemGroupSheet: View {
    @Bindable var model: ItemGroupEditor
    let save: () -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(model.title)
                .font(.headline)
                .uiID("group.title", text: model.title)
            HStack {
                Text("Name")
                    .frame(width: 60, alignment: .trailing)
                TextField("", text: $model.name, prompt: Text("Group name"))
                    .textFieldStyle(.roundedBorder)
                    .uiID("group.name")
            }
            VStack(alignment: .leading, spacing: 6) {
                ForEach(ItemGroup.Mode.allCases, id: \.self) { mode in
                    Button { model.mode = mode } label: {
                        HStack(spacing: 6) {
                            Image(systemName: model.mode == mode ? "largecircle.fill.circle" : "circle")
                                .foregroundStyle(model.mode == mode ? Color.accentColor : .secondary)
                            Text(mode.title)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(model.mode == mode ? .isSelected : [])
                    .uiID("group.mode.\(mode.rawValue)", text: model.mode == mode ? "on" : "off")
                }
            }
            .padding(.leading, 68)

            Group {
                switch model.mode {
                case .manual: manual
                case .rules: rules
                }
            }
            .frame(height: 170, alignment: .top)

            Text(model.matchText)
                .font(.callout)
                .foregroundStyle(.secondary)
                .uiID("group.match", text: model.matchText)
            if let problem = model.problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .uiID("group.problem", text: problem)
            }
            HStack {
                Text("Groups are kept on this Mac. Nothing is sent to the server.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                Spacer()
                Button("Cancel", action: cancel)
                    .keyboardShortcut(.cancelAction)
                    .uiID("group.cancel")
                Button("Save", action: save)
                    .keyboardShortcut(.defaultAction)
                    .uiID("group.save")
            }
        }
        .padding(18)
        .frame(width: 560)
    }

    private var manual: some View {
        VStack(alignment: .leading, spacing: 6) {
            ItemTokenField(tokens: $model.items, names: model.allItems.map(\.name))
                .frame(height: 110)
                .uiID("group.items", text: model.items.joined(separator: ","))
            Text("Type an item's name and press Return or a comma. Names are suggested as you type.")
                .font(.caption)
                .foregroundStyle(.secondary)
            if !model.unknownItems.isEmpty {
                Text("Not in this database: \(model.unknownItems.joined(separator: ", "))")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .uiID("group.unknown", text: model.unknownItems.joined(separator: ","))
            }
        }
    }

    private var rules: some View {
        ScrollView {
            VStack(spacing: 6) {
                ForEach(Array(model.rules.enumerated()), id: \.element.id) { index, rule in
                    HStack(spacing: 6) {
                        Picker("", selection: $model.rules[index].kind) {
                            ForEach(ItemGroup.Rule.Kind.allCases, id: \.self) { kind in
                                Text(kind.title).tag(kind)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 250)
                        .uiID("group.rule.kind.\(index)", text: rule.kind.title)
                        if rule.kind.takesText {
                            TextField("", text: $model.rules[index].text, prompt: Text("text"))
                                .textFieldStyle(.roundedBorder)
                                .uiID("group.rule.text.\(index)")
                        } else {
                            Spacer()
                        }
                        Button { model.cloneRule(at: index) } label: { Image(systemName: "plus") }
                            .help("Add a rule like this one")
                            .accessibilityLabel("Add a rule")
                            .uiID("group.rule.add.\(index)")
                        Button { model.removeRule(at: index) } label: { Image(systemName: "minus") }
                            .disabled(model.rules.count == 1)
                            .help("Remove this rule")
                            .accessibilityLabel("Remove this rule")
                            .uiID("group.rule.remove.\(index)")
                    }
                }
                Text("An item is in the group when it passes every rule.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

/// A field of tokens, one for each item's name, that suggests the names of the database.
struct ItemTokenField: NSViewRepresentable {
    @Binding var tokens: [String]
    let names: [String]
    var identifier = "group.items"
    var prompt = "orders, customers"
    /// One line that scrolls sideways, instead of lines that wrap.
    var isOneLine = false

    @MainActor
    final class Coordinator: NSObject, NSTokenFieldDelegate {
        var parent: ItemTokenField

        init(_ parent: ItemTokenField) {
            self.parent = parent
        }

        private func read(_ field: NSTokenField) {
            let now = (field.objectValue as? [Any] ?? []).compactMap { $0 as? String }
            if now != parent.tokens { parent.tokens = now }
        }

        func controlTextDidChange(_ notification: Notification) {
            if let field = notification.object as? NSTokenField { read(field) }
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            if let field = notification.object as? NSTokenField { read(field) }
        }

        func tokenField(_ tokenField: NSTokenField, completionsForSubstring substring: String, indexOfToken tokenIndex: Int, indexOfSelectedItem selectedIndex: UnsafeMutablePointer<Int>?) -> [Any]? {
            let typed = substring.lowercased()
            let have = Set(parent.tokens)
            return parent.names.filter { $0.lowercased().hasPrefix(typed) && !have.contains($0) }
                + parent.names.filter { !$0.lowercased().hasPrefix(typed) && $0.lowercased().contains(typed) && !have.contains($0) }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSTokenField {
        let field = NSTokenField()
        field.tokenStyle = .rounded
        field.delegate = context.coordinator
        field.objectValue = tokens
        field.placeholderString = prompt
        field.cell?.wraps = !isOneLine
        field.cell?.isScrollable = isOneLine
        if isOneLine {
            field.controlSize = .small
            field.font = .systemFont(ofSize: NSFont.systemFontSize(for: .small))
        }
        field.setAccessibilityIdentifier(identifier)
        return field
    }

    func updateNSView(_ field: NSTokenField, context: Context) {
        context.coordinator.parent = self
        field.isEnabled = context.environment.isEnabled
        let shown = (field.objectValue as? [Any] ?? []).compactMap { $0 as? String }
        if shown != tokens, field.currentEditor() == nil { field.objectValue = tokens }
    }
}
