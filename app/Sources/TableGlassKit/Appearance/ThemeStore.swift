import AppKit
import Foundation
import Observation

/// A theme as it is written in a JSON file. Everything but the name may be missing.
public struct ThemeFile: Codable, Equatable, Sendable {
    public var name: String
    /// "light", "dark", or the id of a built-in style the colours not named here come from.
    public var base: String?
    public var version: String?
    public var author: String?
    public var colors: [String: String]?

    public init(name: String, base: String?, version: String? = "1.0", author: String? = nil, colors: [String: String] = [:]) {
        self.name = name
        self.base = base
        self.version = version
        self.author = author
        self.colors = colors
    }

    public struct Problem: LocalizedError, Equatable {
        public let message: String
        public var errorDescription: String? { message }
    }

    /// The largest file that is read as a theme.
    static let largest = 1_000_000

    public static func read(_ url: URL) throws -> ThemeFile {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size <= largest else { throw Problem(message: "\(url.lastPathComponent) is too large for a theme.") }
        let data = try Data(contentsOf: url)
        guard let file = try? JSONDecoder().decode(ThemeFile.self, from: data) else {
            throw Problem(message: "\(url.lastPathComponent) is not a theme: a theme is a JSON file with a name and colors.")
        }
        guard !file.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Problem(message: "\(url.lastPathComponent) has no name.") }
        if let base = file.base, base != "light", base != "dark", AppStyle.named(base) == nil {
            throw Problem(message: "\(url.lastPathComponent) builds on \"\(base)\", which is not a theme here.")
        }
        for (key, value) in file.colors ?? [:] where ThemeColor(rawValue: key) != nil && !HexColor(value).isValid {
            throw Problem(message: "\(url.lastPathComponent): \"\(value)\" for \(key) is not a color like #1A2B3C.")
        }
        return file
    }

    /// Colours this app does not know are left out.
    public func style(id: String) -> AppStyle {
        let found: AppStyle = switch base {
        case "light": .systemLight
        case "dark": .systemDark
        default: AppStyle.named(base) ?? .systemDark
        }
        var style = found.applying(Dictionary(uniqueKeysWithValues: (colors ?? [:]).compactMap { key, value in
            ThemeColor(rawValue: key).map { ($0, HexColor(value)) }
        }))
        style.id = id
        style.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return style
    }

    /// A file that gives the style back, with every colour written out.
    public init(_ style: AppStyle, author: String? = nil, version: String? = "1.0") {
        self.init(
            name: style.name, base: style.isDark ? "dark" : "light", version: version, author: author,
            colors: Dictionary(uniqueKeysWithValues: ThemeColor.allCases.map { ($0.rawValue, "#" + style.hex($0).hex) })
        )
    }

    public func write(to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(self).write(to: url, options: .atomic)
    }

    /// A file name without what a file system does not take.
    static func fileName(_ name: String) -> String {
        let clean = name.map { "/:\\\u{0}\n".contains($0) ? "-" : String($0) }.joined().trimmingCharacters(in: .whitespaces)
        let start = clean.hasPrefix(".") ? "_" + clean.dropFirst() : clean
        return String(start.isEmpty ? "Theme" : start.prefix(80))
    }
}

/// The themes there are: the plain ones, the built-in ones, the user's own, and those of Git repositories.
/// Own themes are files in the folder `Custom`; colours changed in the others are kept in `changes.json`.
@MainActor
@Observable
public final class ThemeStore {
    public static let shared = ThemeStore(folder: standardFolder())

    public private(set) var custom: [AppStyle] = []
    public private(set) var repositories: [ThemeRepository] = []
    /// Colours the user changed in themes that are not files of their own.
    public private(set) var changes: [String: [ThemeColor: HexColor]] = [:]
    /// What went wrong with a file, to be shown once.
    public var problem: String?

    /// `nil`: nothing is read or written (tests).
    @ObservationIgnored public let folder: URL?
    /// Tests throw their files away themselves instead of filling the Trash.
    @ObservationIgnored var trash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
    @ObservationIgnored private var files: [String: (url: URL, file: ThemeFile)] = [:]

    /// Beside the list of connections, so that a copy of the app that tries things out has its own.
    static func standardFolder() -> URL {
        let list = UserDefaults.standard.string(forKey: "connections.file").map { URL(fileURLWithPath: $0) } ?? ConnectionStore.standardFileURL()
        return list.deletingLastPathComponent().appendingPathComponent("themes", isDirectory: true)
    }

    public init(folder: URL?) {
        self.folder = folder
        load()
    }

    private var customFolder: URL? { folder?.appendingPathComponent("Custom", isDirectory: true) }
    var repositoriesFolder: URL? { folder?.appendingPathComponent("Repositories", isDirectory: true) }
    private var changesFile: URL? { folder?.appendingPathComponent("changes.json") }

    // MARK: Reading

    /// The JSON files of a folder and its subfolders, at most a thousand of them.
    nonisolated static func themeFiles(in folder: URL) -> [URL] {
        let found = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles, .skipsPackageDescendants])
        var urls: [URL] = []
        while let url = found?.nextObject() as? URL, urls.count < 1000 {
            // A link is not followed: it may lead out of the folder.
            if url.pathExtension.lowercased() == "json", (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true { urls.append(url) }
        }
        return urls.sorted { $0.path < $1.path }
    }

    public func load() {
        guard let customFolder, let changesFile else { return }
        files = [:]
        custom = Self.themeFiles(in: customFolder).compactMap { url in
            guard let file = try? ThemeFile.read(url) else { return nil }
            let id = "custom:" + url.deletingPathExtension().lastPathComponent
            files[id] = (url, file)
            return file.style(id: id)
        }
        sortCustom()
        if let data = try? Data(contentsOf: changesFile), let saved = try? JSONDecoder().decode([String: [String: String]].self, from: data) {
            changes = saved.mapValues { colors in
                Dictionary(uniqueKeysWithValues: colors.compactMap { key, value in
                    let color = HexColor(value)
                    return color.isValid ? ThemeColor(rawValue: key).map { ($0, color) } : nil
                })
            }
        }
        loadRepositories()
    }

    private func sortCustom() {
        custom.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func loadRepositories() {
        guard let repositoriesFolder else { return }
        repositories = ThemeRepository.read(in: repositoriesFolder)
    }

    // MARK: Finding

    /// The style with the user's own colours in it, or `nil` when there is none with this id (any more).
    public func style(_ id: String?) -> AppStyle? {
        guard let id else { return nil }
        guard let found = AppStyle.named(id) ?? custom.first(where: { $0.id == id })
            ?? repositories.lazy.flatMap(\.styles).first(where: { $0.id == id })
        else { return nil }
        return found.applying(changes[id] ?? [:])
    }

    /// What a picker of light or of dark themes offers, by where the themes come from.
    public func groups(dark: Bool) -> [(title: String, styles: [AppStyle])] {
        var found: [(String, [AppStyle])] = [
            ("System", AppStyle.system.filter { $0.isDark == dark }),
            ("Built-in", dark ? AppStyle.dark : AppStyle.light),
            ("Custom", custom.filter { $0.isDark == dark }),
        ]
        for repository in repositories { found.append((repository.name, repository.styles.filter { $0.isDark == dark })) }
        return found.filter { !$0.1.isEmpty }
    }

    public var all: [AppStyle] { AppStyle.system + AppStyle.all + custom + repositories.flatMap(\.styles) }

    public func isCustom(_ id: String) -> Bool { custom.contains { $0.id == id } }

    // MARK: Changing colours

    /// Whether the colour differs from what the theme came with.
    public func isChanged(_ key: ThemeColor, in id: String) -> Bool {
        if let file = files[id] { return file.file.colors?[key.rawValue] != nil }
        return changes[id]?[key] != nil
    }

    /// `nil` puts the colour back.
    public func set(_ key: ThemeColor, to color: HexColor?, in id: String) {
        guard color?.isValid ?? true else { return }
        if var entry = files[id], let index = custom.firstIndex(where: { $0.id == id }) {
            var colors = entry.file.colors ?? [:]
            colors[key.rawValue] = color.map { "#" + $0.hex }
            entry.file.colors = colors
            files[id] = entry
            custom[index] = entry.file.style(id: id)
            attempt { try entry.file.write(to: entry.url) }
        } else {
            changes[id, default: [:]][key] = color
            if changes[id]?.isEmpty == true { changes[id] = nil }
            saveChanges()
        }
    }

    private func saveChanges() {
        guard let changesFile, let folder else { return }
        attempt {
            if changes.isEmpty {
                if FileManager.default.fileExists(atPath: changesFile.path) { try FileManager.default.removeItem(at: changesFile) }
                return
            }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(changes.mapValues { Dictionary(uniqueKeysWithValues: $0.map { ($0.key.rawValue, "#" + $0.value.hex) }) })
                .write(to: changesFile, options: .atomic)
        }
    }

    /// The system, built-in and Git themes get their own colours back; custom themes keep theirs.
    public func restoreDefaults() {
        changes = [:]
        saveChanges()
    }

    private func attempt(_ work: () throws -> Void) {
        do { try work() } catch { problem = "The theme could not be saved: \(error.localizedDescription)" }
    }

    // MARK: Own themes

    private func freeName(_ wanted: String) -> String {
        let taken = Set(all.map { $0.name.lowercased() })
        guard taken.contains(wanted.lowercased()) else { return wanted }
        return (2...).lazy.map { "\(wanted) \($0)" }.first { !taken.contains($0.lowercased()) }!
    }

    @discardableResult
    private func add(_ file: ThemeFile) throws -> AppStyle {
        guard let customFolder else { throw ThemeFile.Problem(message: "There is no folder for themes.") }
        var file = file
        file.name = freeName(file.name.trimmingCharacters(in: .whitespacesAndNewlines))
        try FileManager.default.createDirectory(at: customFolder, withIntermediateDirectories: true)
        let stem = ThemeFile.fileName(file.name)
        var url = customFolder.appendingPathComponent(stem + ".json")
        var number = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = customFolder.appendingPathComponent("\(stem) \(number).json")
            number += 1
        }
        try file.write(to: url)
        let id = "custom:" + url.deletingPathExtension().lastPathComponent
        files[id] = (url, file)
        let style = file.style(id: id)
        custom.append(style)
        sortCustom()
        return style
    }

    /// A custom theme that starts as a copy.
    @discardableResult
    public func duplicate(_ id: String) -> AppStyle? {
        guard let style = style(id) else { return nil }
        // A built-in base keeps the file small and "Reset" meaningful; the rest is copied colour by colour.
        let file: ThemeFile
        if let own = files[id]?.file {
            file = ThemeFile(name: style.name + " copy", base: own.base, author: own.author, colors: own.colors ?? [:])
        } else if AppStyle.named(id) != nil {
            file = ThemeFile(name: style.name + " copy", base: id, colors: Dictionary(uniqueKeysWithValues: (changes[id] ?? [:]).map { ($0.key.rawValue, "#" + $0.value.hex) }))
        } else {
            var copy = ThemeFile(style)
            copy.name = style.name + " copy"
            file = copy
        }
        do { return try add(file) } catch {
            problem = "The theme could not be copied: \(error.localizedDescription)"
            return nil
        }
    }

    public func rename(_ id: String, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, var entry = files[id], entry.file.name != name, let index = custom.firstIndex(where: { $0.id == id }) else { return }
        entry.file.name = freeName(name)
        files[id] = entry
        custom[index].name = entry.file.name
        sortCustom()
        attempt { try entry.file.write(to: entry.url) }
    }

    /// Own themes go to the Trash.
    public func delete(_ id: String) {
        guard let entry = files[id] else { return }
        do {
            try trash(entry.url)
            files[id] = nil
            custom.removeAll { $0.id == id }
        } catch {
            problem = "The theme could not be deleted: \(error.localizedDescription)"
        }
    }

    // MARK: Files

    public func export(_ id: String, to url: URL) throws {
        guard let style = style(id) else { return }
        try ThemeFile(style, author: files[id]?.file.author).write(to: url)
    }

    /// Every theme as a file of its own in a new folder "themes".
    @discardableResult
    public func exportAll(into parent: URL) throws -> URL {
        var target = parent.appendingPathComponent("themes", isDirectory: true)
        var number = 2
        while FileManager.default.fileExists(atPath: target.path) {
            target = parent.appendingPathComponent("themes \(number)", isDirectory: true)
            number += 1
        }
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        var used: Set<String> = []
        for style in all {
            let stem = ThemeFile.fileName(style.name)
            // Two themes may share a name, one light and one dark.
            var name = stem
            if used.contains(name.lowercased()) { name = "\(stem) (\(style.isDark ? "dark" : "light"))" }
            var number = 2
            while used.contains(name.lowercased()) { name = "\(stem) \(number)"; number += 1 }
            used.insert(name.lowercased())
            try export(style.id, to: target.appendingPathComponent(name + ".json"))
        }
        return target
    }

    /// Takes over the theme files among `urls` and in the folders among them. Returns what was added.
    @discardableResult
    public func importThemes(_ urls: [URL]) -> [AppStyle] {
        var added: [AppStyle] = [], problems: [String] = []
        for url in urls {
            var isFolder: ObjCBool = false
            FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder)
            let found = isFolder.boolValue ? Self.themeFiles(in: url) : [url]
            if found.isEmpty { problems.append("\(url.lastPathComponent) holds no theme files.") }
            for file in found {
                do { added.append(try add(ThemeFile.read(file))) } catch { problems.append(error.localizedDescription) }
            }
        }
        if !problems.isEmpty {
            problem = (added.isEmpty ? "" : "\(added.count) imported. ") + problems.prefix(5).joined(separator: "\n") + (problems.count > 5 ? "\nand \(problems.count - 5) more" : "")
        }
        return added
    }
}
