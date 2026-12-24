import Foundation

/// How a provider is talked to.
enum ChatWire: String, Codable, Sendable { case anthropic, responses, chat }

/// One question to a provider, in its language.
struct ChatRequest: Sendable {
    var wire: ChatWire
    var model: String
    var system: String
    var messages: [ChatMessage]
    var tools: [AgentTool]
    /// Which provider and model this goes to: only their own parts are sent back to them.
    var source: String
    /// Without the parts a provider wants back unchanged: they are refused after the chat was changed.
    var isPlain = false

    static let mostTokens = 64_000

    /// The same without what only the app knows (which workspace it is about).
    static func schema(_ tool: AgentTool) -> JSONValue {
        var tool = tool
        tool.parameters.removeAll { ["workspace_id", "board_id"].contains($0.name) }
        return tool.schema
    }

    private func parts(_ message: ChatMessage) -> JSONValue? {
        guard !isPlain, message.source == source, let raw = message.raw else { return nil }
        return try? JSONValue(strict: Data(raw.utf8))
    }

    private static func input(_ call: ChatCall) -> JSONValue {
        let value = try? JSONValue(strict: Data(call.input.utf8))
        return value?.fields != nil ? value! : .object([])
    }

    /// Every call gets an answer: a provider refuses a chat with an open one.
    private static func output(_ call: ChatCall) -> String { call.output.isEmpty ? "This was stopped by the user." : call.output }

    /// The models that can hand a declined question on.
    var fallsBack: Bool {
        wire == .anthropic && ["claude-fable-5-1", "claude-fable-5-2", "claude-opus-5", "claude-opus-5-5", "claude-opus-5-6", "claude-sonnet-5-5", "claude-sonnet-5-6"].contains(model)
    }

    var hasRaw: Bool { !isPlain && messages.contains { $0.raw != nil && $0.source == source } }

    var body: JSONValue {
        switch wire {
        case .anthropic:
            var list: [JSONValue] = []
            for message in messages {
                if message.role == .user {
                    list.append(.object(["role": .string("user"), "content": .string(message.fullText)]))
                    continue
                }
                var content = parts(message)?.items ?? []
                if content.isEmpty {
                    if !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { content.append(.object(["type": .string("text"), "text": .string(message.text)])) }
                    content += message.calls.filter { !$0.isOutside }.map { .object(["type": .string("tool_use"), "id": .string($0.id), "name": .string($0.name), "input": Self.input($0)]) }
                }
                guard !content.isEmpty else { continue }
                list.append(.object(["role": .string("assistant"), "content": .array(content)]))
                let results = message.calls.filter { !$0.isOutside }.map { call -> JSONValue in
                    .object(["type": .string("tool_result"), "tool_use_id": .string(call.id), "content": .string(Self.output(call)), "is_error": .bool(call.state != .done)])
                }
                // All of them in one message.
                if !results.isEmpty { list.append(.object(["role": .string("user"), "content": .array(results)])) }
            }
            var fields: [JSONField] = [
                JSONField("model", .string(model)), JSONField("max_tokens", .number("\(Self.mostTokens)")), JSONField("stream", .bool(true)), JSONField("system", .string(system)),
                JSONField("cache_control", .object(["type": .string("ephemeral")])), JSONField("messages", .array(list)),
            ]
            // A question the model declines by mistake goes on with the model the provider recommends.
            if fallsBack { fields.append(JSONField("fallbacks", .string("default"))) }
            if !tools.isEmpty {
                fields.append(JSONField("tools", .array(tools.map { .object(["name": .string($0.name), "description": .string($0.about), "input_schema": Self.schema($0)]) })))
            }
            return .object(fields)
        case .responses:
            var list: [JSONValue] = []
            for message in messages {
                if message.role == .user {
                    list.append(.object(["role": .string("user"), "content": .string(message.fullText)]))
                    continue
                }
                if let items = parts(message)?.items, !items.isEmpty { list += items } else {
                    if !message.text.isEmpty { list.append(.object(["role": .string("assistant"), "content": .string(message.text)])) }
                    list += message.calls.filter { !$0.isOutside }.map { .object(["type": .string("function_call"), "call_id": .string($0.id), "name": .string($0.name), "arguments": .string(Self.input($0).text)]) }
                }
                list += message.calls.filter { !$0.isOutside }.map { .object(["type": .string("function_call_output"), "call_id": .string($0.id), "output": .string(Self.output($0))]) }
            }
            var fields: [JSONField] = [
                JSONField("model", .string(model)), JSONField("instructions", .string(system)), JSONField("input", .array(list)), JSONField("stream", .bool(true)),
                // Nothing of the chat is kept at the provider for later requests.
                JSONField("store", .bool(false)),
            ]
            if !isPlain { fields.append(JSONField("include", .array([.string("reasoning.encrypted_content")]))) }
            if !tools.isEmpty {
                fields.append(JSONField("tools", .array(tools.map {
                    .object(["type": .string("function"), "name": .string($0.name), "description": .string($0.about), "parameters": Self.schema($0), "strict": .bool(false)])
                })))
            }
            return .object(fields)
        case .chat:
            var list: [JSONValue] = [.object(["role": .string("system"), "content": .string(system)])]
            for message in messages {
                if message.role == .user {
                    list.append(.object(["role": .string("user"), "content": .string(message.fullText)]))
                    continue
                }
                let calls = message.calls.filter { !$0.isOutside }
                guard !message.text.isEmpty || !calls.isEmpty else { continue }
                if let own = parts(message), own.fields != nil { list.append(own) } else {
                    var fields = [JSONField("role", .string("assistant")), JSONField("content", message.text.isEmpty ? .null : .string(message.text))]
                    if !calls.isEmpty {
                        fields.append(JSONField("tool_calls", .array(calls.map {
                            .object(["id": .string($0.id), "type": .string("function"), "function": .object(["name": .string($0.name), "arguments": .string(Self.input($0).text)])])
                        })))
                    }
                    list.append(.object(fields))
                }
                list += calls.map { .object(["role": .string("tool"), "tool_call_id": .string($0.id), "content": .string(Self.output($0))]) }
            }
            var fields: [JSONField] = [JSONField("model", .string(model)), JSONField("messages", .array(list)), JSONField("stream", .bool(true))]
            if !tools.isEmpty {
                fields.append(JSONField("tools", .array(tools.map {
                    .object(["type": .string("function"), "function": .object(["name": .string($0.name), "description": .string($0.about), "parameters": Self.schema($0)])])
                })))
            }
            return .object(fields)
        }
    }
}

/// What comes out of an answer while it is written.
enum ChatEvent: Equatable, Sendable {
    case text(String)
    /// Set by programs that work by themselves.
    case call(ChatCall)
}

/// Puts an answer together from the pieces a provider sends.
struct ChatReader: Sendable {
    let wire: ChatWire
    private(set) var text = ""
    private(set) var calls: [ChatCall] = []
    private(set) var raw: String?
    /// The provider said that the answer is complete.
    private(set) var isDone = false
    /// It was only accepted without the parts of earlier answers.
    var wasPlain = false
    /// Why it is not a whole answer.
    private(set) var note: String?

    private var blocks: [Int: [JSONField]] = [:]
    private var partial: [Int: String] = [:]
    private var callBlocks: [Int] = []
    private var items: [JSONValue] = []
    private var tools: [Int: (id: String, name: String, arguments: String, extra: [JSONField])] = [:]
    private var reasoning = ""
    private var reason = ""

    init(_ wire: ChatWire) { self.wire = wire }

    static func set(_ fields: inout [JSONField], _ name: String, _ value: JSONValue) {
        if let at = fields.firstIndex(where: { $0.name == name }) { fields[at] = JSONField(name, value) } else { fields.append(JSONField(name, value)) }
    }

    /// A line of the stream; gives the new text in it.
    mutating func read(_ line: String) throws -> String? {
        guard line.hasPrefix("data:") else { return nil }
        let data = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        if data == "[DONE]" { isDone = true; return nil }
        guard !data.isEmpty, let event = try? JSONValue(strict: Data(data.utf8)) else { return nil }
        if let problem = Self.problem(event) { throw ConnectionFailure(problem) }
        let new = switch wire { case .anthropic: anthropic(event); case .responses: responses(event); case .chat: chat(event) }
        text += new ?? ""
        return new
    }

    /// The message of an error, in any of the forms providers use.
    static func problem(_ value: JSONValue) -> String? {
        if let first = value.items?.first { return problem(first) }
        guard let error = value["error"], error != .null else {
            return value["type"]?.stringValue == "error" ? value["message"]?.stringValue ?? "The provider reported an error." : nil
        }
        return error["message"]?.stringValue ?? error.stringValue ?? error.text
    }

    private mutating func anthropic(_ event: JSONValue) -> String? {
        let index = event["index"]?.intValue ?? 0
        switch event["type"]?.stringValue {
        case "content_block_start":
            blocks[index] = event["content_block"]?.fields ?? []
            return blocks[index]?.first { $0.name == "type" }?.value == .string("text") ? event["content_block"]?["text"]?.stringValue : nil
        case "content_block_delta":
            guard let delta = event["delta"], var block = blocks[index] else { return nil }
            defer { blocks[index] = block }
            func add(_ name: String) {
                let old = block.first { $0.name == name }?.value.stringValue ?? ""
                Self.set(&block, name, .string(old + (delta[name]?.stringValue ?? "")))
            }
            switch delta["type"]?.stringValue {
            case "text_delta":
                add("text")
                return delta["text"]?.stringValue
            case "thinking_delta": add("thinking")
            case "signature_delta": add("signature")
            case "input_json_delta": partial[index, default: ""] += delta["partial_json"]?.stringValue ?? ""
            default: break
            }
        case "content_block_stop":
            guard let block = blocks[index], block.first(where: { $0.name == "type" })?.value == .string("tool_use") else { return nil }
            let words = partial[index] ?? "", value = JSONValue.object(block)
            let input = words.isEmpty ? value["input"]?.text ?? "{}" : words
            Self.set(&blocks[index]!, "input", (try? JSONValue(strict: Data(input.utf8))) ?? .object([]))
            calls.append(ChatCall(id: value["id"]?.stringValue ?? "", name: value["name"]?.stringValue ?? "", input: input))
            callBlocks.append(index)
        case "message_delta":
            reason = event["delta"]?["stop_reason"]?.stringValue ?? reason
            if reason == "refusal" { note = event["delta"]?["stop_details"]?["explanation"]?.stringValue ?? "The model declined to answer this." }
        case "message_stop":
            isDone = true
            if let turn = blocks.filter({ JSONValue.object($0.value)["type"]?.stringValue == "fallback" }).keys.max() {
                // Another model went on from here: what the first one thought and asked for does not count.
                calls = zip(callBlocks, calls).filter { $0.0 > turn }.map(\.1)
                blocks = blocks.filter { $0.key >= turn || JSONValue.object($0.value)["type"]?.stringValue == "text" }
            }
            raw = JSONValue.array(blocks.sorted { $0.key < $1.key }.map { .object($0.value) }.filter { !($0["type"]?.stringValue == "text" && $0["text"]?.stringValue?.isEmpty != false) }).text
            finish(calling: "tool_use", cut: "max_tokens")
        default: break
        }
        return nil
    }

    private mutating func responses(_ event: JSONValue) -> String? {
        switch event["type"]?.stringValue {
        case "response.output_text.delta", "response.refusal.delta": return event["delta"]?.stringValue
        case "response.output_item.done":
            guard let item = event["item"] else { return nil }
            items.append(item)
            if item["type"]?.stringValue == "function_call" {
                calls.append(ChatCall(id: item["call_id"]?.stringValue ?? "", name: item["name"]?.stringValue ?? "", input: item["arguments"]?.stringValue ?? "{}"))
            }
        case "response.completed":
            isDone = true
            raw = JSONValue.array(items).text
        case "response.incomplete":
            isDone = true
            calls = []
            note = event["response"]?["incomplete_details"]?["reason"]?.stringValue == "content_filter" ? "The model declined to answer this." : "The answer was cut off: it is too long."
        case "response.failed":
            isDone = true
            calls = []
            note = event["response"].flatMap(Self.problem) ?? "The provider could not answer."
        default: break
        }
        return nil
    }

    private mutating func chat(_ event: JSONValue) -> String? {
        guard let choice = event["choices"]?.items?.first else { return nil }
        let delta = choice["delta"]
        if let words = (delta?["reasoning_content"] ?? delta?["reasoning"])?.stringValue { reasoning += words }
        for (place, piece) in (delta?["tool_calls"]?.items ?? []).enumerated() {
            let index = piece["index"]?.intValue ?? place
            var tool = tools[index] ?? ("", "", "", [])
            if let id = piece["id"]?.stringValue, !id.isEmpty { tool.id = id }
            tool.name += piece["function"]?["name"]?.stringValue ?? ""
            tool.arguments += piece["function"]?["arguments"]?.stringValue ?? ""
            // Such as the signature Google wants back.
            for field in piece.fields ?? [] where !["index", "id", "type", "function"].contains(field.name) { Self.set(&tool.extra, field.name, field.value) }
            tools[index] = tool
        }
        let new = delta?["content"]?.stringValue
        if let end = choice["finish_reason"]?.stringValue, !end.isEmpty {
            reason = end
            isDone = true
            if end == "content_filter" { note = "The model declined to answer this." }
            calls = tools.sorted { $0.key < $1.key }.map { ChatCall(id: $0.value.id.isEmpty ? "call_\($0.key)_\(UUID().uuidString.prefix(8))" : $0.value.id, name: $0.value.name, input: $0.value.arguments.isEmpty ? "{}" : $0.value.arguments) }
            let words = text + (new ?? "")
            var fields = [JSONField("role", .string("assistant")), JSONField("content", words.isEmpty ? .null : .string(words))]
            if !reasoning.isEmpty { fields.append(JSONField("reasoning_content", .string(reasoning))) }
            if !calls.isEmpty {
                let extras = tools.sorted { $0.key < $1.key }.map(\.value.extra)
                fields.append(JSONField("tool_calls", .array(zip(calls, extras).map { call, extra in
                    .object([JSONField("id", .string(call.id)), JSONField("type", .string("function")), JSONField("function", .object(["name": .string(call.name), "arguments": .string(call.input)]))] + extra)
                })))
            }
            raw = JSONValue.object(fields).text
            // Some servers say "stop" also when there are calls.
            finish(calling: end == "stop" ? "stop" : "tool_calls", cut: "length")
        }
        return new
    }

    /// Calls are run only when the answer ended with them.
    private mutating func finish(calling: String, cut: String) {
        if reason == cut { note = "The answer was cut off: it is too long." }
        if reason != calling {
            if !calls.isEmpty { raw = nil }
            calls = []
        }
    }
}

/// Sends requests to providers over the network.
struct ChatNetwork: Sendable {
    /// A key must not follow a redirect to another place.
    private final class Straight: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? { nil }
    }

    private static let session: URLSession = {
        let settings = URLSessionConfiguration.ephemeral
        // Models think for a while before the first word.
        settings.timeoutIntervalForRequest = 600
        settings.timeoutIntervalForResource = 3600
        return URLSession(configuration: settings, delegate: Straight(), delegateQueue: nil)
    }()

    struct Refusal: LocalizedError { var status: Int; var text: String; var errorDescription: String? { text } }

    static func request(_ url: URL, wire: ChatWire, key: String, body: JSONValue? = nil) -> URLRequest {
        var request = URLRequest(url: url)
        if wire == .anthropic {
            request.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
            request.setValue(key, forHTTPHeaderField: "x-api-key")
        } else if !key.isEmpty {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        if let body {
            request.httpMethod = "POST"
            request.httpBody = Data(body.text.utf8)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return request
    }

    private static func check(_ response: URLResponse, _ body: () async throws -> Data) async throws {
        guard let status = (response as? HTTPURLResponse)?.statusCode, status != 200 else { return }
        let data = try await body(), json = try? JSONValue(strict: data)
        let said = json.flatMap(ChatReader.problem) ?? String(decoding: data.prefix(300), as: UTF8.self)
        let what = switch status {
        case 401, 403: "The API key was not accepted."
        case 402: "The account has no credit left."
        case 404: "The provider does not know this model or address."
        case 429: "Too many requests, or the account's limit is reached."
        case 300..<400: "The server sends to another address. Enter that address in the settings."
        case 500...: "The provider has a problem now. Try again later."
        default: "The provider refused the request."
        }
        throw Refusal(status: status, text: said.isEmpty ? "\(what) (\(status))" : "\(what) (\(status)) \(said)")
    }

    static func models(_ url: URL, wire: ChatWire, key: String) async throws -> [String] {
        var request = request(url, wire: wire, key: key)
        request.timeoutInterval = 20
        let (data, response) = try await session.data(for: request)
        try await check(response) { data }
        let list = (try? JSONValue(strict: data))?["data"]?.items ?? []
        let names = list.compactMap { $0["id"]?.stringValue }.map { $0.hasPrefix("models/") ? String($0.dropFirst(7)) : $0 }
        // Models that do not write text.
        let others = ["embed", "whisper", "tts", "dall-e", "image", "audio", "realtime", "moderation", "transcribe", "sora", "veo", "imagen", "rerank"]
        return names.filter { name in !others.contains { name.lowercased().contains($0) } }
    }

    static func answer(_ request: ChatRequest, url: URL, key: String, event: @escaping @MainActor (ChatEvent) -> Void) async throws -> ChatReader {
        do { return try await send(request, url: url, key: key, event: event) } catch let refusal as Refusal where refusal.status == 400 && !request.isPlain && (request.hasRaw || request.wire == .responses) {
            // The parts from earlier answers fit no more (the chat was changed), or the model does not know them.
            var plain = request
            plain.isPlain = true
            var reader = try await send(plain, url: url, key: key, event: event)
            reader.wasPlain = true
            return reader
        }
    }

    private static func send(_ request: ChatRequest, url: URL, key: String, event: @escaping @MainActor (ChatEvent) -> Void) async throws -> ChatReader {
        var message = Self.request(url, wire: request.wire, key: key, body: request.body)
        if request.fallsBack { message.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta") }
        let (bytes, response) = try await session.bytes(for: message)
        try await check(response) {
            var data = Data()
            for try await byte in bytes { data.append(byte); if data.count > 20_000 { break } }
            return data
        }
        var reader = ChatReader(request.wire)
        for try await line in bytes.lines {
            if let new = try reader.read(line), !new.isEmpty { await event(.text(new)) }
        }
        try Task.checkCancellation()
        guard reader.isDone else { throw ConnectionFailure("The connection ended before the answer was complete.") }
        return reader
    }
}
