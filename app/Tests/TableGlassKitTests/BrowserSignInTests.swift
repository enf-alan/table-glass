import Foundation
import Testing
import TableGlassCore
@testable import TableGlassKit

private final class Asker: ConnectionAsking, @unchecked Sendable {
    var answers: [String?]
    var says = true
    var stopsWaiting = false
    private(set) var questions: [String] = []
    init(_ answers: [String?] = []) { self.answers = answers }
    func secret(title: String, message: String, offersToKeep: Bool) async -> (text: String, keep: Bool)? {
        questions.append(message)
        return (answers.isEmpty ? nil : answers.removeFirst()).map { ($0, true) }
    }
    func confirm(title: String, message: String, detail: String, button: String) async -> Bool {
        questions.append(detail)
        return says
    }
    func waiting(title: String, message: String) async {
        if !stopsWaiting { try? await Task.sleep(for: .seconds(60)) }
    }
}

/// An identity provider on this Mac.
private final class Provider: @unchecked Sendable {
    var server: HTTPServer!
    var issuer: String
    var named: String?
    var posts: [[String: String]] = []
    var challenge = ""

    init(port: UInt16) async throws {
        issuer = "http://127.0.0.1:\(port)"
        server = HTTPServer { [unowned self] request in
            switch request.path {
            case "/.well-known/openid-configuration":
                let about = """
                {"issuer": "\(named ?? issuer)", "authorization_endpoint": "\(issuer)/authorize?tenant=1", "token_endpoint": "\(issuer)/token",
                 "scopes_supported": ["openid", "offline_access"]}
                """
                return .text(200, about)
            case "/token":
                let fields = BrowserSignIn.fields(String(decoding: request.body, as: UTF8.self))
                posts.append(fields)
                let verifier = fields["code_verifier"] ?? ""
                let isFresh = fields["code"] == "a+b c" && BrowserSignIn.challenge(verifier) == challenge
                guard isFresh || fields["refresh_token"] == "again" else {
                    return .text(400, #"{"error": "invalid_grant", "error_description": "The code is wrong."}"#)
                }
                return .text(200, "{\"access_token\": \"good-\(posts.count)\", \"refresh_token\": \"again\", \"expires_in\": 3600}")
            default: return .text(404, "")
            }
        }
        try await server.start(port: port, identity: nil)
    }
}

private final class Memory: @unchecked Sendable {
    var known: Set<String> = []
    var kept: BrowserSignIn.Kept?
}

@Suite("Signing in with the browser, encrypted files, and the new connection settings", .serialized)
struct BrowserSignInTests {
    private func signIn(_ memory: Memory, _ asker: Asker, patience: Duration = .seconds(10), page: @escaping @Sendable (URL) async -> Bool) -> BrowserSignIn {
        BrowserSignIn(
            title: "Shop", server: "db.test:27017", kept: memory.kept, isKnown: { memory.known.contains($0) }, allow: { memory.known.insert($0) },
            keep: { memory.kept = $0 }, asking: asker, patience: patience, openPage: page
        )
    }

    /// What the browser does after the user signed in at the provider.
    private static func comeBack(_ url: URL, _ provider: Provider, _ answer: String, state: String? = nil) async -> Int {
        let asked = BrowserSignIn.fields(URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedQuery ?? "")
        provider.challenge = asked["code_challenge"] ?? ""
        let back = URL(string: "http://127.0.0.1:27097/redirect?\(answer)&state=\(state ?? asked["state"] ?? "")")!
        return ((try? await URLSession.shared.data(from: back))?.1 as? HTTPURLResponse)?.statusCode ?? 0
    }

    @Test("The browser gives a code, the provider a token, and the next connection needs no browser")
    func whole() async throws {
        let provider = try await Provider(port: 27118)
        defer { provider.server.stop() }
        let memory = Memory(), asker = Asker()
        let first = signIn(memory, asker) { url in
            #expect(url.absoluteString.hasPrefix("http://127.0.0.1:27118/authorize?tenant=1&"))
            let asked = BrowserSignIn.fields(url.query(percentEncoded: true)!)
            #expect(asked["scope"] == "openid offline_access db.read" && asked["client_id"] == "app" && asked["code_challenge_method"] == "S256")
            #expect(asked["redirect_uri"] == "http://localhost:27097/redirect")
            Task.detached {
                // An answer that is not for this sign-in is not taken.
                #expect(await Self.comeBack(url, provider, "code=wrong", state: "other") == 400)
                #expect(await Self.comeBack(url, provider, "code=a%2Bb+c") == 200)
            }
            return true
        }
        let token = try await first.signIn(issuer: provider.issuer, clientId: "app", scopes: ["db.read"], refreshToken: nil)
        #expect(token.accessToken == "good-1" && token.refreshToken == "again" && token.expiresInSecs == 3600)
        #expect(asker.questions == ["Sign in at:      http://127.0.0.1:27118\nDatabase server: db.test:27017"])

        let second = signIn(memory, asker) { _ in Issue.record("No browser is needed"); return false }
        #expect(try await second.signIn(issuer: provider.issuer, clientId: "app", scopes: [], refreshToken: nil).accessToken == "good-1")
        // The server did not take it: the provider gives a new one, still without the browser.
        #expect(try await second.signIn(issuer: provider.issuer, clientId: "app", scopes: [], refreshToken: "again").accessToken == "good-2")
        #expect(asker.questions.count == 1 && provider.posts.last?["grant_type"] == "refresh_token")
    }

    @Test("Refused, not wanted, too slow, or a provider that is not to be trusted: each says why")
    func failures() async throws {
        let provider = try await Provider(port: 27119)
        defer { provider.server.stop() }
        func why(_ asker: Asker = Asker(), issuer: String? = nil, patience: Duration = .seconds(10), _ page: @escaping @Sendable (URL) async -> Bool = { _ in true }) async -> String {
            do {
                _ = try await signIn(Memory(), asker, patience: patience, page: page).signIn(issuer: issuer ?? provider.issuer, clientId: "app", scopes: [], refreshToken: nil)
                return ""
            } catch { return (error as? CoreError)?.text ?? "\(error)" }
        }
        #expect(await why { url in Task.detached { await Self.comeBack(url, provider, "error=access_denied&error_description=Not+you") }; return true } == "The identity provider did not sign you in: Not you")
        #expect(await why { url in Task.detached { await Self.comeBack(url, provider, "code=stale") }; return true } == "The identity provider gave no token: The code is wrong.")
        #expect(await why(patience: .milliseconds(200)).hasPrefix("Nobody signed in within"))
        let no = Asker()
        no.says = false
        #expect(await why(no) == "Not connected: nobody signed in.")
        let tired = Asker()
        tired.stopsWaiting = true
        #expect(await why(tired) == "Not connected: the sign-in was cancelled.")
        #expect(await why(issuer: "http://login.example.com").contains("not an https address"))
        provider.named = "https://other.example.com"
        #expect(await why().contains("cannot be trusted"))
    }

    @Test("An encrypted file: asked for its passphrase until one fits, kept when wanted, and the form's own is used")
    func encrypted() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("tg-\(UUID().uuidString).db").path
        defer { try? FileManager.default.removeItem(atPath: file) }
        let secrets = MemorySecretStore(), asker = Asker(["wrong", "right"])
        let defaults = UserDefaults(suiteName: testSuite("tg-sign-in-\(UUID().uuidString)"))!
        let connector = CoreConnector(secrets: secrets, asking: asker, knownHosts: KnownSSHHosts(defaults: defaults), allowed: AllowedCommands(defaults: defaults), targets: KnownTargets(defaults: defaults))
        var connection = SavedConnection(driver: .sqlite)
        connection.name = "Diary"
        connection.filePath = file
        // A new file with a passphrase becomes an encrypted one.
        connection.bootstrapSQL = "CREATE TABLE IF NOT EXISTS days (id INTEGER)"
        try secrets.setSecret("right", .sqlitePassphrase, for: connection.id)
        await (try await connector.open(connection)).disconnect()
        #expect(try Data(contentsOf: URL(fileURLWithPath: file)).starts(with: Data("SQLite format 3".utf8)) == false)

        try secrets.setSecret(nil, .sqlitePassphrase, for: connection.id)
        await (try await connector.open(connection)).disconnect()
        #expect(asker.questions.count == 2)
        #expect(asker.questions.first?.contains("is encrypted") == true && asker.questions.last?.hasPrefix("This passphrase does not open") == true)
        #expect(try secrets.secret(.sqlitePassphrase, for: connection.id) == "right")

        #expect(try await connector.test(connection, password: "right", sshPassword: "").hasPrefix("SQLite"))
        await #expect(throws: ConnectionFailure("Not connected: no passphrase was given.", isCancelled: true)) { _ = try await connector.test(connection, password: "wrong", sshPassword: "") }
    }

    @Test("Server name, old dialect and MongoDB addresses reach the core")
    func settings() async throws {
        func config(_ c: SavedConnection, _ password: String = "") async throws -> ConnectionConfig {
            try await CoreConnector.config(for: c, password: password, sshPassword: "", sshKeyPassphrase: nil)
        }
        var my = SavedConnection(driver: .mysql)
        #expect(try await config(my).oldServer == false)
        my.sniName = " shop.example.com "
        my.dialect = Driver.mysql.dialects[1]
        let made = try await config(my)
        #expect(made.oldServer && made.tlsServerName == "shop.example.com")

        var mongo = SavedConnection(driver: .mongodb)
        mongo.url = "mongodb+srv://ada@cluster.example.com/shop"
        mongo.sslMode = "NO SSL"
        let cluster = try await config(mongo, "p@ss")
        #expect(cluster.mongodbAddress == "mongodb+srv://cluster.example.com/?" && cluster.password == "p@ss" && cluster.tls == .verifyFull)
        mongo.url = "mongodb://a:1,b:2/shop?replicaSet=rs"
        #expect(try await config(mongo).mongodbAddress == "mongodb://a:1,b:2/?replicaSet=rs")
        #expect(Driver.mongodb.dialects.isEmpty)
    }
}
