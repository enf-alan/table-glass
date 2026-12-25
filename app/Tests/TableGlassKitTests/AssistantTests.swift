import Foundation
import Testing
@testable import TableGlassKit

/// A provider on this Mac that says what it is told to say. No real key and no real provider is ever used.
private final class FakeProvider: @unchecked Sendable {
    private let lock = NSLock()
    private var answers: [(Int, String)] = []
    private var got: [HTTPRequest] = []
    private var server: HTTPServer?
    var port: UInt16 = 0
    var requests: [HTTPRequest] { lock.withLock { got } }
    func body(_ index: Int) -> JSONValue { (try? JSONValue(strict: requests[index].body)) ?? .null }

    func start() async throws {
        let server = HTTPServer { [self] request in
            let (status, text) = lock.withLock { () -> (Int, String) in
                got.append(request)
                return answers.isEmpty ? (500, "{}") : answers.removeFirst()
            }
            return HTTPResponse(status: status, headers: ["Content-Type": status == 200 ? "text/event-stream" : "application/json"], body: Data(text.utf8))
        }
        for _ in 0..<20 {
            port = UInt16.random(in: 20_000...45_000)
            do { try await server.start(port: port, identity: nil); self.server = server; return } catch { continue }
        }
        throw ConnectionFailure("No free port")
    }

    func say(_ events: [String], status: Int = 200) { lock.withLock { answers.append((status, status == 200 ? events.map { "data: \($0)\n\n" }.joined() : events.joined())) } }
    func sayText(_ text: String) { say([#"{"choices":[{"index":0,"delta":{"content":\#(JSONValue.string(text).text)}}]}"#, #"{"choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}"#, "[DONE]"]) }
    func sayCall(_ name: String, _ input: String, id: String = "c1") {
        say([
            #"{"choices":[{"index":0,"delta":{"reasoning_content":"hm","tool_calls":[{"index":0,"id":"\#(id)","type":"function","function":{"name":"\#(name)","arguments":""},"extra_content":{"google":{"thought_signature":"sig"}}}]}}]}"#,
            #"{"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"function":{"arguments":\#(JSONValue.string(input).text)}}]}}]}"#,
            #"{"choices":[{"index":0,"delta":{},"finish_reason":"tool_calls"}]}"#, "[DONE]",
        ])
    }
}

private final class ShopServer: WorkspaceBackend, QueryRunning, TableScripting, @unchecked Sendable {
    private let lock = NSLock()
    private var asked: [String] = []
    var ran: [String] { lock.withLock { asked } }
    var usesBackslashEscapes: Bool { false }
    var runner: QueryRunning? { self }
    func serverVersion() async throws -> String { "Test 1" }
    func loadItems() async throws -> [SidebarSection] { [SidebarSection(title: "Tables", items: [SidebarItem(name: "orders", kind: .table, group: "Tables"), SidebarItem(name: "customers", kind: .table, group: "Tables")])] }
    func disconnect() async {}
    func cancelQuery() async {}
    func tableSummary(table: String, schema: String?) async throws -> TableSummary { throw ConnectionFailure("Not here") }
    func tableScript(table: String, schema: String?) async throws -> String { "CREATE TABLE \(table) (id int);" }
    func run(sql: String, maxRows: Int?) async -> QueryOutcome {
        lock.withLock { asked.append(sql) }
        guard sql.uppercased().hasPrefix("SELECT") else { return QueryOutcome(results: [QueryResult(rowsAffected: 1)]) }
        return QueryOutcome(results: [QueryResult(columns: [GridColumn(name: "city", typeName: "text")], rows: [[.text("Bonn")]])])
    }
}

private struct ShopConnector: WorkspaceConnector {
    let server: ShopServer
    func open(_ connection: SavedConnection) async throws -> WorkspaceBackend { server }
}

@MainActor
private final class Setup {
    let provider = FakeProvider(), server = ShopServer()
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tg-chat-\(UUID().uuidString)")
    let settings: ChatSettings
    let workspace: WorkspaceModel
    let desk: AgentDesk
    let model: ChatModel

    init(_ mode: SafeMode = .silent) async throws {
        try await provider.start()
        settings = ChatSettings(defaults: UserDefaults(suiteName: testSuite("tg-chat-\(UUID().uuidString)"))!, secrets: MemoryNamedSecrets())
        settings.programs = ChatPrograms()
        let id = settings.add(.custom)
        settings[id]?.host = "http://127.0.0.1:\(provider.port)"
        settings[id]?.model = "test-model"
        try settings.setKey("test-key", id)
        settings.defaultID = id
        var connection = SavedConnection(driver: .postgres)
        connection.name = "Shop"
        connection.safeMode = mode
        let connector = ShopConnector(server: server)
        let workspace = WorkspaceModel(connection: connection, connector: connector)
        self.workspace = workspace
        await workspace.connect()
        let desk = AgentDesk(environment: AgentEnvironment(
            connections: { [connection] }, workspaces: { [workspace] }, open: { _, _, _ in "No." }, close: { _ in },
            link: { connection, _ in WorkspaceModel(connection: connection, connector: connector) }, show: { _ in }
        ))
        self.desk = desk
        model = ChatModel(.workspace(workspace), settings: settings, store: ChatStore(folder: folder))
        model.desk = { desk }
        model.center = { nil }
    }

    func ask(_ text: String) async {
        model.draft = text
        model.send()
        await idle()
    }
    func idle() async { await wait { !self.model.isRunning } }
    func wait(_ done: () -> Bool) async { for _ in 0..<1000 where !done() { try? await Task.sleep(for: .milliseconds(5)) } }
    var calls: [ChatCall] { model.chat.messages.flatMap(\.calls) }
}

@MainActor
@Suite("Assistant")
struct AssistantTests {
    private func read(_ wire: ChatWire, _ events: [String]) throws -> ChatReader {
        var reader = ChatReader(wire)
        for event in events { _ = try reader.read("data: " + event) }
        return reader
    }

    private let start = #"{"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":"","signature":""}}"#

    @Test("An answer of Anthropic: text, a call, and its blocks kept as they were")
    func anthropic() throws {
        let reader = try read(.anthropic, [
            #"{"type":"message_start","message":{"id":"m"}}"#, start, #"{"type":"content_block_delta","index":0,"delta":{"type":"signature_delta","signature":"SIG"}}"#, #"{"type":"content_block_stop","index":0}"#,
            #"{"type":"content_block_start","index":1,"content_block":{"type":"text","text":""}}"#, #"{"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"Let me "}}"#,
            #"{"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"look."}}"#, #"{"type":"content_block_stop","index":1}"#,
            #"{"type":"content_block_start","index":2,"content_block":{"type":"tool_use","id":"t1","name":"list_tables","input":{}}}"#,
            #"{"type":"content_block_delta","index":2,"delta":{"type":"input_json_delta","partial_json":"{\"schema\":"}}"#, #"{"type":"content_block_delta","index":2,"delta":{"type":"input_json_delta","partial_json":"\"a\"}"}}"#, #"{"type":"content_block_stop","index":2}"#,
            #"{"type":"message_delta","delta":{"stop_reason":"tool_use"}}"#, #"{"type":"message_stop"}"#,
        ])
        #expect(reader.isDone && reader.text == "Let me look." && reader.note == nil)
        #expect(reader.calls.map(\.name) == ["list_tables"] && reader.calls[0].input == #"{"schema":"a"}"#)
        var question = ChatMessage(.user, "hi"), answer = ChatMessage(.assistant, reader.text)
        question.context = [ChatContext(name: "t", schema: "s", definition: "CREATE TABLE t")]
        answer.calls = reader.calls
        answer.calls[0].output = "[]"
        answer.calls[0].state = .done
        answer.raw = reader.raw
        answer.source = "a/m"
        var request = ChatRequest(wire: .anthropic, model: "claude-opus-5-6", system: "S", messages: [question, answer], tools: AgentTools.database, source: "a/m")
        var list = request.body["messages"]?.items ?? []
        #expect(list.count == 3)
        #expect(list[0]["content"]?.stringValue == "Definition of s.t:\nCREATE TABLE t\n\nhi")
        #expect(list[1]["content"]?.items?.first?["signature"]?.stringValue == "SIG")
        #expect(list[1]["content"]?.items?.last?["input"]?["schema"]?.stringValue == "a")
        #expect(list[2]["content"]?.items?.first?["tool_use_id"]?.stringValue == "t1")
        #expect(request.body["fallbacks"]?.stringValue == "default")
        #expect(!request.body.text.contains("workspace_id\":{") && request.body["temperature"] == nil)
        // Another model gets the answer without the signed parts.
        request.source = "a/other"
        list = request.body["messages"]?.items ?? []
        #expect(!list[1].text.contains("SIG") && list[1].text.contains("Let me look."))
    }

    @Test("What a model that handed the question on had begun does not count; a refusal runs nothing")
    func fallback() throws {
        let call = { (index: Int, id: String) in [#"{"type":"content_block_start","index":\#(index),"content_block":{"type":"tool_use","id":"\#(id)","name":"list_tables","input":{}}}"#, #"{"type":"content_block_stop","index":\#(index)}"#] }
        let events = [start] + call(1, "old") + [#"{"type":"content_block_start","index":2,"content_block":{"type":"fallback","from":{"model":"a"},"to":{"model":"b"}}}"#] + call(3, "new")
        let end = { (reason: String) in [#"{"type":"message_delta","delta":{"stop_reason":"\#(reason)"}}"#, #"{"type":"message_stop"}"#] }
        let reader = try read(.anthropic, events + end("tool_use"))
        #expect(reader.calls.map(\.id) == ["new"])
        #expect(reader.raw?.contains("old") == false && reader.raw?.contains("thinking") == false && reader.raw?.contains("fallback") == true)
        let refused = try read(.anthropic, events + end("refusal"))
        #expect(refused.calls.isEmpty && refused.raw == nil && refused.note?.contains("declined") == true)
        #expect(try read(.anthropic, events + end("max_tokens")).note?.contains("cut off") == true)
        #expect(throws: (any Error).self) { try read(.anthropic, [#"{"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}"#]) }
    }

    @Test("An answer of OpenAI's Responses")
    func responses() throws {
        let reader = try read(.responses, [
            #"{"type":"response.output_item.done","output_index":0,"item":{"type":"reasoning","id":"r","encrypted_content":"ENC"}}"#, #"{"type":"response.output_text.delta","delta":"Hi"}"#,
            #"{"type":"response.output_item.done","output_index":1,"item":{"type":"function_call","call_id":"f1","name":"describe_table","arguments":"{\"table\":\"a\"}"}}"#, #"{"type":"response.completed","response":{}}"#,
        ])
        #expect(reader.isDone && reader.text == "Hi" && reader.calls.map(\.id) == ["f1"])
        var answer = ChatMessage(.assistant, "Hi")
        (answer.raw, answer.source, answer.calls) = (reader.raw, "o/m", reader.calls)
        let request = ChatRequest(wire: .responses, model: "m", system: "S", messages: [ChatMessage(.user, "q"), answer], tools: AgentTools.saved, source: "o/m")
        let input = request.body["input"]?.items ?? []
        #expect(input.map { $0["type"]?.stringValue ?? "" } == ["", "reasoning", "function_call", "function_call_output"])
        #expect(input.last?["output"]?.stringValue == "This was stopped by the user.")
        #expect(request.body["store"]?.boolValue == false)
        #expect(try read(.responses, [#"{"type":"response.failed","response":{"error":{"message":"No quota"}}}"#]).note == "No quota")
    }

    @Test("Markdown: text, lists, tables and code that is still being written")
    func blocks() {
        let blocks = ChatBlock.blocks("# Top\nOne\ntwo\n\n- a\n  1. b\n\n| x | y |\n|---|---|\n| 1 | 2 |\n\n```sql\nSELECT 1;\n\n-- end\n```\nafter\n```\nopen")
        #expect(blocks == [
            .heading("Top"), .text("One\ntwo"), .bullet("a", mark: "•", level: 0), .bullet("b", mark: "1.", level: 1), .table([["x", "y"], ["1", "2"]]),
            .code("SELECT 1;\n\n-- end", language: "sql"), .text("after"), .code("open", language: ""),
        ])
        #expect(ChatBlock.styled("see [this](https://example.com/?q=secret) **now**").runs.allSatisfy { $0.link == nil })
    }

    @Test("The model reads a table by itself and gets the rows; what providers want back is sent back")
    func reads() async throws {
        let setup = try await Setup(), provider = setup.provider
        provider.sayCall("execute_read_query", #"{"query":"SELECT city FROM orders","workspace_id":"w99"}"#)
        provider.sayText("It is **Bonn**.")
        await setup.model.toggle(setup.workspace.sections[0].items[0])
        #expect(setup.model.context.map(\.definition) == ["CREATE TABLE orders (id int);"])
        await setup.ask("Which city?")
        #expect(setup.model.problem == nil)
        #expect(setup.model.chat.messages.map(\.role) == [.user, .assistant, .assistant])
        #expect(setup.calls.map(\.state) == [.done] && setup.calls[0].output.contains("Bonn"))
        #expect(setup.model.chat.messages.last?.text == "It is **Bonn**." && setup.model.context.isEmpty)
        #expect(provider.requests.map(\.path) == ["/v1/chat/completions", "/v1/chat/completions"])
        #expect(provider.requests[0].headers["authorization"] == "Bearer test-key")
        let first = provider.body(0)["messages"]?.items ?? [], second = provider.body(1)["messages"]?.items ?? []
        #expect(first.last?["content"]?.stringValue?.contains("CREATE TABLE orders") == true)
        #expect(second[2]["reasoning_content"]?.stringValue == "hm" && second[2].text.contains("thought_signature"))
        #expect(second[3]["role"]?.stringValue == "tool" && second[3]["tool_call_id"]?.stringValue == "c1")
        // It is kept, and found again.
        setup.model.newChat()
        setup.model.openHistory()
        #expect(setup.model.history.map(\.name) == ["Which city?"])
        setup.model.historySearch = "bonn"
        #expect(setup.model.foundHistory.count == 1)
        setup.model.open(setup.model.history[0])
        #expect(setup.model.chat.messages.count == 3)
        let user = setup.model.chat.messages[0]
        setup.model.delete(user)
        #expect(setup.model.chat.messages.isEmpty && ChatStore(folder: setup.folder).chats(of: setup.model.owner).isEmpty)
    }

    @Test("A change waits for the user: no means it is not run, yes runs it")
    func approval() async throws {
        let setup = try await Setup()
        for allow in [false, true] {
            setup.provider.sayCall("execute_query", #"{"query":"DELETE FROM orders WHERE id = 1"}"#, id: allow ? "yes" : "no")
            setup.provider.sayText("ok")
            setup.model.draft = "delete it"
            setup.model.send()
            await setup.wait { setup.calls.last?.state == .waiting }
            #expect(!setup.server.ran.contains { $0.contains("DELETE") })
            setup.model.answerApproval(allow ? "yes" : "no", allow: allow)
            await setup.idle()
            #expect(setup.calls.last?.state == (allow ? .done : .declined))
            #expect(setup.server.ran.contains { $0.contains("DELETE") } == allow)
        }
        // A change hidden in the tool for reading is refused, not asked about.
        setup.provider.sayCall("execute_read_query", #"{"query":"DROP TABLE orders"}"#, id: "x")
        setup.provider.sayText("sorry")
        await setup.ask("drop")
        #expect(setup.calls.last?.state == .failed && !setup.server.ran.contains { $0.contains("DROP") })
    }

    @Test("Safe Mode asks on top of the approval")
    func safeMode() async throws {
        let setup = try await Setup(.alert1)
        setup.provider.sayCall("execute_read_query", #"{"query":"SELECT 1"}"#)
        setup.provider.sayText("no")
        setup.model.draft = "go"
        setup.model.send()
        await setup.wait { setup.workspace.safePrompt != nil }
        #expect(setup.workspace.safePrompt?.agent == "Assistant")
        setup.workspace.answerSafePrompt(send: false)
        await setup.idle()
        #expect(setup.calls.first?.state == .failed && !setup.server.ran.contains("SELECT 1"))
    }

    @Test("Stop while a query waits: it is never run, and the chat goes on afterwards")
    func stop() async throws {
        let setup = try await Setup()
        setup.provider.sayCall("execute_query", #"{"query":"DELETE FROM orders"}"#)
        setup.model.draft = "go"
        setup.model.send()
        await setup.wait { setup.calls.last?.state == .waiting }
        setup.model.stop()
        #expect(!setup.model.isRunning && setup.calls.last?.state == .failed)
        setup.provider.sayText("fine")
        await setup.ask("and now?")
        #expect(setup.model.chat.messages.last?.text == "fine")
        #expect(setup.provider.body(1).text.contains("stopped by the user"))
        #expect(!setup.server.ran.contains { $0.contains("DELETE") })
    }

    @Test("Refusals of the server are told, and a chat that was changed is sent again without the old parts")
    func problems() async throws {
        let setup = try await Setup()
        setup.provider.say([#"{"error":{"message":"bad key"}}"#], status: 401)
        await setup.ask("one")
        #expect(setup.model.problem?.contains("API key was not accepted") == true && setup.model.problem?.contains("bad key") == true)
        #expect(setup.model.chat.messages.count == 1)
        setup.provider.say([#"{"choices":[{"delta":{"content":"half"}}]}"#])
        await setup.ask("two")
        #expect(setup.model.problem?.contains("ended before") == true && setup.model.chat.messages.last?.text == "half")
        setup.provider.sayText("whole")
        await setup.ask("three")
        setup.provider.say([#"{"error":{"message":"signature"}}"#], status: 400)
        setup.provider.sayText("again")
        await setup.ask("four")
        #expect(setup.model.problem == nil && setup.model.chat.messages.last?.text == "again")
        #expect(setup.provider.requests.count == 5)
        #expect(setup.model.chat.messages.dropLast().allSatisfy { $0.raw == nil })
        // The key is never in the settings file nor in the chat.
        #expect(!String(decoding: try JSONEncoder().encode(setup.model.chat), as: UTF8.self).contains("test-key"))
    }

    @Test("Settings: which are ready, what is remembered, addresses")
    func settings() throws {
        let defaults = UserDefaults(suiteName: testSuite("tg-ai-\(UUID().uuidString)"))!, secrets = MemoryNamedSecrets()
        let settings = ChatSettings(defaults: defaults, secrets: secrets)
        settings.programs = ChatPrograms()
        #expect(settings.isOn && settings.ready.isEmpty && settings.standard == nil)
        try settings.setKey(" k \n", "OpenAI")
        #expect(settings.ready.map(\.name) == ["OpenAI"])
        #expect(try settings.key("OpenAI") == "k")
        #expect(try settings["OpenAI"]?.chatURL().absoluteString == "https://api.openai.com/v1/responses")
        #expect(try settings["Anthropic"]?.chatURL().absoluteString == "https://api.anthropic.com/v1/messages")
        #expect(try settings["Ollama"]?.chatURL().absoluteString == "http://localhost:11434/v1/chat/completions")
        let id = settings.add(.custom)
        settings[id]?.host = "https://ai.example.com/"
        settings[id]?.path = "/api/v2/"
        #expect(try settings[id]?.chatURL().absoluteString == "https://ai.example.com/api/v2/chat/completions")
        settings[id]?.host = "ai.example.com"
        #expect(throws: (any Error).self) { try settings[id]?.chatURL() }
        settings.isOn = false
        let again = ChatSettings(defaults: defaults, secrets: secrets)
        #expect(!again.isOn && again[id]?.path == "/api/v2/" && again.keyed == ["OpenAI"])
        again.remove("OpenAI")
        #expect(again["OpenAI"] != nil)
        again.remove(id)
        #expect(again[id] == nil)
    }

    @Test("An @ at the start of a word opens the list of tables; one inside an address does not")
    func at() async throws {
        let setup = try await Setup(), model = setup.model
        for (old, new, opens) in [("", "@", true), ("look ", "look @", true), ("me", "me@", false), ("a", "a @", false)] {
            model.picksContext = false
            model.draft = new
            model.draftChanged(from: old)
            #expect(model.picksContext == opens, "\(new)")
        }
        model.draft = "look @"
        model.contextSearch = "CUST"
        #expect(model.offers.map(\.name) == ["customers"])
        await model.toggle(model.offers[0])
        model.endPicking()
        #expect(model.draft == "look " && model.context.map(\.name) == ["customers"])
        await model.toggle(setup.workspace.sections[0].items[1])
        #expect(model.context.isEmpty)
    }

    // MARK: Programs

    private func script(_ text: String) throws -> String {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("tg-prog-\(UUID().uuidString).sh")
        try ("#!/bin/bash\n" + text).write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        return file.path
    }

    private func answer(_ kind: ChatProvider.Kind, _ text: String, messages: [ChatMessage] = [ChatMessage(.user, "How many?")]) async throws -> (text: String, calls: [ChatCall]) {
        var provider = ChatProvider(kind)
        let path = try script(text)
        provider.command = path
        provider.arguments = "--acp 'two words'"
        final class Got { var text = "", calls: [ChatCall] = [] }
        let got = Got()
        try await ProgramChat.answer(.init(provider: provider, path: path, system: "SYSTEM", messages: messages, bridge: "/x/tableglass-mcp", variables: "TOKEN=a=b")) { event in
            switch event { case .text(let new): got.text += new; case .call(let call): got.calls.append(call) }
        }
        return (got.text, got.calls)
    }

    @Test("Claude Code: only the tools of the app, the question on its input, its events")
    func claude() async throws {
        let got = try await answer(.claude, #"""
        [[ "$*" == *'--tools  --strict-mcp-config'* && "$*" == *'"command": "/x/tableglass-mcp"'* ]] || { echo "wrong arguments: $*" >&2; exit 2; }
        read -r question
        echo '{"type":"assistant","message":{"content":[{"type":"tool_use","id":"t","name":"mcp__tableglass__list_tables","input":{}}]}}'
        echo '{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"t","content":[{"type":"text","text":"orders"}]}]}}'
        echo '{"type":"stream_event","event":{"type":"content_block_start","content_block":{"type":"text"}}}'
        echo '{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"You asked: '"$question"'"}}}'
        echo '{"type":"result","is_error":false,"result":"x"}'
        """#)
        #expect(got.text == "You asked: How many?")
        #expect(got.calls.map(\.state) == [.running, .done] && got.calls.last?.name == "list_tables" && got.calls.last?.output == "orders")
        await #expect(throws: (any Error).self) { try await answer(.claude, "cat > /dev/null; echo 'not signed in' >&2; exit 1") }
        await #expect(throws: (any Error).self) { try await answer(.claude, #"cat > /dev/null; echo '{"type":"result","is_error":true,"result":"limit"}'"#) }
    }

    @Test("Codex")
    func codex() async throws {
        let got = try await answer(.codex, #"""
        cat > /dev/null
        echo '{"type":"thread.started"}'
        echo '{"type":"item.completed","item":{"id":"1","type":"mcp_tool_call","server":"tableglass","tool":"list_tables","arguments":{},"status":"completed","result":{"content":[{"type":"text","text":"orders"}]}}}'
        echo '{"type":"item.completed","item":{"id":"2","type":"agent_message","text":"One table."}}'
        echo '{"type":"turn.completed","usage":{}}'
        """#)
        #expect(got.text == "One table." && got.calls.first?.output == "orders")
    }

    @Test("An agent of the Agent Client Protocol: only the app's own tools are allowed")
    func acp() async throws {
        let got = try await answer(.agent, #"""
        [[ "$1" == --acp && "$2" == 'two words' && "$TOKEN" == a=b ]] || { echo "wrong start" >&2; exit 2; }
        read -r line; echo '{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1}}'
        read -r line; [[ "$line" == *tableglass-mcp* ]] || exit 3
        echo '{"jsonrpc":"2.0","id":2,"result":{"sessionId":"s"}}'
        read -r line
        echo '{"jsonrpc":"2.0","id":"p1","method":"session/request_permission","params":{"toolCall":{"toolCallId":"z","title":"rm -rf"},"options":[{"optionId":"a","kind":"allow_once"},{"optionId":"r","kind":"reject_once"}]}}'
        read -r one
        echo '{"jsonrpc":"2.0","method":"session/update","params":{"update":{"sessionUpdate":"tool_call","toolCallId":"y","title":"mcp__tableglass__list_tables","status":"pending"}}}'
        echo '{"jsonrpc":"2.0","id":"p2","method":"session/request_permission","params":{"toolCall":{"toolCallId":"y"},"options":[{"optionId":"a","kind":"allow_once"},{"optionId":"r","kind":"reject_once"}]}}'
        read -r two
        [[ "$one" == *'"r"'* && "$two" == *'"a"'* ]] && text=good || text=bad
        echo '{"jsonrpc":"2.0","method":"session/update","params":{"update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"'$text'"}}}}'
        echo '{"jsonrpc":"2.0","id":3,"result":{"stopReason":"end_turn"}}'
        """#)
        #expect(got.text == "good" && got.calls.first?.name == "list_tables")
        #expect(ProgramChat.words(#"a "b c" d\ e '' "x\"y""#) == ["a", "b c", "d e", "", "x\"y"])
    }

    @Test("The query goes into the editor and is run there")
    func editor() async throws {
        let setup = try await Setup()
        setup.workspace.openQuery(text: "SELECT 0;")
        setup.model.runInEditor("SELECT 1;\nSELECT 2;")
        await setup.wait { setup.server.ran.contains { $0.contains("SELECT 2") } }
        #expect(setup.workspace.currentQuery?.text == "SELECT 0;\nSELECT 1;\nSELECT 2;")
        #expect(!setup.server.ran.contains { $0.contains("SELECT 0") } && setup.server.ran.contains { $0.contains("SELECT 1") })
    }
}
