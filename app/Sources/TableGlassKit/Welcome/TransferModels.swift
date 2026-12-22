import Foundation
import Observation

/// The export window: what to include, and the file password.
@MainActor
@Observable
public final class ExportModel: Identifiable {
    public nonisolated let id = UUID()
    public let title: String
    /// Such as "3 connections, 1 group".
    public let summary: String
    public let suggestedName: String
    public var includeDatabasePasswords = false
    public var includeServerPasswords = false
    public var password = ""
    public private(set) var error: String?
    public private(set) var isSaving = false

    @ObservationIgnored private let items: [LibraryItem]
    @ObservationIgnored private let tags: [ConnectionTag]
    @ObservationIgnored private let secrets: SecretStore
    /// Asks where to save; `nil` when the user cancels.
    @ObservationIgnored public var chooseFile: @MainActor (String) async -> URL? = { _ in nil }

    public init(title: String, suggestedName: String, items: [LibraryItem], tags: [ConnectionTag], secrets: SecretStore) {
        self.title = title
        self.suggestedName = suggestedName
        self.items = items
        self.tags = tags
        self.secrets = secrets
        let contents = ConnectionExport.Contents(items: items)
        summary = Self.count(connections: contents.connections.count, groups: contents.groupCount)
    }

    public var includesPasswords: Bool { includeDatabasePasswords || includeServerPasswords }

    static func count(connections: Int, groups: Int) -> String {
        var parts = ["\(connections) connection\(connections == 1 ? "" : "s")"]
        if groups > 0 {
            parts.append("\(groups) group\(groups == 1 ? "" : "s")")
        }
        return parts.joined(separator: ", ")
    }

    /// Asks for the file and writes it. Returns whether a file was written.
    @discardableResult
    public func save() async -> Bool {
        guard !isSaving else { return false }
        isSaving = true
        defer { isSaving = false }
        error = nil
        guard let url = await chooseFile(suggestedName) else { return false }
        do {
            let contents = ConnectionExport.contents(
                of: items, tags: tags, secrets: secrets,
                includeDatabasePasswords: includeDatabasePasswords, includeServerPasswords: includeServerPasswords
            )
            try ConnectionExport.encode(contents, password: password).write(to: url, options: .atomic)
            return true
        } catch {
            self.error = "The file could not be written: \(error.localizedDescription)"
            return false
        }
    }
}

/// Asks for the password of a protected export file.
@MainActor
@Observable
public final class ImportFileModel: Identifiable {
    public nonisolated let id = UUID()
    public let fileName: String
    public var password = "" {
        didSet { error = nil }
    }
    public private(set) var error: String?

    @ObservationIgnored private let data: Data
    @ObservationIgnored public var onImport: @MainActor (ConnectionExport.Contents) -> Void = { _ in }

    public init(fileName: String, data: Data) {
        self.fileName = fileName
        self.data = data
    }

    /// Returns whether the password opened the file.
    @discardableResult
    public func importNow() -> Bool {
        do {
            onImport(try ConnectionExport.decode(data, password: password))
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }
}

/// The tag manager: add and remove custom tags, change a tag's colour.
@MainActor
@Observable
public final class TagManagerModel: Identifiable {
    public nonisolated let id = UUID()
    public var newName = "" {
        didSet { error = nil }
    }
    public var selection: String?
    public private(set) var error: String?

    @ObservationIgnored private let store: ConnectionStore
    /// Told when a tag is removed, so that an open form can drop it.
    @ObservationIgnored public var onRemove: @MainActor (String) -> Void = { _ in }

    /// Colours given to new tags in turn.
    static let palette = ["AF52DE", "FF2D55", "5856D6", "00C7BE", "A2845E", "FFCC00", "8E8E93"]

    public init(store: ConnectionStore) {
        self.store = store
    }

    public var tags: [ConnectionTag] { store.tags }

    public var canRemoveSelection: Bool {
        tags.first { $0.name == selection }.map { !$0.isDefault } ?? false
    }

    /// How many connections carry a tag.
    public func useCount(_ name: String) -> Int {
        store.allConnections.filter { $0.tag == name }.count
    }

    /// Returns whether the tag was added.
    @discardableResult
    public func add() -> Bool {
        let name = newName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else {
            error = "Type a name for the tag."
            return false
        }
        guard !tags.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
            error = "There is already a tag named \"\(name)\"."
            return false
        }
        let custom = tags.filter { !$0.isDefault }.count
        do {
            try store.addTag(name: name, color: Self.palette[custom % Self.palette.count])
            newName = ""
            selection = name
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    public func removeSelection() {
        guard canRemoveSelection, let name = selection else { return }
        do {
            try store.removeTag(name)
            selection = nil
            onRemove(name)
        } catch {
            self.error = error.localizedDescription
        }
    }

    public func setColor(_ name: String, _ hex: String) {
        do {
            try store.setTagColor(name, color: hex)
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Whether a default tag has a colour other than its own.
    public func hasOwnColor(_ tag: ConnectionTag) -> Bool {
        ConnectionTag.defaults.first { $0.name == tag.name }.map { $0.color != tag.color } ?? false
    }

    public func resetColor(_ name: String) {
        do {
            try store.resetTagColor(name)
        } catch {
            self.error = error.localizedDescription
        }
    }
}
