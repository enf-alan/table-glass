import Foundation
import Observation

/// How the Queries list is sorted. Folders always come first.
public enum QuerySort: String, CaseIterable, Sendable {
    case name = "Name"
    case created = "Date Created"
    case modified = "Date Modified"
}

/// How long the statements of the history are kept, for every connection.
public enum HistoryKeep: Int, CaseIterable, Sendable {
    case forever = 0
    case oneYear = 1
    case twoYears = 2
    case threeYears = 3

    public var label: String {
        switch self {
        case .forever: "Forever"
        case .oneYear: "1 year"
        default: "\(rawValue) years"
        }
    }

    /// Entries before this time are older than what is kept.
    public func limit(now: Date = Date()) -> Date? {
        self == .forever ? nil : Calendar.current.date(byAdding: .year, value: -rawValue, to: now)
    }
}

/// The choices of the Queries and History lists, for every connection; kept on this Mac.
@MainActor
@Observable
public final class LibrarySettings {
    public static let shared = LibrarySettings()
    @ObservationIgnored private let defaults: UserDefaults

    public var querySort: QuerySort { didSet { defaults.set(querySort.rawValue, forKey: "queries.sort") } }
    /// Write the file of a query after it runs, is laid out or its tab is closed.
    public var autoSaves: Bool { didSet { defaults.set(autoSaves, forKey: "queries.autoSaves") } }
    /// The notice about saving by itself was shown.
    public var toldAutoSave: Bool { didSet { defaults.set(toldAutoSave, forKey: "queries.toldAutoSave") } }
    /// Put the values from before an update or a delete into the history too.
    public var logsOriginals: Bool { didSet { defaults.set(logsOriginals, forKey: "history.logsOriginals") } }
    public var keep: HistoryKeep { didSet { defaults.set(keep.rawValue, forKey: "history.keep") } }
    /// "Keep everything" was answered to the question about a large history.
    public var keepsLarge: Bool { didSet { defaults.set(keepsLarge, forKey: "history.keepsLarge") } }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        querySort = defaults.string(forKey: "queries.sort").flatMap(QuerySort.init) ?? .name
        autoSaves = defaults.bool(forKey: "queries.autoSaves")
        toldAutoSave = defaults.bool(forKey: "queries.toldAutoSave")
        logsOriginals = defaults.bool(forKey: "history.logsOriginals")
        keep = HistoryKeep(rawValue: defaults.integer(forKey: "history.keep")) ?? .forever
        keepsLarge = defaults.bool(forKey: "history.keepsLarge")
    }
}

/// A folder in the Queries list. A shared one lies elsewhere on the disk and was added to the list.
public struct QueryFolder: Identifiable, Equatable, Sendable {
    public let url: URL
    public let isShared: Bool
    public var id: String { url.path }
    public var name: String { url.lastPathComponent }
}

/// The words that make a saved query show up while typing.
public struct QueryKeywords: Codable, Equatable, Sendable {
    public var words: String
    public var suggests: Bool

    public var list: [String] {
        words.split(whereSeparator: { $0 == "," || $0.isWhitespace }).map(String.init)
    }
}

/// A line of the Queries list.
public struct QueryLine: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case folder(QueryFolder, isOpen: Bool)
        case query(SavedQuery)
    }
    public let kind: Kind
    public let depth: Int
    public var id: String {
        switch kind {
        case .folder(let folder, _): folder.id
        case .query(let query): query.id
        }
    }
}

extension QueryLibrary {
    /// A shared folder may be a whole disk: no more than this is read.
    static let mostFiles = 5000
    static let deepest = 12

    struct Contents {
        var folders: [QueryFolder] = []
        var queries: [SavedQuery] = []
    }

    /// Reads a folder and those in it. Links are not followed, so it cannot go round in circles.
    func read(_ folder: URL, depth: Int = 0, count: inout Int, into tree: inout [String: Contents]) {
        guard depth < Self.deepest, count < Self.mostFiles else { return }
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .creationDateKey, .contentModificationDateKey]
        let found = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants])) ?? []
        var contents = Contents()
        for file in found {
            // By name from the folder, so the path is written the same way every time.
            let url = folder.appendingPathComponent(file.lastPathComponent)
            guard let values = try? file.resourceValues(forKeys: Set(keys)), values.isSymbolicLink != true else { continue }
            count += 1
            guard count < Self.mostFiles else { break }
            if values.isDirectory == true {
                contents.folders.append(QueryFolder(url: url, isShared: false))
                read(url, depth: depth + 1, count: &count, into: &tree)
            } else if url.pathExtension.lowercased() == "sql" {
                contents.queries.append(SavedQuery(url: url, created: values.creationDate ?? .distantPast, modified: values.contentModificationDate ?? .distantPast))
            }
        }
        tree[folder.path] = contents
    }

    private func sorted(_ queries: [SavedQuery]) -> [SavedQuery] {
        let byName = queries.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        // The newest first.
        return switch settings.querySort {
        case .name: byName
        case .created: byName.sorted { $0.created > $1.created }
        case .modified: byName.sorted { $0.modified > $1.modified }
        }
    }

    /// The lines of the list: the folders with what is in the open ones, then the queries. A search shows the
    /// queries that match, from every folder.
    public func lines(matching search: TextSearch, open: Set<String>) -> [QueryLine] {
        guard search.text.isEmpty else {
            return sorted(saved(matching: search)).map { QueryLine(kind: .query($0), depth: 0) }
        }
        var lines: [QueryLine] = []
        func add(_ folder: URL, extra: [QueryFolder], depth: Int) {
            let contents = tree[folder.path] ?? Contents()
            for inner in contents.folders.sorted(by: { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) + extra {
                let isOpen = open.contains(inner.id)
                lines.append(QueryLine(kind: .folder(inner, isOpen: isOpen), depth: depth))
                if isOpen { add(inner.url, extra: [], depth: depth + 1) }
            }
            lines += sorted(contents.queries).map { QueryLine(kind: .query($0), depth: depth) }
        }
        add(queriesFolder, extra: shared, depth: 0)
        return lines
    }

    /// How many queries lie in a folder and those in it.
    public func count(in folder: QueryFolder) -> Int {
        saved.count { $0.url.path.hasPrefix(folder.url.path + "/") }
    }

    /// Every folder of the list, the shared ones last.
    public var allFolders: [QueryFolder] {
        tree.values.flatMap(\.folders).sorted { $0.url.path.localizedStandardCompare($1.url.path) == .orderedAscending } + shared
    }

    /// The folder a query lies in; `nil` for the top of the list.
    public func folder(of query: SavedQuery) -> QueryFolder? {
        let parent = query.url.deletingLastPathComponent().path
        return allFolders.first { $0.url.path == parent }
    }

    // MARK: Changes

    static func clean(_ name: String, what: String) throws -> String {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { throw ConnectionFailure("Give the \(what) a name.") }
        guard !clean.contains("/"), !clean.contains(":"), !clean.hasPrefix(".") else {
            throw ConnectionFailure("A name cannot contain \"/\" or \":\" and cannot start with a dot.")
        }
        return clean
    }

    @discardableResult
    public func makeFolder(named name: String, in parent: URL? = nil) throws -> QueryFolder {
        let clean = try Self.clean(name, what: "folder")
        let url = (parent ?? queriesFolder).appendingPathComponent(clean, isDirectory: true)
        guard !FileManager.default.fileExists(atPath: url.path) else { throw ConnectionFailure("There is already something named \"\(clean)\" here.") }
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        } catch {
            throw ConnectionFailure("The folder could not be made: \(error.localizedDescription)")
        }
        reloadSaved()
        return QueryFolder(url: url, isShared: false)
    }

    public func rename(_ folder: QueryFolder, to name: String) throws -> URL {
        let clean = try Self.clean(name, what: "folder")
        let url = folder.url.deletingLastPathComponent().appendingPathComponent(clean, isDirectory: true)
        guard url.path != folder.url.path else { return url }
        try move(folder.url, to: url, called: folder.name)
        return url
    }

    /// Moves a query or a folder into a folder; `nil` is the top of the list.
    public func move(_ file: URL, into folder: URL?) throws -> URL {
        let target = folder ?? queriesFolder
        guard target.path != file.path, !target.path.hasPrefix(file.path + "/") else { throw ConnectionFailure("A folder cannot be moved into itself.") }
        let url = target.appendingPathComponent(file.lastPathComponent)
        guard url.path != file.path else { return url }
        try move(file, to: url, called: file.deletingPathExtension().lastPathComponent)
        return url
    }

    private func move(_ old: URL, to new: URL, called name: String) throws {
        // Only a change of capitals finds its own name taken.
        if FileManager.default.fileExists(atPath: new.path), new.path.lowercased() != old.path.lowercased() {
            throw ConnectionFailure("There is already something named \"\(new.deletingPathExtension().lastPathComponent)\" there.")
        }
        do {
            try FileManager.default.moveItem(at: old, to: new)
        } catch {
            throw ConnectionFailure("\"\(name)\" could not be moved: \(error.localizedDescription)")
        }
        keywordsMoved(from: old, to: new)
        reloadSaved()
    }

    /// Moves a folder to the Trash. A shared one is only taken off the list.
    public func delete(_ folder: QueryFolder) throws {
        if folder.isShared {
            shared.removeAll { $0.id == folder.id }
            writeShared()
        } else {
            do {
                try trash(folder.url)
            } catch {
                throw ConnectionFailure("The folder could not be moved to the Trash: \(error.localizedDescription)")
            }
        }
        reloadSaved()
    }

    // MARK: Shared folders

    private var sharedFile: URL { folder.appendingPathComponent("shared-folders.json") }

    public func addShared(_ url: URL) throws {
        let path = url.standardizedFileURL.path
        guard !shared.contains(where: { $0.url.path == path }) else { throw ConnectionFailure("\"\(url.lastPathComponent)\" is in the list already.") }
        guard path != queriesFolder.path, !path.hasPrefix(queriesFolder.path + "/"), !queriesFolder.path.hasPrefix(path + "/") else {
            throw ConnectionFailure("This folder is part of the queries folder, whose queries are listed already.")
        }
        shared.append(QueryFolder(url: URL(fileURLWithPath: path, isDirectory: true), isShared: true))
        writeShared()
        reloadSaved()
    }

    func readShared() {
        let paths = (try? Data(contentsOf: sharedFile)).flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? []
        shared = paths.map { QueryFolder(url: URL(fileURLWithPath: $0, isDirectory: true), isShared: true) }
    }

    private func writeShared() {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(shared.map(\.url.path)) { try? data.write(to: sharedFile, options: .atomic) }
    }

    // MARK: Import

    /// Copies SQL files into the list; a taken name gets a number.
    @discardableResult
    public func importQueries(_ files: [URL], into folder: URL? = nil) throws -> [SavedQuery] {
        var made: [SavedQuery] = []
        for file in files {
            let text = try Self.text(of: file)
            let name = file.deletingPathExtension().lastPathComponent
            var free = name
            var number = 2
            while FileManager.default.fileExists(atPath: (folder ?? queriesFolder).appendingPathComponent(free + ".sql").path) {
                free = "\(name) \(number)"
                number += 1
            }
            made.append(try save(name: free, text: text, in: folder))
        }
        return made
    }

    // MARK: Keywords

    private var keywordsFile: URL { folder.appendingPathComponent("query-keywords.json") }

    func readKeywords() {
        keywords = (try? Data(contentsOf: keywordsFile)).flatMap { try? JSONDecoder().decode([String: QueryKeywords].self, from: $0) } ?? [:]
    }

    private func writeKeywords() {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(keywords) { try? data.write(to: keywordsFile, options: .atomic) }
    }

    /// Queries of the list are named by their place in it, so the list can be moved to another Mac.
    private func keywordsKey(_ url: URL) -> String {
        let top = queriesFolder.path + "/"
        return url.path.hasPrefix(top) ? String(url.path.dropFirst(top.count)) : url.path
    }

    public func keywords(of url: URL) -> QueryKeywords { keywords[keywordsKey(url)] ?? QueryKeywords(words: "", suggests: false) }

    public func setKeywords(_ new: QueryKeywords, of url: URL) {
        let key = keywordsKey(url)
        let value = new.list.isEmpty ? nil : new
        guard keywords[key] != value else { return }
        keywords[key] = value
        writeKeywords()
    }

    func keywordsMoved(from old: URL, to new: URL) {
        let from = keywordsKey(old), to = keywordsKey(new)
        var changed = false
        for (key, value) in keywords where key == from || key.hasPrefix(from + "/") {
            keywords[key] = nil
            keywords[to + key.dropFirst(from.count)] = value
            changed = true
        }
        if changed { writeKeywords() }
    }

    /// The queries to suggest, with the word that finds each.
    public var snippets: [QuerySnippet] {
        guard keywords.contains(where: { $0.value.suggests }) else { return [] }
        return saved.flatMap { query -> [QuerySnippet] in
            let own = keywords(of: query.url)
            return own.suggests ? own.list.map { QuerySnippet(word: $0, name: query.name, file: query.url) } : []
        }
    }
}
