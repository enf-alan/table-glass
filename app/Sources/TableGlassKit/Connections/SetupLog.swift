import Foundation

/// The log of what happens before a connection is made: the SSH tunnel and the bash script
/// ("Help > Enable SSH & Bash Script Log"). It is off until it is turned on. Passwords are never written;
/// what a script prints is.
public final class SetupLog: @unchecked Sendable {
    public static let shared = SetupLog(file: standardFile())

    /// Over this size the older half goes.
    static let largest = 2_000_000

    public let file: URL
    private let defaults: UserDefaults
    private let lock = NSLock()

    init(file: URL, defaults: UserDefaults = .standard) {
        self.file = file
        self.defaults = defaults
    }

    /// `~/Library/Logs/TableGlass`, or beside the list of a trial copy.
    private static func standardFile() -> URL {
        let folder = UserDefaults.standard.string(forKey: "connections.file").map { URL(fileURLWithPath: $0).deletingLastPathComponent() }
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Logs/TableGlass", isDirectory: true)
        return folder.appendingPathComponent("SSH and scripts.log")
    }

    public var isOn: Bool {
        get { defaults.bool(forKey: "log.setup") }
        set { defaults.set(newValue, forKey: "log.setup") }
    }

    public var exists: Bool { FileManager.default.fileExists(atPath: file.path) }

    public func write(_ connection: String, _ text: String, at date: Date = Date()) {
        guard isOn else { return }
        lock.withLock {
            let manager = FileManager.default
            try? manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let old = try? Data(contentsOf: file), old.count > Self.largest {
                let half = old.suffix(Self.largest / 2)
                let start = half.firstIndex(of: 10).map { half.index(after: $0) } ?? half.startIndex
                try? Data(half[start...]).write(to: file)
            }
            if !manager.fileExists(atPath: file.path) {
                manager.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600])
            }
            guard let handle = try? FileHandle(forWritingTo: file) else { return }
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            let time = date.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day().dateTimeSeparator(.space).time(includingFractionalSeconds: true))
            // Further lines stand under the first one.
            let lines = text.trimmingCharacters(in: .newlines).replacingOccurrences(of: "\n", with: "\n    ")
            try? handle.write(contentsOf: Data("\(time) [\(connection)] \(lines)\n".utf8))
        }
    }
}
