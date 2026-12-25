import Foundation

/// The workspaces that were open when the app was quit, window by window. Only which connection and which
/// database it was; what is in the tabs is kept with the connection.
enum OpenWorkspaces {
    private static func key(_ defaults: UserDefaults) -> String {
        // A copy of the app that tries things out remembers its own.
        defaults.string(forKey: "connections.file") == nil ? "workspaces.open" : "trial.workspaces.open"
    }

    static func keep(_ windows: [[(UUID, String?)]], in defaults: UserDefaults = .standard) {
        let lists = windows.map { $0.map { [$0.0.uuidString, $0.1 ?? ""] } }.filter { !$0.isEmpty }
        defaults.set(lists, forKey: key(defaults))
    }

    static func kept(in defaults: UserDefaults = .standard) -> [[(UUID, String?)]] {
        let lists = defaults.array(forKey: key(defaults)) as? [[[String]]] ?? []
        return lists.map { window in
            window.compactMap { entry in
                guard entry.count == 2, let id = UUID(uuidString: entry[0]) else { return nil }
                return (id, entry[1].isEmpty ? nil : entry[1])
            }
        }.filter { !$0.isEmpty }
    }
}
