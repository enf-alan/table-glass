import AppKit
import Foundation

// tableglass-mcp: lets a program that speaks MCP over standard input and output reach the server inside
// TableGlass. It starts TableGlass in the background when that is not running.
//
// TABLEGLASS_MCP_ACCESS_TOKEN  an access token from Preferences > MCP, instead of the program's own.
// TABLEGLASS_MCP_FOLDER        where TableGlass keeps its MCP files, instead of the usual folder.

func complain(_ text: String) { FileHandle.standardError.write(Data(("tableglass-mcp: " + text + "\n").utf8)) }

let environment = ProcessInfo.processInfo.environment
let folder = environment["TABLEGLASS_MCP_FOLDER"].map { URL(fileURLWithPath: $0) }
    ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("TableGlass/mcp", isDirectory: true)

struct Place { var url: URL; var token: String; var certificate: String? }
struct Problem: Error { var text: String }

func isRunning(_ pid: Int) -> Bool { pid > 0 && (kill(pid_t(pid), 0) == 0 || errno == EPERM) }

func readPlace() -> Place? {
    guard let data = try? Data(contentsOf: folder.appendingPathComponent("helper.json")),
          let fields = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let pid = fields["pid"] as? Int, isRunning(pid), let url = (fields["url"] as? String).flatMap(URL.init) else { return nil }
    let own = environment["TABLEGLASS_MCP_ACCESS_TOKEN"].flatMap { $0.isEmpty ? nil : $0 }
    return Place(url: url, token: own ?? fields["token"] as? String ?? "", certificate: fields["certificate"] as? String)
}

/// Accepts the certificate TableGlass made on this Mac, and no other.
final class Trust: NSObject, URLSessionDelegate, @unchecked Sendable {
    let file: String?
    init(_ file: String?) { self.file = file }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        guard let trust = challenge.protectionSpace.serverTrust, let file, let text = try? String(contentsOfFile: file, encoding: .utf8) else { return (.performDefaultHandling, nil) }
        let base64 = text.split(whereSeparator: \.isNewline).filter { !$0.hasPrefix("-----") }.joined()
        guard let known = Data(base64Encoded: base64), let shown = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first, SecCertificateCopyData(shown) as Data == known else {
            return (.cancelAuthenticationChallenge, nil)
        }
        return (.useCredential, URLCredential(trust: trust))
    }
}

actor Bridge {
    private var place: Place?
    private var web: URLSession?
    private var session: String?
    /// Sent again when TableGlass was started anew meanwhile.
    private var hello: Data?
    private var starting: Task<Place, Error>?
    private var greeting: Task<Void, Error>?

    private func find() async throws -> Place {
        if let place { return place }
        let task = starting ?? Task { try await Self.wait() }
        starting = task
        defer { starting = nil }
        let found = try await task.value
        if place == nil {
            place = found
            let settings = URLSessionConfiguration.ephemeral
            // The user may take a while to answer a question.
            settings.timeoutIntervalForRequest = 3600
            settings.timeoutIntervalForResource = 86_400
            settings.httpMaximumConnectionsPerHost = 32
            settings.connectionProxyDictionary = [:]
            web = URLSession(configuration: settings, delegate: Trust(found.certificate), delegateQueue: nil)
        }
        return place ?? found
    }

    private static func wait() async throws -> Place {
        if let place = readPlace() { return place }
        // This program is inside the app: Contents/MacOS/tableglass-mcp.
        let program = (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])).resolvingSymlinksInPath()
        let app = program.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        if app.pathExtension == "app", environment["TABLEGLASS_MCP_FOLDER"] == nil {
            let options = NSWorkspace.OpenConfiguration()
            options.activates = false
            options.addsToRecentItems = false
            _ = try? await NSWorkspace.shared.openApplication(at: app, configuration: options)
        }
        for _ in 0..<150 {
            if let place = readPlace() { return place }
            try await Task.sleep(for: .milliseconds(200))
        }
        throw Problem(text: "TableGlass does not answer. Open it and turn on \"Enable MCP Server\" in Preferences > MCP.")
    }

    private func post(_ body: Data) async throws -> (Int, Data) {
        let place = try await find()
        guard !place.token.isEmpty else { throw Problem(text: "No access token. Turn on \"Auto-generate Access Token\" in Preferences > MCP, or set TABLEGLASS_MCP_ACCESS_TOKEN.") }
        var request = URLRequest(url: place.url)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue("Bearer " + place.token, forHTTPHeaderField: "Authorization")
        if let session { request.setValue(session, forHTTPHeaderField: "Mcp-Session-Id") }
        let (data, response) = try await web!.data(for: request)
        let answer = response as! HTTPURLResponse
        if let new = answer.value(forHTTPHeaderField: "Mcp-Session-Id") { session = new }
        return (answer.statusCode, data)
    }

    private func forget() {
        place = nil
        web?.invalidateAndCancel()
        web = nil
        session = nil
    }

    /// Says hello again, once for all requests that found the session gone.
    private func greet() async throws {
        if let greeting { return try await greeting.value }
        guard let hello else { return }
        let task = Task {
            session = nil
            _ = try await post(hello)
            _ = try await post(Data(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#.utf8))
        }
        greeting = task
        defer { greeting = nil }
        try await task.value
    }

    func send(_ body: Data, isHello: Bool) async throws -> Data {
        if isHello { hello = body; session = nil }
        var answer: (Int, Data)
        do { answer = try await post(body) } catch let error as URLError where [.cannotConnectToHost, .networkConnectionLost].contains(error.code) {
            // Not sent twice when it may have been done already.
            let wasSent = error.code == .networkConnectionLost
            forget()
            if wasSent { throw Problem(text: "TableGlass was closed while it worked on this.") }
            if !isHello { try await greet() }
            answer = try await post(body)
        }
        if (answer.0 == 401 || answer.0 == 404), !isHello {
            // TableGlass was started anew: another token, another session.
            forget()
            try await greet()
            answer = try await post(body)
        }
        guard answer.0 == 200 || answer.0 == 202 else { throw Problem(text: String(decoding: answer.1, as: UTF8.self)) }
        return answer.1
    }

    func end() async {
        guard let place, let session, let web else { return }
        var request = URLRequest(url: place.url, timeoutInterval: 2)
        request.httpMethod = "DELETE"
        request.setValue("Bearer " + place.token, forHTTPHeaderField: "Authorization")
        request.setValue(session, forHTTPHeaderField: "Mcp-Session-Id")
        _ = try? await web.data(for: request)
    }
}

/// Whole lines, one after the other.
actor Output {
    func write(_ line: Data) {
        guard !line.isEmpty else { return }
        FileHandle.standardOutput.write(line + Data("\n".utf8))
    }
}

let bridge = Bridge(), output = Output()

if CommandLine.arguments.contains("--help") || CommandLine.arguments.contains("-h") {
    print("tableglass-mcp: an MCP server over standard input and output that passes requests on to TableGlass.\nAdd it to your AI agent as a command without arguments. The server must be on: TableGlass > Preferences > MCP.")
    exit(0)
}

func handle(_ line: String) async {
    let body = Data(line.utf8)
    let message = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
    do { await output.write(try await bridge.send(body, isHello: message?["method"] as? String == "initialize")) } catch {
        let text = (error as? Problem)?.text ?? error.localizedDescription
        complain(text)
        // Only a request is answered.
        guard let id = message?["id"], message?["method"] != nil else { return }
        let answer: [String: Any] = ["jsonrpc": "2.0", "id": id, "error": ["code": -32000, "message": text]]
        if let data = try? JSONSerialization.data(withJSONObject: answer) { await output.write(data) }
    }
}

// The first message is waited for: the others need its session.
var isFirst = true
await withTaskGroup(of: Void.self) { group in
    while let line = readLine() {
        guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
        if isFirst { await handle(line); isFirst = false } else { group.addTask { await handle(line) } }
    }
    // The other side is gone: nobody waits for what is still running.
    group.cancelAll()
}
await bridge.end()
