import Foundation

/// Reads and writes connections as URLs:
///
///     driver://user:password@host:port/database?options
///     driver+ssh://ssh_user:ssh_password@ssh_host:ssh_port/user:password@host:port/database?options
///
/// Options: `name`, `statusColor` (hex without "#"), `env` (tag), `tLSMode`
/// (position in the driver's SSL mode list), `usePrivateKey`, `safeModeLevel`
/// with `advancedSafeModeLevel`, `driverVersion` (position in the dialect list).
public enum ConnectionURL {
    public struct Parsed: Equatable, Sendable {
        public var connection: SavedConnection
        /// `nil` when the URL names no password.
        public var password: String?
        public var sshPassword: String?
    }

    public enum ParseError: Error, Equatable, LocalizedError {
        case empty
        case noScheme
        case unknownDriver(String)
        case noHost
        case badPort(String)

        public var errorDescription: String? {
            switch self {
            case .empty:
                "Type or paste a connection URL."
            case .noScheme:
                "A connection URL starts with the database type, for example postgresql://user@host/database."
            case .unknownDriver(let scheme):
                "\"\(scheme)\" is not a database type TableGlass knows. Use postgresql, mysql, mariadb, sqlite, redis, valkey or mongodb."
            case .noHost:
                "The URL has no host."
            case .badPort(let port):
                "\"\(port)\" is not a port number."
            }
        }
    }

    // MARK: Reading

    public static func parse(_ text: String) throws -> Parsed {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw ParseError.empty }
        guard let schemeEnd = text.range(of: "://") else { throw ParseError.noScheme }

        let fullScheme = String(text[..<schemeEnd.lowerBound])
        let parts = fullScheme.lowercased().split(separator: "+").map(String.init)
        guard let first = parts.first, !first.isEmpty else { throw ParseError.noScheme }
        guard let driver = Driver(urlScheme: first) else { throw ParseError.unknownDriver(fullScheme) }
        let overSSH = parts.dropFirst().contains("ssh")

        var rest = String(text[schemeEnd.upperBound...])
        if let hash = rest.firstIndex(of: "#") {
            rest = String(rest[..<hash])
        }
        var query: [String: String] = [:]
        var rawQuery = ""
        if let mark = rest.firstIndex(of: "?") {
            rawQuery = String(rest[rest.index(after: mark)...])
            query = parseQuery(rawQuery)
            rest = String(rest[..<mark])
        }

        var connection = SavedConnection(driver: driver)
        var password: String?
        var sshPassword: String?

        if overSSH {
            let (sshAuthority, remainder) = splitFirst(rest, at: "/")
            let ssh = try parseAuthority(sshAuthority)
            guard !ssh.host.isEmpty else { throw ParseError.noHost }
            connection.ssh.isEnabled = true
            connection.ssh.host = ssh.host
            connection.ssh.port = ssh.port
            connection.ssh.user = ssh.user
            sshPassword = ssh.password
            connection.ssh.passwordMode = ssh.password == nil ? .noPassword : .keychain
            rest = remainder
        }

        switch driver {
        case .sqlite:
            // sqlite:///Users/me/file.db : everything after the scheme is the path.
            connection.filePath = decode(rest)
        case .mongodb:
            // MongoDB keeps its own URL whole, without the app's options.
            let kept = rawQuery.split(separator: "&").filter { pair in
                let key = pair.split(separator: "=", maxSplits: 1).first.map(String.init) ?? ""
                return !appOptions.contains(key)
            }
            var url = "\(fullScheme.replacingOccurrences(of: "+ssh", with: ""))://\(rest)"
            if !kept.isEmpty {
                url += "?" + kept.joined(separator: "&")
            }
            guard !parseAuthorityHost(rest).isEmpty else { throw ParseError.noHost }
            connection.url = url
        default:
            let (authority, path) = splitFirst(rest, at: "/")
            let main = try parseAuthority(authority)
            guard !main.host.isEmpty else { throw ParseError.noHost }
            connection.host = main.host
            connection.port = main.port
            connection.user = main.user
            password = main.password
            connection.passwordMode = main.password == nil ? .noPassword : .keychain
            connection.database = decode(path)
            if first == "rediss" || first == "valkeys" {
                connection.sslMode = "SSL_VERIFY_PEER"
            }
        }

        apply(query, to: &connection)
        return Parsed(connection: connection, password: password, sshPassword: sshPassword)
    }

    private static let appOptions = Set<String>([
        "name", "statusColor", "env", "enviroment", "environment", "tLSMode", "usePrivateKey",
        "safeModeLevel", "advancedSafeModeLevel", "driverVersion",
    ]).union(ConnectionLink.options)

    private static func apply(_ query: [String: String], to connection: inout SavedConnection) {
        if let name = query["name"] {
            connection.name = name
        }
        if let color = query["statusColor"] {
            let hex = color.trimmingCharacters(in: CharacterSet(charactersIn: "#")).uppercased()
            if hex.count == 6, hex.allSatisfy(\.isHexDigit) {
                connection.statusColor = hex
            }
        }
        if let tag = query["env"] ?? query["environment"] ?? query["enviroment"] {
            connection.tag = tag
        }
        if let text = query["tLSMode"], let index = Int(text), connection.driver.sslModes.indices.contains(index) {
            connection.sslMode = connection.driver.sslModes[index]
        }
        if let text = query["usePrivateKey"] {
            connection.ssh.usesKey = isTrue(text)
        }
        if let text = query["driverVersion"], let index = Int(text), connection.driver.dialects.indices.contains(index) {
            connection.dialect = connection.driver.dialects[index]
        }
        if let level = query["safeModeLevel"].flatMap(Int.init) {
            let advanced = query["advancedSafeModeLevel"].flatMap(Int.init) ?? 0
            connection.safeMode = safeMode(level: level, advanced: advanced)
        }
    }

    /// The options behind the "?", decoded.
    static func options(of url: String) -> [String: String] {
        let whole = url.prefix { $0 != "#" }
        guard let mark = whole.firstIndex(of: "?") else { return [:] }
        return parseQuery(String(whole[whole.index(after: mark)...]).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    // MARK: Writing

    /// The connection as a URL. Passwords are written only when given.
    public static func string(for connection: SavedConnection, password: String? = nil, sshPassword: String? = nil) -> String {
        let driver = connection.driver
        var query: [(String, String)] = []
        if !connection.statusColor.isEmpty {
            query.append(("statusColor", connection.statusColor))
        }
        if !connection.tag.isEmpty {
            query.append(("env", connection.tag))
        }
        if !connection.name.isEmpty {
            query.append(("name", connection.name))
        }
        if let index = driver.sslModes.firstIndex(of: connection.effectiveSSLMode) {
            query.append(("tLSMode", String(index)))
        }
        if driver.supportsSSH {
            query.append(("usePrivateKey", connection.ssh.usesKey ? "true" : "false"))
        }
        let (level, advanced) = safeModeLevels(connection.safeMode)
        query.append(("safeModeLevel", String(level)))
        query.append(("advancedSafeModeLevel", String(advanced)))
        if !driver.dialects.isEmpty {
            let index = driver.dialects.firstIndex(of: connection.dialect) ?? 0
            query.append(("driverVersion", String(index)))
        }
        let queryText = query.map { "\(encode($0.0, allowed: .queryValue))=\(encode($0.1, allowed: .queryValue))" }
            .joined(separator: "&")

        switch driver {
        case .sqlite:
            return "sqlite://\(encode(connection.filePath, allowed: .path))?\(queryText)"
        case .mongodb:
            let base = connection.url.isEmpty ? "mongodb://localhost:27017" : connection.url
            return base + (base.contains("?") ? "&" : "?") + queryText
        default:
            break
        }

        var scheme = driver.urlScheme
        var text = ""
        if connection.ssh.isEnabled {
            scheme += "+ssh"
            text += authority(
                user: connection.ssh.user, password: sshPassword,
                host: connection.ssh.host, port: connection.ssh.port
            ) + "/"
        }
        text += authority(
            user: connection.user, password: password,
            host: connection.host.isEmpty ? "127.0.0.1" : connection.host, port: connection.port
        )
        text += "/" + encode(connection.database, allowed: .path)
        return "\(scheme)://\(text)?\(queryText)"
    }

    /// A URL with its password taken out, for showing in lists.
    public static func withoutPassword(_ url: String) -> String {
        guard let schemeEnd = url.range(of: "://") else { return url }
        let afterScheme = url[schemeEnd.upperBound...]
        let authorityEnd = afterScheme.firstIndex(where: { $0 == "/" || $0 == "?" }) ?? afterScheme.endIndex
        let authority = afterScheme[..<authorityEnd]
        guard let at = authority.lastIndex(of: "@") else { return url }
        let userInfo = authority[..<at]
        guard let colon = userInfo.firstIndex(of: ":") else { return url }
        return String(url[..<colon]) + String(url[at...])
    }

/// Takes the password out of a URL: returns the URL without it, and the
    /// password (percent-decoded), or `nil` when the URL has none.
    public static func splitPassword(_ url: String) -> (url: String, password: String?) {
        let stripped = withoutPassword(url)
        guard stripped != url,
              let schemeEnd = url.range(of: "://"),
              let colon = url[schemeEnd.upperBound...].firstIndex(of: ":") else { return (url, nil) }
        let removed = url.count - stripped.count
        let start = url.index(after: colon)
        let end = url.index(colon, offsetBy: removed)
        return (stripped, decode(String(url[start..<end])))
    }

    /// Puts a password back into a URL that has a user but no password.
    public static func insertPassword(_ password: String, into url: String) -> String {
        guard !password.isEmpty, let schemeEnd = url.range(of: "://") else { return url }
        let afterScheme = url[schemeEnd.upperBound...]
        let authorityEnd = afterScheme.firstIndex(where: { $0 == "/" || $0 == "?" }) ?? afterScheme.endIndex
        guard let at = afterScheme[..<authorityEnd].lastIndex(of: "@"),
              !afterScheme[..<at].contains(":") else { return url }
        return String(url[..<at]) + ":" + encode(password, allowed: .userInfo) + String(url[at...])
    }

    /// The same MongoDB address with another database open. The user is still looked up where the address said:
    /// in its `authSource`, or else in the database it named, or else in `admin`.
    static func openingDatabase(_ name: String, in url: String) -> String {
        let url = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let schemeEnd = url.range(of: "://") else { return url }
        let afterScheme = url[schemeEnd.upperBound...]
        let authorityEnd = afterScheme.firstIndex(where: { $0 == "/" || $0 == "?" }) ?? afterScheme.endIndex
        let (path, query) = splitFirst(String(afterScheme[authorityEnd...]), at: "?")
        let old = String(path.drop { $0 == "/" })
        var options = query.isEmpty ? [] : query.components(separatedBy: "&")
        if afterScheme[..<authorityEnd].contains("@"), !options.contains(where: { $0.lowercased().hasPrefix("authsource=") }) {
            options.append("authSource=" + (old.isEmpty ? "admin" : old))
        }
        return String(url[..<authorityEnd]) + "/" + encode(name, allowed: .userInfo) + (options.isEmpty ? "" : "?" + options.joined(separator: "&"))
    }

    // MARK: Safe mode numbers

    static func safeModeLevels(_ mode: SafeMode) -> (level: Int, advanced: Int) {
        switch mode {
        case .silent: (0, 0)
        case .alert1: (1, 0)
        case .alert2: (1, 1)
        case .safe1: (2, 0)
        case .safe2: (2, 1)
        }
    }

    static func safeMode(level: Int, advanced: Int) -> SafeMode {
        switch (level, advanced > 0) {
        case (1, false): .alert1
        case (1, true): .alert2
        case (2, false): .safe1
        case (2, true): .safe2
        default: .silent
        }
    }

    // MARK: Pieces

    private struct Authority {
        var user = ""
        var password: String?
        var host = ""
        var port = ""
    }

    private static func parseAuthority(_ text: String) throws -> Authority {
        var result = Authority()
        var hostPort = text
        if let at = text.lastIndex(of: "@") {
            let userInfo = String(text[..<at])
            hostPort = String(text[text.index(after: at)...])
            if let colon = userInfo.firstIndex(of: ":") {
                result.user = decode(String(userInfo[..<colon]))
                result.password = decode(String(userInfo[userInfo.index(after: colon)...]))
            } else {
                result.user = decode(userInfo)
            }
        }
        if hostPort.hasPrefix("["), let close = hostPort.firstIndex(of: "]") {
            // IPv6 address in brackets.
            result.host = String(hostPort[hostPort.index(after: hostPort.startIndex)..<close])
            let after = hostPort[hostPort.index(after: close)...]
            if after.hasPrefix(":") {
                result.port = String(after.dropFirst())
            }
        } else if let colon = hostPort.lastIndex(of: ":") {
            result.host = decode(String(hostPort[..<colon]))
            result.port = String(hostPort[hostPort.index(after: colon)...])
        } else {
            result.host = decode(hostPort)
        }
        if !result.port.isEmpty {
            guard let number = Int(result.port), (1...65535).contains(number) else {
                throw ParseError.badPort(result.port)
            }
        }
        return result
    }

    /// The host part of "user:pass@host:port/path", for a quick "is there a host" check.
    private static func parseAuthorityHost(_ rest: String) -> String {
        let authority = splitFirst(rest, at: "/").0
        let hostPort = authority.lastIndex(of: "@").map { String(authority[authority.index(after: $0)...]) } ?? authority
        return hostPort
    }

    private static func authority(user: String, password: String?, host: String, port: String) -> String {
        var text = ""
        if !user.isEmpty || password != nil {
            text += encode(user, allowed: .userInfo)
            if let password {
                text += ":" + encode(password, allowed: .userInfo)
            }
            text += "@"
        }
        text += host.contains(":") ? "[\(host)]" : host
        let port = port.trimmingCharacters(in: .whitespaces)
        if !port.isEmpty {
            text += ":" + port
        }
        return text
    }

    private static func splitFirst(_ text: String, at separator: Character) -> (String, String) {
        guard let index = text.firstIndex(of: separator) else { return (text, "") }
        return (String(text[..<index]), String(text[text.index(after: index)...]))
    }

    private static func parseQuery(_ text: String) -> [String: String] {
        var result: [String: String] = [:]
        for pair in text.split(separator: "&") {
            let pieces = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard let key = pieces.first, !key.isEmpty else { continue }
            let value = pieces.count > 1 ? String(pieces[1]) : ""
            result[decode(String(key))] = decode(value.replacingOccurrences(of: "+", with: " "))
        }
        return result
    }

    static func isTrue(_ text: String) -> Bool {
        ["true", "1", "yes"].contains(text.lowercased())
    }

    private static func decode(_ text: String) -> String {
        text.removingPercentEncoding ?? text
    }

    private enum Allowed {
        case userInfo, path, queryValue
    }

    private static func encode(_ text: String, allowed: Allowed) -> String {
        var set = CharacterSet.alphanumerics
        set.insert(charactersIn: "-._~")
        if allowed == .path {
            set.insert(charactersIn: "/")
        }
        return text.addingPercentEncoding(withAllowedCharacters: set) ?? text
    }
}
