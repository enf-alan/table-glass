import CryptoKit
import Foundation

/// A connection URL that another app, Finder or the shell asks to open. It is not added to the connection list.
/// Besides the options of `ConnectionURL` it can say where to go once connected:
///
/// - `windowMode`: `isolated` (a window of its own, the default) or `tabbed` (a workspace of the front window)
/// - `lazyload`: the items of the other schemas are read only when they are opened
/// - `schema`, and `table`, `view` or `item`: what to open
/// - `column`, `operation` or `operator`, `value`: a filter on it
/// - `condition`, `raw` or `query`: a filter written by hand
public struct ConnectionLink: Equatable, Sendable {
    public var connection: SavedConnection
    public var password: String?
    public var sshPassword: String?
    public var opensInFrontWindow = false
    public var landing = Landing()

    /// Where to go in the workspace.
    public struct Landing: Equatable, Sendable {
        public var loadsLazily = false
        public var schema: String?
        public var item: String?
        public var filter: Filter?

        public init() {}
    }

    public enum Filter: Equatable, Sendable {
        case compare(column: String, GridFilterOperator, value: String)
        case raw(String)
    }

    public struct UnknownOperation: LocalizedError, Equatable {
        public let text: String
        public var errorDescription: String? { "The link asks for a filter with \"\(text)\", which is not one of the filter bar's operators." }
    }

    /// The names of these options, which are not part of the address.
    static let options: Set<String> = [
        "windowMode", "lazyload", "schema", "table", "view", "item", "column", "operation", "operator", "value", "condition", "raw", "query",
    ]

    public init(_ text: String) throws {
        let parsed = try ConnectionURL.parse(text)
        connection = parsed.connection
        password = parsed.password
        sshPassword = parsed.sshPassword
        if connection.driver == .mongodb {
            // The password is kept apart from the address, as for a saved connection.
            (connection.url, password) = ConnectionURL.splitPassword(connection.url)
        }
        connection.id = Self.id(of: connection)

        let query = ConnectionURL.options(of: text)
        func first(_ names: String...) -> String? { names.lazy.compactMap { query[$0] }.first { !$0.isEmpty } }
        opensInFrontWindow = first("windowMode")?.lowercased() == "tabbed"
        landing.loadsLazily = first("lazyload").map(ConnectionURL.isTrue) ?? false
        landing.schema = first("schema")
        landing.item = first("table", "view", "item")
        if let raw = first("condition", "raw", "query") {
            landing.filter = .raw(raw)
        } else if let column = first("column") {
            landing.filter = .compare(column: column, try Self.operation(first("operation", "operator") ?? "="), value: query["value"] ?? "")
        }
    }

    /// A SQLite file, opened from Finder.
    public init(file: URL) {
        connection = SavedConnection(driver: .sqlite)
        connection.filePath = file.path
        connection.name = file.lastPathComponent
        connection.id = Self.id(of: connection)
    }

    /// The same link always gets the same id, so that its history and pins are found again.
    private static func id(of c: SavedConnection) -> UUID {
        let place = [c.driver.rawValue, KnownTargets.target(of: c), c.user, c.database, c.filePath, c.driver == .mongodb ? c.url : ""].joined(separator: "\n")
        let bytes = Array(SHA256.hash(data: Data(place.utf8)))
        return NSUUID(uuidBytes: bytes) as UUID
    }

    private static func operation(_ text: String) throws -> GridFilterOperator {
        let wanted = text.trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: "_", with: " ")
        let others: [String: GridFilterOperator] = ["!=": .notEqual, "==": .equal, "starts with": .hasPrefix, "ends with": .hasSuffix]
        guard let found = GridFilterOperator.allCases.first(where: { $0.rawValue.lowercased() == wanted }) ?? others[wanted] else {
            throw UnknownOperation(text: text)
        }
        return found
    }

    /// Whether a file is a SQLite database, by its first bytes; an empty file with such a name is a new one.
    public static func isSQLiteFile(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        let start = (try? handle.read(upToCount: 16)) ?? Data()
        if start == Data("SQLite format 3\0".utf8) { return true }
        // An encrypted file has no readable start.
        return fileExtensions.contains(url.pathExtension.lowercased())
    }

    public static let fileExtensions = ["sqlite", "sqlite3", "db", "db3"]
}

extension WorkspaceModel {
    /// Goes where a link points, once the workspace is connected.
    public func land(on landing: ConnectionLink.Landing) async {
        guard link == .connected else { return }
        if let schema = landing.schema, hasSchemas, schema != currentSchema {
            guard schemas.contains(where: { $0.name == schema }) else {
                lastProblem = "The link names the schema \"\(schema)\", which this database does not have."
                return
            }
            await showSchema(schema)
        }
        guard let name = landing.item else { return }
        let items = sections.flatMap(\.items).filter(\.hasRows)
        guard let item = items.first(where: { $0.name == name }) ?? items.first(where: { $0.name.lowercased() == name.lowercased() }) else {
            lastProblem = "The link names \"\(name)\", which is not in the list of this database."
            return
        }
        guard let filter = landing.filter else { return openItem(item) }
        openItem(item, inNewTab: selectedTab?.kind != .empty)
        var line: TableGridModel.FilterLine
        switch filter {
        case .raw(let condition):
            line = .init(column: nil)
            line.value = condition
        case .compare(let column, let op, let value):
            line = .init(column: column)
            line.op = op
            line.value = value
            if op.fieldCount == 2, let comma = value.firstIndex(of: ",") {
                line.value = value[..<comma].trimmingCharacters(in: .whitespaces)
                line.secondValue = value[value.index(after: comma)...].trimmingCharacters(in: .whitespaces)
            }
        }
        do { _ = try line.filter() } catch {
            lastProblem = "The filter of the link cannot be used: \(error.localizedDescription)"
            return
        }
        currentGrid?.preset(line)
    }
}
