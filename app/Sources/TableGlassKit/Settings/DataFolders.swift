import Foundation

/// Where the app keeps its files (Preferences > Connections): three folders that can be chosen,
/// for example in a synced folder. A change counts from the next start.
public struct DataFolders {
    public enum Kind: String, CaseIterable, Sendable {
        case connections
        case queries
        case others

        /// What of the app's folder goes along when another one is chosen.
        var contents: [String] {
            switch self {
            case .connections: ["connections.json"]
            case .queries: ["queries", "history", "shared-folders.json", "query-keywords.json"]
            case .others: ["themes", "boards", "recent-files.json"]
            }
        }
    }

    let defaults: UserDefaults
    /// `-connections.file <path>`: another copy of the app's data, for trying things out.
    private let trialFile: URL?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        trialFile = defaults.string(forKey: "connections.file").map { URL(fileURLWithPath: $0) }
    }

    private func key(_ kind: Kind) -> String { (trialFile == nil ? "folders." : "trial.folders.") + kind.rawValue }

    func standard(_ kind: Kind) -> URL {
        guard let trialFile else { return ConnectionStore.standardFileURL().deletingLastPathComponent() }
        let base = trialFile.deletingLastPathComponent()
        return kind == .queries ? base.appendingPathComponent("library", isDirectory: true) : base
    }

    func chosen(_ kind: Kind) -> URL? {
        defaults.string(forKey: key(kind)).map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    func folder(_ kind: Kind) -> URL { chosen(kind) ?? standard(kind) }

    var connectionsFile: URL {
        if let chosen = chosen(.connections) { return chosen.appendingPathComponent("connections.json") }
        return trialFile ?? ConnectionStore.standardFileURL()
    }

    /// Chooses a folder. What the app has so far is copied there, but nothing that is there already is
    /// replaced; the old files stay. `nil` goes back to the app's own folder, as it was left.
    func choose(_ folder: URL?, for kind: Kind) throws {
        guard let folder else { return defaults.removeObject(forKey: key(kind)) }
        let old = self.folder(kind), manager = FileManager.default
        if folder.standardizedFileURL != old.standardizedFileURL {
            for name in kind.contents {
                let source = name == "connections.json" ? connectionsFile : old.appendingPathComponent(name)
                let target = folder.appendingPathComponent(name)
                guard manager.fileExists(atPath: source.path), !manager.fileExists(atPath: target.path) else { continue }
                try manager.copyItem(at: source, to: target)
            }
        }
        defaults.set(folder.path, forKey: key(kind))
    }

    /// The folders the running app uses: read once, at the start.
    @MainActor static let running = Dictionary(uniqueKeysWithValues: Kind.allCases.map { ($0, DataFolders().folder($0)) })
}
