import CryptoKit
import Foundation
import Observation

/// A folder with connections that are shared, for example over a synced drive, shown next to the
/// connections of this Mac. Passwords are never in it: each Mac has its own in the Keychain.
@MainActor
@Observable
public final class ConnectionSource: Identifiable {
    struct Saved: Codable, Equatable {
        var name: String
        var path: String
        var isExpanded = true
    }

    var saved: Saved
    let store: ConnectionStore

    init(_ saved: Saved, taken: @escaping @MainActor () -> Set<UUID>) {
        self.saved = saved
        id = Self.id(of: saved.path)
        store = ConnectionStore(sharedFolder: URL(fileURLWithPath: saved.path, isDirectory: true), taken: taken)
    }

    /// The same folder has the same id every time.
    public nonisolated let id: UUID
    public var name: String { saved.name }
    public var folder: URL { URL(fileURLWithPath: saved.path, isDirectory: true) }

    nonisolated static func id(of path: String) -> UUID {
        let b = Array(SHA256.hash(data: Data(path.utf8)))
        return UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7], b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]))
    }

    public enum State: Equatable, Sendable {
        case ready
        case readOnly
        case unavailable(String)
    }

    public var state: State {
        if let error = store.loadError { return .unavailable(error) }
        return store.isWritable ? .ready : .readOnly
    }

    /// The source as a group of the list.
    var asGroup: ConnectionGroup {
        ConnectionGroup(id: id, name: name, icon: "externaldrive.connected.to.line.below", isExpanded: saved.isExpanded, items: store.items)
    }
}

extension ConnectionStore {
    public struct SourceProblem: LocalizedError {
        let text: String
        public var errorDescription: String? { text }
    }

    // MARK: The list of sources

    public func addSource(_ folder: URL, name: String? = nil) throws {
        let folder = folder.standardizedFileURL
        guard folder.path != fileURL.deletingLastPathComponent().standardizedFileURL.path else {
            throw SourceProblem(text: "The connections of this Mac are in this folder already.")
        }
        guard !sources.contains(where: { $0.saved.path == folder.path }) else {
            throw SourceProblem(text: "\"\(folder.lastPathComponent)\" is in the list already.")
        }
        append(ConnectionSource.Saved(name: name ?? folder.lastPathComponent, path: folder.path))
        writeSources()
    }

    /// Takes the source out of the list. Its folder stays as it is.
    public func removeSource(_ id: UUID) {
        sources.removeAll { $0.id == id }
        writeSources()
    }

    public func renameSource(_ id: UUID, to name: String) {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, let source = source(id) else { return }
        source.saved.name = name
        writeSources()
    }

    public func source(_ id: UUID) -> ConnectionSource? { sources.first { $0.id == id } }

    /// Others may have changed the files.
    public func reloadSources() { for source in sources { source.store.load() } }

    func readSources() {
        guard let sourceDefaults, let data = sourceDefaults.data(forKey: sourcesKey),
              let list = try? JSONDecoder().decode([ConnectionSource.Saved].self, from: data)
        else { return }
        for saved in list { append(saved) }
    }

    private func append(_ saved: ConnectionSource.Saved) {
        let path = saved.path
        sources.append(ConnectionSource(saved) { [weak self] in
            guard let self else { return [] }
            // An id belongs to the first list that has it: this Mac's, then the sources in their order.
            var taken = Self.ids(in: items)
            for source in sources {
                if source.saved.path == path { break }
                taken.formUnion(Self.ids(in: source.store.items))
            }
            return taken
        })
        sources.last?.store.load()
    }

    func writeSources() {
        guard let sourceDefaults, let data = try? JSONEncoder().encode(sources.map(\.saved)) else { return }
        sourceDefaults.set(data, forKey: sourcesKey)
    }

    private var sourcesKey: String { sourceDefaults?.string(forKey: "connections.file") == nil ? "connections.sources" : "trial.connections.sources" }

    // MARK: Which list an item is in

    /// The source that holds the item, or is it; `nil` for this Mac's own list.
    func holder(of id: UUID?) -> ConnectionSource? {
        guard let id, !sources.isEmpty, Self.find(id, in: items) == nil else { return nil }
        return sources.first { $0.id == id || Self.find(id, in: $0.store.items) != nil }
    }

    /// Moves an item from one list to another. It is written there before it goes away here, so it cannot get lost.
    func moveAcross(_ id: UUID, from: ConnectionSource?, to: ConnectionSource?, group: UUID?) throws {
        let old = from?.store ?? self, new = to?.store ?? self
        guard let item = Self.find(id, in: old.items) else { return }
        if let from, !old.isWritable { throw SourceProblem(text: "\"\(from.name)\" can only be read, so nothing can be moved out of it.") }
        let used = Set(Self.connections(in: [item]).map(\.tag))
        for tag in old.tags where used.contains(tag.name) { try new.addTag(name: tag.name, color: tag.color) }
        try new.insert(item, into: group == to?.id ? nil : group)
        try old.removeItem(id)
    }

    // MARK: What a shared file holds

    /// Gives an item whose id is in another list already an id of its own, the same one at every start.
    static func renamed(_ items: [LibraryItem], taken: Set<UUID>, salt: UUID, aliases: inout [UUID: UUID]) -> [LibraryItem] {
        func fresh(_ id: UUID) -> UUID {
            guard taken.contains(id) else { return id }
            let new = ConnectionSource.id(of: salt.uuidString + id.uuidString)
            aliases[new] = id
            return new
        }
        return items.map { item in
            switch item {
            case .connection(var connection):
                connection.id = fresh(connection.id)
                return .connection(connection)
            case .group(var group):
                group.id = fresh(group.id)
                group.items = renamed(group.items, taken: taken, salt: salt, aliases: &aliases)
                return .group(group)
            }
        }
    }

    /// The items as they go into the shared file: with the ids it knows, and all groups open.
    static func original(_ items: [LibraryItem], aliases: [UUID: UUID]) -> [LibraryItem] {
        items.map { item in
            switch item {
            case .connection(var connection):
                connection.id = aliases[connection.id] ?? connection.id
                return .connection(connection)
            case .group(var group):
                group.id = aliases[group.id] ?? group.id
                group.isExpanded = true
                group.items = original(group.items, aliases: aliases)
                return .group(group)
            }
        }
    }

    static func ids(in items: [LibraryItem]) -> Set<UUID> {
        items.reduce(into: []) { all, item in
            all.insert(item.id)
            if case .group(let group) = item { all.formUnion(ids(in: group.items)) }
        }
    }
}
