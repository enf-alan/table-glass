import Foundation

/// Adds the server to coding agents of this Mac.
struct ClientSetup: Sendable {
    /// Agents whose settings the app writes itself.
    enum Client: String, CaseIterable, Sendable { case claude = "Claude Code", codex = "Codex" }
    enum State: Equatable, Sendable { case absent, added, stale }

    /// Agents the user sets up with a piece of text to copy.
    enum Other: String, CaseIterable, Sendable {
        case cursor = "Cursor", vscode = "VS Code (GitHub Copilot)", cline = "Cline", kilo = "Kilo Code", opencode = "OpenCode", kiro = "Kiro"
        case copilot = "GitHub Copilot CLI", droid = "Factory Droid", antigravity = "Antigravity", manual = "Another agent", http = "HTTP Server"

        var place: String {
            switch self {
            case .cursor: "~/.cursor/mcp.json"
            case .vscode: "the file that \"MCP: Open User Configuration\" of the Command Palette opens"
            case .cline: "the file that \"Configure MCP Servers\" in Cline opens"
            case .kilo: "the file that \"Edit Global MCP\" in the settings of Kilo Code opens"
            case .opencode: "~/.config/opencode/opencode.json"
            case .kiro: "~/.kiro/settings/mcp.json"
            case .copilot: "~/.copilot/mcp-config.json"
            case .droid: "~/.factory/mcp.json"
            case .antigravity: "the file that \"View raw config\" under Manage MCP Servers opens"
            case .manual: "the settings of the agent. It is a server over standard input and output (stdio), without arguments"
            case .http: "the settings of the agent. It is a Streamable HTTP server; make an access token for it first"
            }
        }

        func text(program: String, endpoint: String) -> String {
            let path = JSONValue.string(program).text
            switch self {
            case .vscode: return "{\n  \"servers\": {\n    \"tableglass\": {\n      \"type\": \"stdio\",\n      \"command\": \(path)\n    }\n  }\n}"
            case .opencode: return "{\n  \"mcp\": {\n    \"tableglass\": {\n      \"type\": \"local\",\n      \"command\": [\(path)],\n      \"enabled\": true\n    }\n  }\n}"
            case .droid: return "{\n  \"mcpServers\": {\n    \"tableglass\": {\n      \"type\": \"stdio\",\n      \"command\": \(path),\n      \"args\": []\n    }\n  }\n}"
            case .copilot: return "{\n  \"mcpServers\": {\n    \"tableglass\": {\n      \"type\": \"local\",\n      \"command\": \(path),\n      \"args\": [],\n      \"tools\": [\"*\"]\n    }\n  }\n}"
            case .manual: return program
            case .http: return "\(endpoint)\nAuthorization: Bearer <access token>"
            default: return "{\n  \"mcpServers\": {\n    \"tableglass\": {\n      \"command\": \(path),\n      \"args\": []\n    }\n  }\n}"
            }
        }
    }

    static let name = "tableglass"
    var home = FileManager.default.homeDirectoryForCurrentUser
    var program = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/tableglass-mcp").path

    private var codexFile: URL { home.appendingPathComponent(".codex/config.toml") }

    func state(_ client: Client) -> State {
        let command: String?
        switch client {
        case .claude:
            guard let data = try? Data(contentsOf: home.appendingPathComponent(".claude.json")), let all = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return .absent }
            command = ((all["mcpServers"] as? [String: Any])?[Self.name] as? [String: Any]).map { $0["command"] as? String ?? "" }
        case .codex:
            guard let text = try? String(contentsOf: codexFile, encoding: .utf8), let section = Self.section(in: text) else { return .absent }
            let line = text[section].split(separator: "\n").first { $0.trimmingCharacters(in: .whitespaces).hasPrefix("command") }
            command = line?.split(separator: "=", maxSplits: 1).last.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " \"'")) } ?? ""
        }
        guard let command else { return .absent }
        return command == program ? .added : .stale
    }

    func add(_ client: Client) async throws {
        switch client {
        case .claude:
            if state(.claude) != .absent { try await claude(["mcp", "remove", "--scope", "user", Self.name]) }
            let entry = JSONValue.object(["type": .string("stdio"), "command": .string(program), "args": .array([])])
            try await claude(["mcp", "add-json", "--scope", "user", Self.name, entry.text])
        case .codex:
            var text = (try? String(contentsOf: codexFile, encoding: .utf8)) ?? ""
            if FileManager.default.fileExists(atPath: codexFile.path), text.isEmpty, (try? Data(contentsOf: codexFile))?.isEmpty != true { throw ConnectionFailure("\(codexFile.path) could not be read.") }
            if let section = Self.section(in: text) { text.removeSubrange(section) }
            while text.hasSuffix("\n\n") { text.removeLast() }
            if !text.isEmpty, !text.hasSuffix("\n") { text += "\n" }
            text += (text.isEmpty ? "" : "\n") + "[mcp_servers.\(Self.name)]\ncommand = \(JSONValue.string(program).text)\n"
            try save(text)
        }
    }

    func remove(_ client: Client) async throws {
        switch client {
        case .claude: try await claude(["mcp", "remove", "--scope", "user", Self.name])
        case .codex:
            guard var text = try? String(contentsOf: codexFile, encoding: .utf8), let section = Self.section(in: text) else { return }
            text.removeSubrange(section)
            while text.hasSuffix("\n\n") { text.removeLast() }
            try save(text)
        }
    }

    private func save(_ text: String) throws {
        try FileManager.default.createDirectory(at: codexFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        // A link to a file elsewhere (dotfiles) stays one.
        try text.write(to: codexFile.resolvingSymlinksInPath(), atomically: true, encoding: .utf8)
    }

    /// The table of this server with all it holds, to the next table.
    static func section(in text: String) -> Range<String.Index>? {
        var start: String.Index?, at = text.startIndex
        while at < text.endIndex {
            let line = text.lineRange(for: at..<at)
            let bare = text[line].trimmingCharacters(in: .whitespacesAndNewlines)
            if bare.hasPrefix("[") {
                let own = bare.hasPrefix("[mcp_servers.\(name)]") || bare.hasPrefix("[mcp_servers.\(name).")
                if let start, !own { return start..<line.lowerBound }
                if own, start == nil { start = line.lowerBound }
            }
            at = line.upperBound
        }
        return start.map { $0..<text.endIndex }
    }

    private func claude(_ arguments: [String]) async throws {
        let places = [home.appendingPathComponent(".local/bin/claude").path, "/opt/homebrew/bin/claude", "/usr/local/bin/claude", home.appendingPathComponent(".claude/local/claude").path]
        var tool = places.first { FileManager.default.isExecutableFile(atPath: $0) }
        if tool == nil, let found = try? await LocalCommand.run("/bin/zsh", ["-lc", "command -v claude"], timeout: 10), found.status == 0, found.output.hasPrefix("/") { tool = found.output }
        guard let tool else { throw ConnectionFailure("Claude Code is not installed on this Mac. Install it first, or use \"Others...\".") }
        // With the home folder of this set-up, so that a trial never touches the real settings.
        let result = try await LocalCommand.run("/usr/bin/env", ["HOME=\(home.path)", tool] + arguments, timeout: 60)
        guard result.status == 0 else { throw ConnectionFailure("Claude Code said: \(result.errors.isEmpty ? result.output : result.errors)") }
    }
}
