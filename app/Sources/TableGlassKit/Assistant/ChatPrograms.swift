import Foundation
import Observation

/// Runs a program and reads what it writes, line by line.
final class LineProgram: @unchecked Sendable {
    private let process = Process(), input = Pipe(), output = Pipe(), errors = Pipe()
    private let lock = NSLock()
    private var said = Data()

    /// The PATH of the user's shell: an app started from the Finder has only the shortest one.
    static let path: String = {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return "\(home)/.local/bin:/opt/homebrew/bin:/usr/local/bin:" + (ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin")
    }()

    init(_ program: String, _ arguments: [String], variables: [String: String] = [:], folder: URL) throws {
        process.executableURL = URL(fileURLWithPath: program)
        process.arguments = arguments
        process.currentDirectoryURL = folder
        process.environment = ProcessInfo.processInfo.environment.merging(["PATH": Self.path]) { $1 }.merging(variables) { $1 }
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
        errors.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil }
            self?.lock.withLock { self?.said.append(data); if let count = self?.said.count, count > 8000 { self?.said.removeFirst(count - 8000) } }
        }
        // Writing to a program that has ended must not end this one.
        signal(SIGPIPE, SIG_IGN)
        try process.run()
    }

    var lines: AsyncLineSequence<FileHandle.AsyncBytes> { output.fileHandleForReading.bytes.lines }
    var complaint: String { lock.withLock { String(decoding: said, as: UTF8.self) }.trimmingCharacters(in: .whitespacesAndNewlines) }

    func write(_ text: String) { try? input.fileHandleForWriting.write(contentsOf: Data(text.utf8)) }
    func endInput() { try? input.fileHandleForWriting.close() }
    func stop() { if process.isRunning { process.terminate() } }
    func end() -> Int32 {
        process.waitUntilExit()
        return process.terminationStatus
    }
}

/// The command line tools that can answer in the chat.
@MainActor
@Observable
final class ChatPrograms {
    static let shared = ChatPrograms()
    struct Tool: Equatable, Sendable { var path: String?; var version = ""; var signedIn: Bool? }

    private(set) var found: [String: Tool] = [:]
    private(set) var isLooking = false

    /// Looks for them; runs their "version" and "am I signed in" commands.
    func look(_ settings: ChatSettings) async {
        guard !isLooking else { return }
        isLooking = true
        defer { isLooking = false }
        for provider in settings.providers where provider.kind == .claude || provider.kind == .codex {
            let name = provider.kind == .claude ? "claude" : "codex", chosen = (provider.command as NSString).expandingTildeInPath
            let places = chosen.isEmpty ? LineProgram.path.split(separator: ":").map { "\($0)/\(name)" } : [chosen]
            guard let path = places.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else { found[provider.id] = Tool(); continue }
            var tool = Tool(path: path)
            tool.version = (try? await LocalCommand.run(path, ["--version"], timeout: 15))?.output.components(separatedBy: "\n").first ?? ""
            let state = try? await LocalCommand.run(path, provider.kind == .claude ? ["auth", "status"] : ["login", "status"], timeout: 15)
            tool.signedIn = state.map { $0.status == 0 && !$0.output.contains("\"loggedIn\": false") }
            found[provider.id] = tool
        }
    }
}

/// Asks a program. It gets the whole chat each time, and reaches the databases through the MCP server.
enum ProgramChat {
    struct Setup: Sendable {
        var provider: ChatProvider
        var path: String
        var system: String
        var messages: [ChatMessage]
        /// The bundled MCP program; `nil` when the server is off.
        var bridge: String?
        /// Where the server's files are, when not in the usual folder.
        var bridgeFolder: String?
        /// A custom agent's own variables.
        var variables = ""
    }

    static func prompt(_ messages: [ChatMessage]) -> String {
        guard messages.count > 1 else { return messages.last?.fullText ?? "" }
        let before = messages.dropLast().map { message in
            let queries = message.calls.map(\.query).filter { !$0.isEmpty }.map { "\n(ran: \($0))" }.joined()
            return (message.role == .user ? "User: " : "You: ") + message.fullText + queries
        }
        return "The conversation so far:\n\n" + before.joined(separator: "\n\n") + "\n\nThe user now says:\n\n" + (messages.last?.fullText ?? "")
    }

    static func answer(_ setup: Setup, event: @escaping @MainActor (ChatEvent) -> Void) async throws {
        // An empty folder: what is in the user's projects is not its business.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tg-chat-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }
        let variables = setup.bridgeFolder.map { ["TABLEGLASS_MCP_FOLDER": $0] } ?? [:]
        switch setup.provider.kind {
        case .claude: try await claude(setup, variables, folder, event)
        case .codex: try await codex(setup, variables, folder, event)
        default: try await acp(setup, variables, folder, event)
        }
    }

    /// Runs it to its end; stopping the chat stops the program.
    private static func run(_ program: LineProgram, _ read: (JSONValue) async throws -> Bool) async throws {
        try await withTaskCancellationHandler {
            defer { program.stop() }
            for try await line in program.lines {
                guard let value = try? JSONValue(strict: Data(line.utf8)) else { continue }
                if try await read(value) { return }
            }
            try Task.checkCancellation()
            let status = await Task.detached { program.end() }.value
            throw ConnectionFailure(program.complaint.isEmpty ? "The program ended (\(status)) without an answer." : String(program.complaint.suffix(600)))
        } onCancel: { program.stop() }
        try Task.checkCancellation()
    }

    private static func text(_ content: JSONValue?) -> String {
        content?.stringValue ?? content?.items?.compactMap { ($0["text"] ?? $0["content"]?["text"])?.stringValue }.joined(separator: "\n") ?? ""
    }

    private static func short(_ name: String) -> String { name.hasPrefix("mcp__tableglass__") ? String(name.dropFirst(17)) : name }

    private static func claude(_ setup: Setup, _ variables: [String: String], _ folder: URL, _ event: @escaping @MainActor (ChatEvent) -> Void) async throws {
        var servers: [JSONField] = []
        if let bridge = setup.bridge { servers.append(JSONField("tableglass", .object(["type": .string("stdio"), "command": .string(bridge), "args": .array([])]))) }
        var arguments = [
            "-p", "--output-format", "stream-json", "--verbose", "--include-partial-messages", "--no-session-persistence", "--system-prompt", setup.system,
            // Only the tools of this app: no shell, no files.
            "--tools", "", "--strict-mcp-config", "--mcp-config", JSONValue.object(["mcpServers": .object(servers)]).text, "--allowedTools", "mcp__tableglass",
        ]
        if !setup.provider.model.isEmpty { arguments += ["--model", setup.provider.model] }
        let program = try LineProgram(setup.path, arguments, variables: variables, folder: folder)
        program.write(prompt(setup.messages))
        program.endInput()
        var open: [String: ChatCall] = [:], hasText = false
        try await run(program) { line in
            switch line["type"]?.stringValue {
            case "stream_event":
                let inner = line["event"]
                if inner?["type"]?.stringValue == "content_block_start", inner?["content_block"]?["type"]?.stringValue == "text", hasText { await event(.text("\n\n")) }
                if let new = inner?["delta"]?["text"]?.stringValue { hasText = true; await event(.text(new)) }
            case "assistant":
                for part in line["message"]?["content"]?.items ?? [] where part["type"]?.stringValue == "tool_use" {
                    var call = ChatCall(id: part["id"]?.stringValue ?? "", name: short(part["name"]?.stringValue ?? ""), input: part["input"]?.text ?? "{}")
                    call.isOutside = true
                    open[call.id] = call
                    await event(.call(call))
                }
            case "user":
                for part in line["message"]?["content"]?.items ?? [] {
                    guard let id = part["tool_use_id"]?.stringValue, var call = open[id] else { continue }
                    call.output = text(part["content"])
                    call.state = part["is_error"]?.boolValue == true ? .failed : .done
                    await event(.call(call))
                }
            case "result":
                if line["is_error"]?.boolValue == true { throw ConnectionFailure(line["result"]?.stringValue ?? "Claude Code could not answer (\(line["subtype"]?.stringValue ?? "error")).") }
                if !hasText, let all = line["result"]?.stringValue { await event(.text(all)) }
                return true
            default: break
            }
            return false
        }
    }

    private static func codex(_ setup: Setup, _ variables: [String: String], _ folder: URL, _ event: @escaping @MainActor (ChatEvent) -> Void) async throws {
        var arguments = ["exec", "--json", "--skip-git-repo-check", "--ephemeral", "--sandbox", "read-only"]
        if let bridge = setup.bridge {
            arguments += ["-c", "mcp_servers.tableglass.command=\(JSONValue.string(bridge).text)", "-c", "mcp_servers.tableglass.tool_timeout_sec=600"]
            // Codex gives its servers only the variables named here.
            if let place = setup.bridgeFolder { arguments += ["-c", "mcp_servers.tableglass.env.TABLEGLASS_MCP_FOLDER=\(JSONValue.string(place).text)"] }
        }
        if !setup.provider.model.isEmpty { arguments += ["-m", setup.provider.model] }
        let program = try LineProgram(setup.path, arguments + ["-"], variables: variables, folder: folder)
        program.write(setup.system + "\n\n" + prompt(setup.messages))
        program.endInput()
        var hasText = false
        try await run(program) { line in
            let item = line["item"]
            switch (line["type"]?.stringValue, item?["type"]?.stringValue) {
            case ("item.completed", "agent_message"):
                await event(.text((hasText ? "\n\n" : "") + (item?["text"]?.stringValue ?? "")))
                hasText = true
            case (let kind?, "mcp_tool_call") where kind.hasPrefix("item."):
                var call = ChatCall(id: item?["id"]?.stringValue ?? "", name: item?["tool"]?.stringValue ?? "tool", input: item?["arguments"]?.text ?? "{}")
                call.isOutside = true
                call.output = text(item?["result"]?["content"]) + (item?["error"]?["message"]?.stringValue ?? "")
                call.state = switch item?["status"]?.stringValue { case "completed": .done; case "failed": .failed; default: .running }
                await event(.call(call))
            case ("turn.completed", _): return true
            case ("turn.failed", _): throw ConnectionFailure(ChatReader.problem(line) ?? "Codex could not answer.")
            default: break
            }
            return false
        }
    }

    /// Takes a line of words apart as a shell does: quotes keep words together.
    static func words(_ line: String) -> [String] {
        var words: [String] = [], word = "", quote: Character?, isWord = false, escaped = false
        for character in line {
            if escaped { word.append(character); escaped = false; continue }
            if character == "\\", quote != "'" { escaped = true; isWord = true; continue }
            if let open = quote { if character == open { quote = nil } else { word.append(character) }; continue }
            if character == "\"" || character == "'" { quote = character; isWord = true; continue }
            if character.isWhitespace {
                if isWord { words.append(word) }
                (word, isWord) = ("", false)
            } else { word.append(character); isWord = true }
        }
        if isWord { words.append(word) }
        return words
    }

    /// The Agent Client Protocol: JSON-RPC over standard input and output.
    private static func acp(_ setup: Setup, _ variables: [String: String], _ folder: URL, _ event: @escaping @MainActor (ChatEvent) -> Void) async throws {
        var all = variables
        for line in setup.variables.split(separator: "\n") {
            let parts = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            if parts.count == 2 { all[parts[0].trimmingCharacters(in: .whitespaces)] = String(parts[1]) }
        }
        let program = try LineProgram("/usr/bin/env", [(setup.provider.command as NSString).expandingTildeInPath] + words(setup.provider.arguments), variables: all, folder: folder)
        func send(_ fields: KeyValuePairs<String, JSONValue>) { program.write(JSONValue.object([JSONField("jsonrpc", .string("2.0"))] + fields.map { JSONField($0.key, $0.value) }).text + "\n") }
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
        send(["id": .number("1"), "method": .string("initialize"), "params": .object([
            "protocolVersion": .number("1"), "clientCapabilities": .object(["fs": .object(["readTextFile": .bool(false), "writeTextFile": .bool(false)]), "terminal": .bool(false)]),
            "clientInfo": .object(["name": .string("tableglass"), "title": .string("TableGlass"), "version": .string(version)]),
        ])])
        var calls: [String: ChatCall] = [:]
        try await run(program) { line in
            if let method = line["method"]?.stringValue {
                let params = line["params"], update = params?["update"]
                if method == "session/update" {
                    switch update?["sessionUpdate"]?.stringValue {
                    case "agent_message_chunk": if let new = update?["content"]?["text"]?.stringValue { await event(.text(new)) }
                    case "tool_call", "tool_call_update":
                        let id = update?["toolCallId"]?.stringValue ?? ""
                        var call = calls[id] ?? ChatCall(id: id, name: "tool", input: "{}")
                        call.isOutside = true
                        if let title = update?["title"]?.stringValue { call.name = short(title) }
                        if let input = update?["rawInput"], input.fields != nil { call.input = input.text }
                        let words = text(update?["content"])
                        if !words.isEmpty { call.output = words }
                        switch update?["status"]?.stringValue { case "completed": call.state = .done; case "failed": call.state = .failed; default: break }
                        calls[id] = call
                        await event(.call(call))
                    default: break
                    }
                } else if let id = line["id"] {
                    if method == "session/request_permission" {
                        // Only what it does through this app is allowed: the app asks the user before a change itself.
                        let asked = params?["toolCall"]?["toolCallId"]?.stringValue.flatMap { calls[$0]?.name } ?? params?["toolCall"]?["title"]?.stringValue ?? ""
                        let isOurs = AgentTools.all.contains { asked.contains($0.name) }
                        let option = params?["options"]?.items?.first { $0["kind"]?.stringValue == (isOurs ? "allow_once" : "reject_once") }?["optionId"]?.stringValue
                        let outcome: JSONValue = option.map { .object(["outcome": .string("selected"), "optionId": .string($0)]) } ?? .object(["outcome": .string("cancelled")])
                        send(["id": id, "result": .object(["outcome": outcome])])
                    } else {
                        send(["id": id, "error": .object(["code": .number("-32601"), "message": .string("Not offered")])])
                    }
                }
                return false
            }
            if let problem = ChatReader.problem(line) { throw ConnectionFailure(problem) }
            switch line["id"]?.intValue {
            case 1:
                let servers: [JSONValue] = setup.bridge.map { bridge in
                    [.object(["name": .string("tableglass"), "command": .string(bridge), "args": .array([]), "env": .array(variables.map { .object(["name": .string($0.key), "value": .string($0.value)]) })])]
                } ?? []
                send(["id": .number("2"), "method": .string("session/new"), "params": .object(["cwd": .string(folder.path), "mcpServers": .array(servers)])])
            case 2:
                guard let session = line["result"]?["sessionId"] else { throw ConnectionFailure("The agent started no session.") }
                // An empty question only tests whether the agent works.
                if setup.messages.isEmpty { return true }
                let words = setup.system + "\n\n" + prompt(setup.messages)
                send(["id": .number("3"), "method": .string("session/prompt"), "params": .object(["sessionId": session, "prompt": .array([.object(["type": .string("text"), "text": .string(words)])])])])
            case 3:
                let reason = line["result"]?["stopReason"]?.stringValue
                if reason == "refusal" { throw ConnectionFailure("The agent declined to answer this.") }
                return true
            default: break
            }
            return false
        }
    }
}
