import Foundation
import Observation

/// A statement that was run from the editor.
public struct HistoryEntry: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let time: Date
    public let sql: String

    public init(id: UUID = UUID(), time: Date = Date(), sql: String) {
        self.id = id
        self.time = time
        self.sql = sql
    }
}

/// A query saved as a `.sql` file in the queries folder.
public struct SavedQuery: Identifiable, Equatable, Sendable {
    public let url: URL
    public var id: String { url.path }
    public var name: String { url.deletingPathExtension().lastPathComponent }
}

/// The history of one connection and the saved queries (shared by all connections), kept as files.
@MainActor
@Observable
public final class QueryLibrary {
    /// Holds `history/<connection>.json` and `queries/*.sql`.
    public let folder: URL
    public let connectionID: UUID
    /// Newest first.
    public private(set) var history: [HistoryEntry] = []
    /// By name.
    public private(set) var saved: [SavedQuery] = []

    public static let historyLimit = 5000

    public init(folder: URL, connectionID: UUID) {
        self.folder = folder
        self.connectionID = connectionID
        if let data = try? Data(contentsOf: historyFile), let entries = try? Self.decoder.decode([HistoryEntry].self, from: data) {
            history = entries
        }
        reloadSaved()
    }

    /// `~/Library/Application Support/TableGlass`
    public static func standardFolder() -> URL {
        ConnectionStore.standardFileURL().deletingLastPathComponent()
    }

    public var queriesFolder: URL { folder.appendingPathComponent("queries", isDirectory: true) }
    public var historyFile: URL { folder.appendingPathComponent("history", isDirectory: true).appendingPathComponent("\(connectionID.uuidString).json") }

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted]
        return encoder
    }()

    // MARK: History

    public func record(_ sql: String, at time: Date = Date()) {
        let text = sql.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        history.insert(HistoryEntry(time: time, sql: text), at: 0)
        if history.count > Self.historyLimit {
            history.removeLast(history.count - Self.historyLimit)
        }
        writeHistory()
    }

    public func deleteHistory(_ id: UUID) {
        history.removeAll { $0.id == id }
        writeHistory()
    }

    public func clearHistory() {
        history = []
        writeHistory()
    }

    public func history(matching search: String) -> [HistoryEntry] {
        let needle = search.trimmingCharacters(in: .whitespaces)
        return needle.isEmpty ? history : history.filter { $0.sql.localizedCaseInsensitiveContains(needle) }
    }

    public func history(matching search: TextSearch) -> [HistoryEntry] {
        guard !search.text.isEmpty else { return history }
        guard let matcher = search.matcher() else { return [] }
        return history.filter { matcher.matches($0.sql) }
    }

    private func writeHistory() {
        // History is a convenience: a disk that cannot be written does not stop a query.
        try? FileManager.default.createDirectory(at: historyFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? Self.encoder.encode(history) {
            try? data.write(to: historyFile, options: .atomic)
        }
    }

    // MARK: The text of the editor tabs

    /// The last text of the first editor tab, the second, and so on.
    private var tabsFile: URL { historyFile.deletingPathExtension().appendingPathExtension("tabs.json") }

    private var keptTexts: [String] {
        (try? Data(contentsOf: tabsFile)).flatMap { try? Self.decoder.decode([String].self, from: $0) } ?? []
    }

    public func keptText(ofTab position: Int) -> String {
        let texts = keptTexts
        return texts.indices.contains(position) ? texts[position] : ""
    }

    public func keep(_ text: String, ofTab position: Int) {
        var texts = keptTexts
        while texts.count <= position { texts.append("") }
        guard texts[position] != text else { return }
        texts[position] = text
        while texts.last?.isEmpty == true { texts.removeLast() }
        try? FileManager.default.createDirectory(at: tabsFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? Self.encoder.encode(texts) { try? data.write(to: tabsFile, options: .atomic) }
    }

    // MARK: Saved queries

    public func reloadSaved() {
        let files = (try? FileManager.default.contentsOfDirectory(at: queriesFolder, includingPropertiesForKeys: nil)) ?? []
        saved = files.filter { $0.pathExtension.lowercased() == "sql" }
            .map { SavedQuery(url: $0) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    public func saved(matching search: String) -> [SavedQuery] {
        let needle = search.trimmingCharacters(in: .whitespaces)
        return needle.isEmpty ? saved : saved.filter { $0.name.localizedCaseInsensitiveContains(needle) }
    }

    public func saved(matching search: TextSearch) -> [SavedQuery] {
        guard !search.text.isEmpty else { return saved }
        guard let matcher = search.matcher() else { return [] }
        return saved.filter { matcher.matches($0.name) }
    }

    /// The file a query of this name is kept in; throws when the name cannot be a file name or is taken.
    private func file(named name: String, replacing old: URL? = nil) throws -> URL {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { throw ConnectionFailure("Give the query a name.") }
        guard !clean.contains("/"), !clean.contains(":"), !clean.hasPrefix(".") else {
            throw ConnectionFailure("A name cannot contain \"/\" or \":\" and cannot start with a dot.")
        }
        let url = queriesFolder.appendingPathComponent(clean.lowercased().hasSuffix(".sql") ? clean : clean + ".sql")
        if FileManager.default.fileExists(atPath: url.path), url.path.lowercased() != old?.path.lowercased() {
            throw ConnectionFailure("There is already a saved query named \"\(url.deletingPathExtension().lastPathComponent)\".")
        }
        return url
    }

    @discardableResult
    public func save(name: String, text: String) throws -> SavedQuery {
        let url = try file(named: name)
        do {
            try FileManager.default.createDirectory(at: queriesFolder, withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url, options: .atomic)
        } catch {
            throw ConnectionFailure("The query could not be saved: \(error.localizedDescription)")
        }
        reloadSaved()
        return SavedQuery(url: url)
    }

    @discardableResult
    public func rename(_ query: SavedQuery, to name: String) throws -> SavedQuery {
        let url = try file(named: name, replacing: query.url)
        guard url != query.url else { return query }
        do {
            try FileManager.default.moveItem(at: query.url, to: url)
        } catch {
            throw ConnectionFailure("The query could not be renamed: \(error.localizedDescription)")
        }
        reloadSaved()
        return SavedQuery(url: url)
    }

    /// Moves the file to the Trash, so a wrong delete can be taken back in Finder.
    public func delete(_ query: SavedQuery) throws {
        do {
            do {
                try FileManager.default.trashItem(at: query.url, resultingItemURL: nil)
            } catch {
                try FileManager.default.removeItem(at: query.url)
            }
        } catch {
            throw ConnectionFailure("The query could not be deleted: \(error.localizedDescription)")
        }
        reloadSaved()
    }

    public static func text(of url: URL) throws -> String {
        do {
            let data = try Data(contentsOf: url)
            guard data.count <= 20_000_000 else { throw ConnectionFailure("\(url.lastPathComponent) is larger than 20 MB. Run a file that large with Import instead.") }
            if let text = String(data: data, encoding: .utf8) { return text }
            if let text = String(data: data, encoding: .utf16) { return text }
            return String(decoding: data, as: UTF8.self)
        } catch let failure as ConnectionFailure {
            throw failure
        } catch {
            throw ConnectionFailure("\(url.lastPathComponent) could not be read: \(error.localizedDescription)")
        }
    }
}
