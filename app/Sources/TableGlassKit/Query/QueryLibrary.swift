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
    public var created = Date.distantPast
    public var modified = Date.distantPast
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
    /// The queries of every folder, by name.
    public private(set) var saved: [SavedQuery] = []
    /// What each folder holds, by its path (see QueryFolders.swift).
    var tree: [String: Contents] = [:]
    public internal(set) var shared: [QueryFolder] = []
    var keywords: [String: QueryKeywords] = [:]
    @ObservationIgnored public let settings: LibrarySettings
    /// Puts a file into the Trash; tests put it elsewhere.
    @ObservationIgnored var trash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }

    /// With more entries than this the list asks how long to keep them.
    public static let largeHistory = 10_000

    public init(folder: URL, connectionID: UUID, settings: LibrarySettings = .shared) {
        self.folder = folder
        self.connectionID = connectionID
        self.settings = settings
        if let data = try? Data(contentsOf: historyFile) {
            history = Self.entries(in: data).reversed()
        } else if let data = try? Data(contentsOf: oldHistoryFile) {
            // The file of earlier versions, which was written anew for every query.
            history = Self.entries(in: data)
            if writeHistory() { try? FileManager.default.removeItem(at: oldHistoryFile) }
        }
        readShared()
        readKeywords()
        reloadSaved()
    }

    /// `~/Library/Application Support/TableGlass`
    public static func standardFolder() -> URL {
        ConnectionStore.standardFileURL().deletingLastPathComponent()
    }

    public var queriesFolder: URL { folder.appendingPathComponent("queries", isDirectory: true) }
    public var historyFile: URL { folder.appendingPathComponent("history", isDirectory: true).appendingPathComponent("\(connectionID.uuidString).jsonl") }
    private var oldHistoryFile: URL { historyFile.deletingPathExtension().appendingPathExtension("json") }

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

    /// One entry on each line, the oldest first, so that a new one is only added at the end.
    private static let lineEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    /// The entries of a history file, in the order of the file: one on each line, or a list. A line that cannot
    /// be read (the app was stopped while writing it) is left out.
    static func entries(in data: Data) -> [HistoryEntry] {
        if let list = try? decoder.decode([HistoryEntry].self, from: data) { return list }
        return data.split(separator: 10).compactMap { try? decoder.decode(HistoryEntry.self, from: Data($0)) }
    }

    private static func lines(_ entries: [HistoryEntry]) -> Data {
        var data = Data()
        for entry in entries.reversed() {
            guard let line = try? lineEncoder.encode(entry) else { continue }
            data.append(line)
            data.append(10)
        }
        return data
    }

    // MARK: History

    public func record(_ sql: String, at time: Date = Date()) {
        let text = sql.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let entry = HistoryEntry(time: time, sql: text)
        history.insert(entry, at: 0)
        // The end of the file is enough, however long the history is.
        if let file = try? FileHandle(forWritingTo: historyFile) {
            defer { try? file.close() }
            if (try? file.seekToEnd()) != nil, (try? file.write(contentsOf: Self.lines([entry]))) != nil { return }
        }
        writeHistory()
    }

    /// The entries from before this time go to the Trash as a file, and out of the list.
    /// When the file cannot be put there, they stay.
    @discardableResult
    public func moveToTrash(olderThan limit: Date) throws -> Int {
        let old = history.filter { $0.time < limit }
        guard !old.isEmpty else { return 0 }
        let day = limit.formatted(.iso8601.year().month().day())
        let file = historyFile.deletingLastPathComponent().appendingPathComponent("TableGlass history before \(day) \(connectionID.uuidString.prefix(8)).jsonl")
        do {
            try Self.lines(old).write(to: file, options: .atomic)
            try trash(file)
        } catch {
            try? FileManager.default.removeItem(at: file)
            throw ConnectionFailure("The older history could not be moved to the Trash: \(error.localizedDescription)")
        }
        history.removeAll { $0.time < limit }
        writeHistory()
        return old.count
    }

    public func countOlder(than limit: Date) -> Int { history.count { $0.time < limit } }

    /// Adds the entries of a history file, or the statements of a SQL file. Returns how many are new.
    @discardableResult
    public func importHistory(_ file: URL) throws -> Int {
        let new: [HistoryEntry]
        if ["json", "jsonl"].contains(file.pathExtension.lowercased()) {
            guard let data = try? Data(contentsOf: file) else { throw ConnectionFailure("\(file.lastPathComponent) could not be read.") }
            let known = Set(history.map(\.id))
            var seen = Set<UUID>()
            let found = Self.entries(in: data)
            guard !found.isEmpty else { throw ConnectionFailure("\(file.lastPathComponent) holds no history of TableGlass.") }
            new = found.filter { !known.contains($0.id) && seen.insert($0.id).inserted }
        } else {
            let text = try Self.text(of: file)
            let now = Date()
            new = SQLScanner.statements(in: text).map { HistoryEntry(time: now, sql: (text as NSString).substring(with: $0)) }.reversed()
            guard !new.isEmpty else { throw ConnectionFailure("\(file.lastPathComponent) holds no statement.") }
        }
        history = (new + history).sorted { $0.time > $1.time }
        writeHistory()
        return new.count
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

    @discardableResult
    private func writeHistory() -> Bool {
        // History is a convenience: a disk that cannot be written does not stop a query.
        try? FileManager.default.createDirectory(at: historyFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        return (try? Self.lines(history).write(to: historyFile, options: .atomic)) != nil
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
        var found: [String: Contents] = [:]
        var count = 0
        read(queriesFolder, count: &count, into: &found)
        for folder in shared {
            // Each has its own limit, so that a large one does not hide the others.
            count = 0
            read(folder.url, count: &count, into: &found)
        }
        tree = found
        saved = found.values.flatMap(\.queries).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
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
    private func file(named name: String, in folder: URL?, replacing old: URL? = nil) throws -> URL {
        let clean = try Self.clean(name, what: "query")
        let url = (folder ?? queriesFolder).appendingPathComponent(clean.lowercased().hasSuffix(".sql") ? clean : clean + ".sql")
        if FileManager.default.fileExists(atPath: url.path), url.path.lowercased() != old?.path.lowercased() {
            throw ConnectionFailure("There is already a saved query named \"\(url.deletingPathExtension().lastPathComponent)\".")
        }
        return url
    }

    @discardableResult
    public func save(name: String, text: String, in folder: URL? = nil) throws -> SavedQuery {
        let url = try file(named: name, in: folder)
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url, options: .atomic)
        } catch {
            throw ConnectionFailure("The query could not be saved: \(error.localizedDescription)")
        }
        reloadSaved()
        return SavedQuery(url: url)
    }

    @discardableResult
    public func rename(_ query: SavedQuery, to name: String) throws -> SavedQuery {
        let url = try file(named: name, in: query.url.deletingLastPathComponent(), replacing: query.url)
        guard url != query.url else { return query }
        do {
            try FileManager.default.moveItem(at: query.url, to: url)
        } catch {
            throw ConnectionFailure("The query could not be renamed: \(error.localizedDescription)")
        }
        keywordsMoved(from: query.url, to: url)
        reloadSaved()
        return SavedQuery(url: url)
    }

    /// Moves the file to the Trash, so a wrong delete can be taken back in Finder.
    public func delete(_ query: SavedQuery) throws {
        do {
            do {
                try trash(query.url)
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
