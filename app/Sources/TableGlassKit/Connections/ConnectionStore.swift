import Foundation
import Observation

/// A tag such as "production", with the colour it is drawn in.
public struct ConnectionTag: Codable, Equatable, Identifiable, Sendable {
    public var name: String
    /// Six hex digits without "#".
    public var color: String

    public var id: String { name }

    public init(name: String, color: String) {
        self.name = name
        self.color = color
    }

    /// The five tags every install has. They cannot be removed.
    public static let defaults: [ConnectionTag] = [
        ConnectionTag(name: "local", color: "34C759"),
        ConnectionTag(name: "testing", color: "5AC8FA"),
        ConnectionTag(name: "development", color: "007AFF"),
        ConnectionTag(name: "staging", color: "FF9500"),
        ConnectionTag(name: "production", color: "FF3B30"),
    ]

    public var isDefault: Bool { Self.defaults.contains { $0.name == name } }
}

/// How the connection list is ordered.
public enum ConnectionSort: String, Codable, CaseIterable, Sendable {
    case tag
    case name
    case driver

    public var label: String {
        switch self {
        case .tag: "Tag"
        case .name: "Name"
        case .driver: "Driver"
        }
    }
}

/// The saved connections and groups, kept in one JSON file.
@MainActor
@Observable
public final class ConnectionStore {
    /// One visible line of the list.
    public struct Row: Identifiable, Equatable, Sendable {
        public let item: LibraryItem
        /// 0 for the top level, 1 inside a group, and so on.
        public let depth: Int
        /// The line is a source of shared connections; its connections follow as those of a group.
        public var isSource = false
        public var id: UUID { item.id }
    }

    private struct File: Codable {
        var version = 1
        var items: [LibraryItem] = []
        var tags: [ConnectionTag] = ConnectionTag.defaults
    }

    public private(set) var items: [LibraryItem] = []
    public private(set) var tags: [ConnectionTag] = ConnectionTag.defaults
    /// Set when the file exists but cannot be read. Nothing is saved while it is set,
    /// so a damaged file is never overwritten without the user saying so.
    public private(set) var loadError: String?

    @ObservationIgnored public let fileURL: URL

    /// The folder was chosen by the user, so it is not made when it is missing.
    @ObservationIgnored private let needsFolder: Bool

    /// The folders of shared connections (see ConnectionSource.swift).
    public internal(set) var sources: [ConnectionSource] = []
    /// Where the list of sources is kept; without it (tests) it is not kept.
    @ObservationIgnored let sourceDefaults: UserDefaults?

    // Only for the list of a source:
    /// The ids other lists use already.
    @ObservationIgnored private var taken: (@MainActor () -> Set<UUID>)?
    /// Ids changed because another list has them, with the ones in the file.
    @ObservationIgnored private var aliases: [UUID: UUID] = [:]
    /// Which groups are closed is not written into the shared file.
    @ObservationIgnored private var closed: Set<UUID> = []
    private var isShared: Bool { taken != nil }

    public init(fileURL: URL, needsFolder: Bool = false, sourceDefaults: UserDefaults? = nil) {
        self.fileURL = fileURL
        self.needsFolder = needsFolder
        self.sourceDefaults = sourceDefaults
        load()
        readSources()
    }

    /// The list of a source. It is read once the source is in the list.
    init(sharedFolder: URL, taken: @escaping @MainActor () -> Set<UUID>) {
        fileURL = sharedFolder.appendingPathComponent("connections.json")
        needsFolder = true
        sourceDefaults = nil
        self.taken = taken
    }

    var isWritable: Bool {
        let manager = FileManager.default
        return manager.isWritableFile(atPath: fileURL.deletingLastPathComponent().path)
            && (!manager.fileExists(atPath: fileURL.path) || manager.isWritableFile(atPath: fileURL.path))
    }

    /// Before a change of a shared list: someone else may have changed it since it was read.
    private func prepareChange() throws {
        guard isShared else { return }
        load()
        if let loadError { throw SourceProblem(text: loadError) }
        guard isWritable else { throw SourceProblem(text: "The folder \(fileURL.deletingLastPathComponent().path) can only be read.") }
    }

    /// `~/Library/Application Support/TableGlass/connections.json`
    public nonisolated static func standardFileURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("TableGlass/connections.json")
    }

    // MARK: File

    /// Reads the file again. A missing file is an empty list, not an error.
    public func load() {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            items = []
            tags = ConnectionTag.defaults
            let folder = fileURL.deletingLastPathComponent()
            // A chosen folder may be on a disk that is not there now: not the same as an empty list.
            loadError = needsFolder && !FileManager.default.fileExists(atPath: folder.path) ? "The folder \(folder.path) is not available." : nil
            return
        }
        do {
            let data = try Data(contentsOf: fileURL)
            let file = try JSONDecoder().decode(File.self, from: data)
            items = file.items
            if let taken {
                aliases = [:]
                items = Self.renamed(items, taken: taken(), salt: ConnectionSource.id(of: fileURL.path), aliases: &aliases)
                for id in closed { close(id) }
            }
            tags = Self.withDefaults(file.tags)
            loadError = nil
        } catch {
            items = []
            tags = ConnectionTag.defaults
            loadError = error.localizedDescription
        }
    }

    /// Starts over with an empty list. The unreadable file is kept next to it
    /// under a new name, so nothing is lost.
    public func reset() throws {
        if FileManager.default.fileExists(atPath: fileURL.path) {
            let stamp = Int(Date().timeIntervalSince1970)
            let backup = fileURL.deletingLastPathComponent()
                .appendingPathComponent("connections-unreadable-\(stamp).json")
            try FileManager.default.moveItem(at: fileURL, to: backup)
        }
        items = []
        tags = ConnectionTag.defaults
        loadError = nil
        try save()
    }

    /// Thrown by every change while the list file is unreadable.
    public struct Unreadable: LocalizedError {
        public var errorDescription: String? {
            "The saved connection list cannot be read, so nothing can be added or changed. Close this message, then choose Retry once the file is fixed, or Reset… to start with an empty list."
        }
    }

    private func save() throws {
        // Never write over a file that could not be read: it may hold the user's list.
        guard loadError == nil else {
            // Nothing is shown from an unreadable file, so nothing is kept in memory either.
            items = []
            tags = ConnectionTag.defaults
            throw Unreadable()
        }
        if isShared {
            do { try writeShared() } catch {
                // Not shown as if it had been saved.
                load()
                throw error
            }
            return
        }
        try write(File(items: items, tags: tags))
        // Connection details are private: only the user may read the file.
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }

    private func writeShared() throws {
        let present = Self.ids(in: items)
        // Another copy of the item came in meanwhile: this one keeps its own id.
        let back = aliases.filter { !present.contains($0.value) }
        // The owner of the folder decides who may read the file.
        let rights = try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.posixPermissions]
        try write(File(items: Self.original(items, aliases: back), tags: tags))
        if let rights { try? FileManager.default.setAttributes([.posixPermissions: rights], ofItemAtPath: fileURL.path) }
    }

    private func close(_ id: UUID) {
        guard case .group(var group) = Self.find(id, in: items) else { return }
        group.isExpanded = false
        Self.replace(id, with: .group(group), in: &items)
    }

    private func write(_ file: File) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(file)
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try data.write(to: fileURL, options: .atomic)
    }

    private static func withDefaults(_ saved: [ConnectionTag]) -> [ConnectionTag] {
        var result = ConnectionTag.defaults.map { standard in
            saved.first { $0.name == standard.name } ?? standard
        }
        result += saved.filter { tag in !ConnectionTag.defaults.contains { $0.name == tag.name } }
        return result
    }

    // MARK: Looking things up

    public func item(_ id: UUID) -> LibraryItem? {
        guard let source = holder(of: id) else { return Self.find(id, in: items) }
        return source.id == id ? .group(source.asGroup) : source.store.item(id)
    }

    public func connection(_ id: UUID) -> SavedConnection? {
        if case .connection(let connection) = item(id) { connection } else { nil }
    }

    public func group(_ id: UUID) -> ConnectionGroup? {
        if case .group(let group) = item(id) { group } else { nil }
    }

    /// Every connection, including those inside groups.
    public var allConnections: [SavedConnection] {
        Self.connections(in: items) + sources.flatMap(\.store.allConnections)
    }

    /// Every group, those inside other groups and the sources too.
    var allGroups: [ConnectionGroup] {
        func groups(_ items: [LibraryItem]) -> [ConnectionGroup] {
            items.flatMap { item -> [ConnectionGroup] in
                if case .group(let group) = item { [group] + groups(group.items) } else { [] }
            }
        }
        return groups(items) + sources.flatMap { [$0.asGroup] + groups($0.store.items) }
    }

    /// The connections in a group and in the groups inside it, in the order of the list.
    public func connections(inGroup id: UUID) -> [SavedConnection] {
        if let source = source(id) { return source.store.allConnections }
        return group(id).map { Self.connections(in: $0.items) } ?? []
    }

    /// The id of the group that holds the item; `nil` for the top level.
    public func parent(of id: UUID) -> UUID? {
        if let source = holder(of: id) { return source.id == id ? nil : source.store.parent(of: id) ?? source.id }
        return Self.parent(of: id, in: items, current: nil) ?? nil
    }

    /// The lines of the list. With a search text, only connections whose name
    /// contains it are shown, each with the groups it sits in.
    public func rows(search: String = "") -> [Row] {
        let needle = search.trimmingCharacters(in: .whitespaces)
        var rows: [Row] = []
        Self.collect(items, depth: 0, needle: needle, into: &rows)
        for source in sources {
            var inner: [Row] = []
            if source.saved.isExpanded || !needle.isEmpty { Self.collect(source.store.items, depth: 1, needle: needle, into: &inner) }
            guard needle.isEmpty || !inner.isEmpty else { continue }
            rows.append(Row(item: .group(source.asGroup), depth: 0, isSource: true))
            rows += inner
        }
        return rows
    }

    public func tagColor(_ name: String) -> String? {
        (tags + sources.flatMap(\.store.tags)).first { $0.name == name }?.color
    }

    // MARK: Changing connections

    /// Adds a connection at the end of a group, or of the top level.
    public func add(_ connection: SavedConnection, to group: UUID? = nil) throws {
        if let source = holder(of: group) {
            try carryTag(of: connection, to: source.store)
            return try source.store.add(connection, to: group == source.id ? nil : group)
        }
        try prepareChange()
        try insert(.connection(connection), into: group)
    }

    /// Saves a changed connection, or adds it when it is not in the list yet.
    public func save(_ connection: SavedConnection, in group: UUID? = nil) throws {
        if let source = holder(of: connection.id) {
            // Nothing changed: also fine where the folder can only be read, so that a password can be saved.
            guard source.store.connection(connection.id) != connection else { return }
            try carryTag(of: connection, to: source.store)
            return try source.store.save(connection)
        }
        try prepareChange()
        if self.connection(connection.id) != nil {
            Self.replace(connection.id, with: .connection(connection), in: &items)
            try save()
        } else {
            try add(connection, to: group)
        }
    }

    /// A tag made on this Mac goes along to the shared list.
    private func carryTag(of connection: SavedConnection, to other: ConnectionStore) throws {
        if let tag = tags.first(where: { $0.name == connection.tag }) { try other.addTag(name: tag.name, color: tag.color) }
    }

    /// Makes a copy right after the original, named "<name> copy".
    @discardableResult
    public func duplicate(_ id: UUID) throws -> SavedConnection? {
        if let source = holder(of: id) { return try source.store.duplicate(id) }
        try prepareChange()
        guard var copy = connection(id) else { return nil }
        copy.id = UUID()
        copy.name = copy.title + " copy"
        Self.insert(.connection(copy), after: id, in: &items)
        try save()
        return copy
    }

    /// Removes a connection or a group. Returns the ids of every connection that
    /// went away, so their passwords can be removed too.
    @discardableResult
    public func delete(_ id: UUID) throws -> [UUID] {
        if let source = holder(of: id), source.id != id { return try source.store.delete(id) }
        try prepareChange()
        guard let item = Self.find(id, in: items) else { return [] }
        let removed: [UUID] = switch item {
        case .connection(let connection): [connection.id]
        case .group(let group): Self.connections(in: group.items).map(\.id)
        }
        try removeItem(id)
        return removed
    }

    func removeItem(_ id: UUID) throws {
        Self.remove(id, from: &items)
        try save()
    }

    // MARK: Changing groups

    @discardableResult
    public func addGroup(name: String, icon: String = "", in parent: UUID? = nil) throws -> ConnectionGroup {
        if let source = holder(of: parent) { return try source.store.addGroup(name: name, icon: icon, in: parent == source.id ? nil : parent) }
        try prepareChange()
        let group = ConnectionGroup(name: name, icon: icon)
        try insert(.group(group), into: parent)
        return group
    }

    public func updateGroup(_ id: UUID, name: String, icon: String) throws {
        if let source = holder(of: id) {
            return source.id == id ? renameSource(id, to: name) : try source.store.updateGroup(id, name: name, icon: icon)
        }
        try prepareChange()
        guard var group = group(id) else { return }
        group.name = name
        group.icon = icon
        Self.replace(id, with: .group(group), in: &items)
        try save()
    }

    public func setExpanded(_ id: UUID, _ expanded: Bool) throws {
        if let source = holder(of: id) {
            guard source.id == id else { return try source.store.setExpanded(id, expanded) }
            source.saved.isExpanded = expanded
            return writeSources()
        }
        guard var group = group(id), group.isExpanded != expanded else { return }
        group.isExpanded = expanded
        Self.replace(id, with: .group(group), in: &items)
        if isShared {
            if expanded { closed.remove(id) } else { closed.insert(id) }
        } else {
            try save()
        }
    }

    /// Moves an item into a group (or to the top level with `nil`), at the end.
    /// A group cannot be moved into itself or into a group inside it.
    public func move(_ id: UUID, to group: UUID?) throws {
        let from = holder(of: id), to = holder(of: group)
        guard from?.id != id, id != group else { return }
        if from?.id != to?.id { return try moveAcross(id, from: from, to: to, group: group) }
        if let from { return try from.store.move(id, to: group == from.id ? nil : group) }
        try prepareChange()
        guard let item = item(id) else { return }
        if let group {
            guard self.group(group) != nil else { return }
            if case .group(let moving) = item, Self.find(group, in: moving.items) != nil {
                return
            }
        }
        guard parent(of: id) != group else { return }
        Self.remove(id, from: &items)
        try insert(item, into: group)
    }

    /// Orders the list, and every group, once. Groups come before connections.
    public func sort(by order: ConnectionSort) throws {
        let tagOrder = Dictionary(uniqueKeysWithValues: tags.enumerated().map { ($1.name, $0) })
        items = Self.sorted(items, by: order, tagOrder: tagOrder)
        try save()
    }

    // MARK: Tags

    public func addTag(name: String, color: String) throws {
        let name = name.trimmingCharacters(in: .whitespaces)
        if isShared {
            guard !name.isEmpty, !tags.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else { return }
            try prepareChange()
        }
        guard !name.isEmpty, !tags.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else { return }
        tags.append(ConnectionTag(name: name, color: color))
        try save()
    }

    /// Removes a custom tag. The five default tags stay.
    public func removeTag(_ name: String) throws {
        guard let tag = tags.first(where: { $0.name == name }), !tag.isDefault else { return }
        tags.removeAll { $0.name == name }
        // Connections that carried it go back to no tag.
        items = Self.clearingTag(name, in: items)
        try save()
    }

    private static func clearingTag(_ name: String, in items: [LibraryItem]) -> [LibraryItem] {
        items.map { item in
            switch item {
            case .connection(var connection):
                if connection.tag == name { connection.tag = "" }
                return .connection(connection)
            case .group(var group):
                group.items = clearingTag(name, in: group.items)
                return .group(group)
            }
        }
    }

    // MARK: Import

    /// Adds imported items at the end of the list, with the tags they use that
    /// this list does not have yet.
    public func importItems(_ new: [LibraryItem], tags imported: [ConnectionTag]) throws {
        guard loadError == nil else { throw Unreadable() }
        for tag in imported where !tags.contains(where: { $0.name.caseInsensitiveCompare(tag.name) == .orderedSame }) {
            tags.append(ConnectionTag(name: tag.name, color: tag.color))
        }
        items.append(contentsOf: new)
        try save()
    }

    public func setTagColor(_ name: String, color: String) throws {
        guard let index = tags.firstIndex(where: { $0.name == name }) else { return }
        tags[index].color = color
        try save()
    }

    /// Puts a default tag back to its own colour.
    public func resetTagColor(_ name: String) throws {
        guard let standard = ConnectionTag.defaults.first(where: { $0.name == name }) else { return }
        try setTagColor(name, color: standard.color)
    }

    // MARK: Tree helpers

    func insert(_ item: LibraryItem, into group: UUID?) throws {
        if let group, self.group(group) != nil {
            Self.append(item, to: group, in: &items)
        } else {
            items.append(item)
        }
        try save()
    }

    static func find(_ id: UUID, in items: [LibraryItem]) -> LibraryItem? {
        for item in items {
            if item.id == id {
                return item
            }
            if case .group(let group) = item, let found = find(id, in: group.items) {
                return found
            }
        }
        return nil
    }

    /// `.some(nil)` means "found at the top level"; `nil` means "not found here".
    private static func parent(of id: UUID, in items: [LibraryItem], current: UUID?) -> UUID?? {
        for item in items {
            if item.id == id {
                return .some(current)
            }
            if case .group(let group) = item, let found = parent(of: id, in: group.items, current: group.id) {
                return found
            }
        }
        return nil
    }

    static func connections(in items: [LibraryItem]) -> [SavedConnection] {
        items.flatMap { item -> [SavedConnection] in
            switch item {
            case .connection(let connection): [connection]
            case .group(let group): connections(in: group.items)
            }
        }
    }

    private static func replace(_ id: UUID, with new: LibraryItem, in items: inout [LibraryItem]) {
        for index in items.indices {
            if items[index].id == id {
                items[index] = new
                return
            }
            if case .group(var group) = items[index] {
                replace(id, with: new, in: &group.items)
                items[index] = .group(group)
            }
        }
    }

    private static func remove(_ id: UUID, from items: inout [LibraryItem]) {
        items.removeAll { $0.id == id }
        for index in items.indices {
            if case .group(var group) = items[index] {
                remove(id, from: &group.items)
                items[index] = .group(group)
            }
        }
    }

    private static func append(_ item: LibraryItem, to groupID: UUID, in items: inout [LibraryItem]) {
        for index in items.indices {
            guard case .group(var group) = items[index] else { continue }
            if group.id == groupID {
                group.items.append(item)
                group.isExpanded = true
            } else {
                append(item, to: groupID, in: &group.items)
            }
            items[index] = .group(group)
        }
    }

    private static func insert(_ item: LibraryItem, after id: UUID, in items: inout [LibraryItem]) {
        if let index = items.firstIndex(where: { $0.id == id }) {
            items.insert(item, at: index + 1)
            return
        }
        for index in items.indices {
            if case .group(var group) = items[index] {
                insert(item, after: id, in: &group.items)
                items[index] = .group(group)
            }
        }
    }

    /// Adds the visible rows of `items` to `rows`. Returns whether anything was added.
    @discardableResult
    private static func collect(_ items: [LibraryItem], depth: Int, needle: String, into rows: inout [Row]) -> Bool {
        var added = false
        for item in items {
            switch item {
            case .connection(let connection):
                if needle.isEmpty || connection.title.localizedCaseInsensitiveContains(needle) {
                    rows.append(Row(item: item, depth: depth))
                    added = true
                }
            case .group(let group):
                if needle.isEmpty {
                    rows.append(Row(item: item, depth: depth))
                    added = true
                    if group.isExpanded {
                        collect(group.items, depth: depth + 1, needle: needle, into: &rows)
                    }
                } else {
                    // While searching, a group shows only when something in it matches,
                    // and it shows open.
                    var inner: [Row] = []
                    if collect(group.items, depth: depth + 1, needle: needle, into: &inner) {
                        rows.append(Row(item: item, depth: depth))
                        rows += inner
                        added = true
                    }
                }
            }
        }
        return added
    }

    private static func sorted(_ items: [LibraryItem], by order: ConnectionSort, tagOrder: [String: Int]) -> [LibraryItem] {
        let inner = items.map { item -> LibraryItem in
            if case .group(var group) = item {
                group.items = sorted(group.items, by: order, tagOrder: tagOrder)
                return .group(group)
            }
            return item
        }
        func byName(_ a: LibraryItem, _ b: LibraryItem) -> Bool {
            a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
        // Sorting by name first makes the result the same whatever order it started in.
        return inner.sorted(by: byName).enumerated().sorted { left, right in
            let (a, b) = (left.element, right.element)
            switch (a, b) {
            case (.group, .connection): return true
            case (.connection, .group): return false
            case (.group, .group): return left.offset < right.offset
            case (.connection(let x), .connection(let y)):
                switch order {
                case .name:
                    return left.offset < right.offset
                case .driver:
                    let (dx, dy) = (Driver.allCases.firstIndex(of: x.driver) ?? 0, Driver.allCases.firstIndex(of: y.driver) ?? 0)
                    return dx != dy ? dx < dy : left.offset < right.offset
                case .tag:
                    // Connections without a tag come last.
                    let (tx, ty) = (tagOrder[x.tag] ?? Int.max, tagOrder[y.tag] ?? Int.max)
                    return tx != ty ? tx < ty : left.offset < right.offset
                }
            }
        }.map(\.element)
    }
}
