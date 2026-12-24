import CryptoKit
import Foundation
import Security

/// A key an outside program uses to reach the MCP server. Only a hash of it is kept.
public struct AccessToken: Codable, Identifiable, Equatable, Sendable {
    public enum Permission: String, Codable, CaseIterable, Sendable {
        case readOnly = "Read Only", readWrite = "Read & Write", full = "Full Access", custom = "Custom"

        var about: String {
            switch self {
            case .readOnly: "Lists and opens connections, and runs queries that only read."
            case .readWrite: "Runs any query, on the connections you choose."
            case .full: "Runs any query on every connection, also on those you add later."
            case .custom: "Choose for each connection."
            }
        }
    }

    public var id = UUID()
    public var name: String
    /// The start of the token, to tell it apart.
    public var prefix = ""
    var hash = ""
    public var permission = Permission.readOnly
    /// `nil`: every connection. Holds ids of connections and of groups.
    public var limits: Set<UUID>?
    /// With `custom`: the connections that are read only. The others can be written.
    public var readOnly: Set<UUID> = []
    public var created = Date()
    public var lastUsed: Date?
    public var revoked: Date?

    public init(name: String) { self.name = name }

    /// Makes the secret, which is shown once.
    mutating func generate() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        // A token that can be guessed must never be given out.
        precondition(SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess)
        let secret = "tgmcp_" + Data(bytes).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        prefix = String(secret.prefix(12))
        hash = Self.hash(secret)
        return secret
    }

    static func hash(_ secret: String) -> String { SHA256.hash(data: Data(secret.utf8)).map { String(format: "%02x", $0) }.joined() }

    /// What it may do with a connection that is in these groups.
    func right(_ connection: UUID, groups: [UUID]) -> AgentCaller.Right? {
        guard revoked == nil else { return nil }
        if permission == .full { return .write }
        if let limits, !limits.contains(connection), limits.isDisjoint(with: groups) { return nil }
        switch permission {
        case .readOnly: return .read
        case .custom: return readOnly.contains(connection) ? .read : .write
        default: return .write
        }
    }
}

/// One request of an outside program.
public struct AgentActivity: Codable, Identifiable, Equatable, Sendable {
    public enum Status: String, Codable, Sendable { case ok = "OK", failed = "Failed", refused = "Refused" }

    public var id = UUID()
    public var time = Date()
    public var status = Status.ok
    public var category = ""
    public var token = ""
    public var client = ""
    public var address = ""
    public var connection = ""
    public var action = ""
    public var query = ""
    /// Why it failed.
    public var detail = ""
    public var elapsedMs = 0.0
}

/// Secrets with a name: keys of AI providers, the certificate of the server.
public protocol NamedSecrets: AnyObject, Sendable {
    func secret(_ name: String) throws -> String?
    /// An empty or `nil` value removes the secret.
    func setSecret(_ value: String?, _ name: String) throws
}

public final class KeychainNamedSecrets: NamedSecrets {
    private func query(_ name: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "io.github.enf-alan.tableglass.agents", kSecAttrAccount as String: name]
    }
    public init() {}

    public func secret(_ name: String) throws -> String? {
        var ask = query(name), item: CFTypeRef?
        ask[kSecReturnData as String] = true
        let status = SecItemCopyMatching(ask as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else { throw KeychainError(status: status) }
        return String(decoding: data, as: UTF8.self)
    }

    public func setSecret(_ value: String?, _ name: String) throws {
        guard let value, !value.isEmpty else {
            let status = SecItemDelete(query(name) as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
            return
        }
        var status = SecItemUpdate(query(name) as CFDictionary, [kSecValueData as String: Data(value.utf8)] as CFDictionary)
        if status == errSecItemNotFound {
            var add = query(name)
            add[kSecValueData as String] = Data(value.utf8)
            add[kSecAttrLabel as String] = "TableGlass AI"
            status = SecItemAdd(add as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }
}

public final class MemoryNamedSecrets: NamedSecrets, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: String] = [:]
    public init() {}
    public func secret(_ name: String) throws -> String? { lock.withLock { values[name] } }
    public func setSecret(_ value: String?, _ name: String) throws { lock.withLock { values[name] = value?.isEmpty == false ? value : nil } }
}

/// The certificate the server shows to other computers. It is made on this Mac and signed by itself.
enum ServerCertificate {
    static let fileName = "tableglass-mcp.pem"
    private static let days = 800

    /// The identity, made anew when there is none or when it is about to end.
    static func identity(in folder: URL, secrets: NamedSecrets) async throws -> SecIdentity {
        let bundle = folder.appendingPathComponent("identity.p12"), certificate = folder.appendingPathComponent(fileName)
        let made = (try? FileManager.default.attributesOfItem(atPath: bundle.path)[.creationDate]) as? Date
        if let made, Date().timeIntervalSince(made) < Double(days - 30) * 86_400, let password = try secrets.secret("mcp.certificate"),
           FileManager.default.fileExists(atPath: certificate.path), let found = try? read(bundle, password) { return found }
        let password = UUID().uuidString + UUID().uuidString
        try await make(bundle, certificate, password)
        try secrets.setSecret(password, "mcp.certificate")
        return try read(bundle, password)
    }

    private static func read(_ file: URL, _ password: String) throws -> SecIdentity {
        var items: CFArray?
        let options: [String: Any] = [kSecImportExportPassphrase as String: password, kSecImportToMemoryOnly as String: true]
        let status = SecPKCS12Import(try Data(contentsOf: file) as CFData, options as CFDictionary, &items)
        guard status == errSecSuccess, let first = (items as? [[String: Any]])?.first, let identity = first[kSecImportItemIdentity as String] else { throw KeychainError(status: status) }
        return identity as! SecIdentity
    }

    private static func make(_ bundle: URL, _ certificate: URL, _ password: String) async throws {
        let files = FileManager.default
        let work = files.temporaryDirectory.appendingPathComponent("tg-cert-\(UUID().uuidString)")
        try files.createDirectory(at: work, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: work) }
        let host = ProcessInfo.processInfo.hostName.filter { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" }
        let names = ["localhost", host].filter { !$0.isEmpty }.enumerated().map { "DNS.\($0.offset + 1) = \($0.element)" }.joined(separator: "\n")
        let config = """
        [req]
        distinguished_name = name
        x509_extensions = ext
        prompt = no
        [name]
        CN = TableGlass MCP
        [ext]
        basicConstraints = critical, CA:TRUE
        keyUsage = critical, digitalSignature, keyEncipherment, keyCertSign
        extendedKeyUsage = serverAuth
        subjectAltName = @names
        [names]
        \(names)
        IP.1 = 127.0.0.1
        """
        let settings = work.appendingPathComponent("cnf"), key = work.appendingPathComponent("key"), word = work.appendingPathComponent("word")
        try config.write(to: settings, atomically: true, encoding: .utf8)
        try password.write(to: word, atomically: true, encoding: .utf8)
        let newCertificate = work.appendingPathComponent("cert"), newBundle = work.appendingPathComponent("p12")
        for arguments in [
            ["req", "-x509", "-newkey", "rsa:2048", "-nodes", "-sha256", "-days", "\(days)", "-config", settings.path, "-keyout", key.path, "-out", newCertificate.path],
            ["pkcs12", "-export", "-inkey", key.path, "-in", newCertificate.path, "-out", newBundle.path, "-passout", "file:" + word.path],
        ] {
            let result = try await LocalCommand.run("/usr/bin/openssl", arguments, timeout: 60)
            guard result.status == 0 else { throw ConnectionFailure("The certificate could not be made: \(result.errors)") }
        }
        try PrivateFile.write(try Data(contentsOf: newBundle), to: bundle)
        try PrivateFile.write(try Data(contentsOf: newCertificate), to: certificate)
    }
}

/// Files only this user can read.
enum PrivateFile {
    static func write(_ data: Data, to file: URL) throws {
        let folder = file.deletingLastPathComponent(), files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // Made with these rights before anything is in it.
        let fresh = folder.appendingPathComponent(".\(UUID().uuidString)")
        guard files.createFile(atPath: fresh.path, contents: data, attributes: [.posixPermissions: 0o600]) else { throw CocoaError(.fileWriteUnknown) }
        guard rename(fresh.path, file.path) == 0 else {
            try? files.removeItem(at: fresh)
            throw CocoaError(.fileWriteUnknown)
        }
    }
}
