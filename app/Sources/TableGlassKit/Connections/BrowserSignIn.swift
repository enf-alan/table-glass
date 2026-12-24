import AppKit
import CryptoKit
import Foundation
import TableGlassCore

/// Signs the user in at an identity provider for a MongoDB server that asks for it: a page in the
/// browser, and the answer comes back to this Mac (OpenID Connect, code flow with PKCE).
final class BrowserSignIn: IdentitySignIn, @unchecked Sendable {
    /// What a provider gave, for the next connection.
    struct Kept: Sendable, Equatable {
        var provider: String
        var token: IdentityToken
        var ends: Date
    }

    /// The address that MongoDB's own tools use, so it is the one that providers are set up with.
    static let port: UInt16 = 27097
    static let redirect = "http://localhost:27097/redirect"

    private let title: String
    /// The database server. A yes, and a token, count for this one only.
    private let server: String
    private let isKnown: @Sendable (String) -> Bool
    private let allow: @Sendable (String) -> Void
    private let keep: @Sendable (Kept) -> Void
    private let asking: ConnectionAsking?
    private let openPage: @Sendable (URL) async -> Bool
    private let patience: Duration
    private let lock = NSLock()
    /// Used one time: a token that the server refuses must not be offered to it again.
    private var kept: Kept?

    init(
        title: String, server: String, kept: Kept? = nil, isKnown: @escaping @Sendable (String) -> Bool, allow: @escaping @Sendable (String) -> Void,
        keep: @escaping @Sendable (Kept) -> Void, asking: ConnectionAsking?,
        patience: Duration = .seconds(270), openPage: @escaping @Sendable (URL) async -> Bool = BrowserSignIn.openInBrowser
    ) {
        self.title = title
        self.server = server
        self.kept = kept
        self.isKnown = isKnown
        self.allow = allow
        self.keep = keep
        self.asking = asking
        self.patience = patience
        self.openPage = openPage
    }

    static let openInBrowser: @Sendable (URL) async -> Bool = { url in
        await MainActor.run {
            #if DEBUG
            if DebugDriver.opensURL(url) { return true }
            #endif
            return NSWorkspace.shared.open(url)
        }
    }

    func signIn(issuer: String, clientId: String, scopes: [String], refreshToken: String?) async throws -> IdentityToken {
        let provider = "\(issuer) \(clientId) \(server)"
        let place = "\(issuer) for \(server)"
        let before = lock.withLock { let was = kept; kept = nil; return was }
        if let before, before.provider == provider, before.ends > Date() { return before.token }
        do {
            let pages = try await Pages.find(issuer)
            if let refresh = refreshToken ?? (before?.provider == provider ? before?.token.refreshToken : nil),
               let token = try? await self.token(pages, ["grant_type": "refresh_token", "refresh_token": refresh, "client_id": clientId], refresh: refresh) {
                return remember(token, of: provider)
            }
            if !isKnown(place) {
                guard let asking, await asking.confirm(
                    title: "Sign in with your browser?",
                    message: "\(title) asks you to sign in through your browser. Its server then gets a pass in your name, so go on only when you know both addresses.",
                    detail: "Sign in at:      \(issuer)\nDatabase server: \(server)", button: "Open Browser"
                ) else { throw CoreError.Cancelled(message: "Not connected: nobody signed in.") }
            }
            let token = try await inBrowser(pages, clientId: clientId, scopes: scopes)
            allow(place)
            return remember(token, of: provider)
        } catch let error as CoreError {
            throw error
        } catch {
            throw CoreError.AuthFailed(message: "Could not sign in at \(issuer): \(error.localizedDescription)")
        }
    }

    private func remember(_ token: IdentityToken, of provider: String) -> IdentityToken {
        // A little early, so that it does not end on the way to the server.
        let seconds = Double(token.expiresInSecs ?? 300)
        keep(Kept(provider: provider, token: token, ends: Date().addingTimeInterval(seconds - min(60, seconds / 2))))
        return token
    }

    // MARK: The browser

    private func inBrowser(_ pages: Pages, clientId: String, scopes: [String]) async throws -> IdentityToken {
        let state = Self.random(), verifier = Self.random()
        let (answers, answer) = AsyncStream<Result<String, CoreError>>.makeStream()
        let server = HTTPServer { request in
            guard request.method == "GET", request.path == "/redirect" else { return .text(404, "Not found.") }
            let fields = Self.fields(request.query)
            // Someone else's answer changes nothing.
            guard fields["state"] == state else { return Self.page("This page does not belong to the sign-in that TableGlass waits for.", status: 400) }
            if let code = fields["code"], !code.isEmpty {
                answer.yield(.success(code))
                return Self.page("You are signed in. You can close this page and go back to TableGlass.")
            }
            let why = fields["error_description"] ?? fields["error"] ?? "no reason was given"
            answer.yield(.failure(.AuthFailed(message: "The identity provider did not sign you in: \(why.prefix(300))")))
            return Self.page("You were not signed in. TableGlass says why.")
        }
        do {
            try await server.start(port: Self.port, identity: nil)
        } catch {
            throw CoreError.AuthFailed(message: "Could not wait for the sign-in: port \(Self.port) of this Mac is in use. Another sign-in may still be waiting; try again when it has ended.")
        }
        defer { server.stop() }

        var asked = ["openid"]
        // Only then a new token can be had without the browser.
        if pages.scopes.contains("offline_access") { asked.append("offline_access") }
        asked += scopes.filter { !asked.contains($0) }
        guard var page = URLComponents(url: pages.authorize, resolvingAgainstBaseURL: false) else { throw URLError(.badURL) }
        page.percentEncodedQuery = [page.percentEncodedQuery, Self.form([
            "response_type": "code", "client_id": clientId, "redirect_uri": Self.redirect, "scope": asked.joined(separator: " "),
            "state": state, "code_challenge": Self.challenge(verifier), "code_challenge_method": "S256",
        ])].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "&")
        guard let url = page.url, await openPage(url) else {
            throw CoreError.AuthFailed(message: "The browser could not be opened to sign in.")
        }

        let patience = patience
        let code = try await withThrowingTaskGroup(of: String.self) { group in
            group.addTask {
                for await result in answers { return try result.get() }
                throw CancellationError()
            }
            group.addTask {
                try await Task.sleep(for: patience)
                throw CoreError.AuthFailed(message: "Nobody signed in within \(max(1, patience.components.seconds / 60)) minutes. Connect again to try once more.")
            }
            if let asking {
                group.addTask { [title] in
                    await asking.waiting(title: "Waiting for your browser", message: "Sign in on the page that has opened. \(title) connects when you have done so.")
                    throw CoreError.Cancelled(message: "Not connected: the sign-in was cancelled.")
                }
            }
            defer { group.cancelAll() }
            return try await group.next()!
        }
        return try await token(pages, [
            "grant_type": "authorization_code", "code": code, "redirect_uri": Self.redirect, "client_id": clientId, "code_verifier": verifier,
        ])
    }

    private static func page(_ text: String, status: Int = 200) -> HTTPResponse {
        let html = """
        <!doctype html><html lang="en"><meta charset="utf-8"><meta name="color-scheme" content="light dark"><title>TableGlass</title>
        <body style="font: 17px -apple-system, sans-serif; display: grid; place-items: center; min-height: 90vh; margin: 0 24px"><p>\(text)</p></body></html>
        """
        return HTTPResponse(status: status, headers: ["Content-Type": "text/html; charset=utf-8"], body: Data(html.utf8))
    }

    // MARK: The provider

    /// The addresses of a provider.
    struct Pages {
        var authorize: URL
        var token: URL
        var scopes: [String]

        /// They are told by a file at a fixed place under its name.
        static func find(_ issuer: String) async throws -> Pages {
            let base = issuer.hasSuffix("/") ? String(issuer.dropLast()) : issuer
            guard let url = URL(string: base + "/.well-known/openid-configuration"), isSafe(url) else {
                throw CoreError.AuthFailed(message: "The server names the identity provider “\(issuer.prefix(200))”, which is not an https address.")
            }
            let (data, status) = try await BrowserSignIn.fetch(URLRequest(url: url))
            struct File: Decodable {
                var issuer: String
                var authorization_endpoint: URL
                var token_endpoint: URL
                var scopes_supported: [String]?
            }
            guard status == 200, let file = try? JSONDecoder().decode(File.self, from: data) else {
                throw CoreError.AuthFailed(message: "\(issuer) does not say how to sign in (status \(status)).")
            }
            guard file.issuer == issuer || file.issuer == base, isSafe(file.authorization_endpoint), isSafe(file.token_endpoint) else {
                throw CoreError.AuthFailed(message: "\(issuer) gives addresses for the sign-in that cannot be trusted.")
            }
            return Pages(authorize: file.authorization_endpoint, token: file.token_endpoint, scopes: file.scopes_supported ?? [])
        }

        /// Encrypted, or on this Mac.
        static func isSafe(_ url: URL) -> Bool {
            guard let host = url.host(), !host.isEmpty else { return false }
            return url.scheme == "https" || (url.scheme == "http" && ["localhost", "127.0.0.1", "::1"].contains(host))
        }
    }

    private func token(_ pages: Pages, _ fields: [String: String], refresh: String? = nil) async throws -> IdentityToken {
        var request = URLRequest(url: pages.token)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = Data(Self.form(fields).utf8)
        let (data, status) = try await Self.fetch(request)
        struct Answer: Decodable {
            var access_token: String?
            var refresh_token: String?
            var expires_in: Double?
            var error: String?
            var error_description: String?
        }
        let answer = try? JSONDecoder().decode(Answer.self, from: data)
        guard status == 200, let token = answer?.access_token, !token.isEmpty else {
            throw CoreError.AuthFailed(message: "The identity provider gave no token: \((answer?.error_description ?? answer?.error ?? "status \(status)").prefix(300))")
        }
        return IdentityToken(
            accessToken: token, refreshToken: answer?.refresh_token ?? refresh,
            expiresInSecs: answer?.expires_in.flatMap { $0 > 0 && $0 < 1e9 ? UInt64($0) : nil }
        )
    }

    /// Follows no redirect: a code or a token goes only where the provider's file says.
    private final class StaysHere: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? { nil }
    }

    private static func fetch(_ request: URLRequest) async throws -> (Data, Int) {
        var request = request
        request.timeoutInterval = 20
        let session = URLSession(configuration: .ephemeral, delegate: StaysHere(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    // MARK: Small parts

    static func random() -> String {
        var generator = SystemRandomNumberGenerator()
        return base64URL(Data((0..<32).map { _ in UInt8.random(in: .min ... .max, using: &generator) }))
    }
    static func challenge(_ verifier: String) -> String { base64URL(Data(SHA256.hash(data: Data(verifier.utf8)))) }
    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    static func form(_ fields: [String: String]) -> String {
        let plain = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return fields.sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: plain) ?? "")" }.joined(separator: "&")
    }
    static func fields(_ query: String) -> [String: String] {
        var parts = URLComponents()
        parts.percentEncodedQuery = query.replacingOccurrences(of: "+", with: "%20")
        return Dictionary((parts.queryItems ?? []).map { ($0.name, $0.value ?? "") }) { first, _ in first }
    }
}
