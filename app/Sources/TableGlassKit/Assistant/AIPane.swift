import SwiftUI

extension ChatSettings {
    /// Opens Settings > AI Agent; set by the app.
    static var openPane: () -> Void = {}
}

/// What the AI Agent pane shows.
@MainActor
@Observable
final class AIPaneModel {
    let settings: ChatSettings
    var picked: String
    var key = ""
    var variables = ""
    var removing: ChatProvider?
    var note: String?
    var problem: String?
    var isTesting = false

    init(_ settings: ChatSettings = .shared) {
        self.settings = settings
        picked = settings.standard?.id ?? ChatProvider.Kind.anthropic.rawValue
        pick(picked)
    }

    func pick(_ id: String) {
        picked = id
        (key, note, problem) = ("", nil, nil)
        variables = settings[id]?.kind == .agent ? settings.variables(id) : ""
        Task { await settings.loadModels(id) }
    }

    func saveKey(_ new: String) {
        do {
            try settings.setKey(new, picked)
            key = ""
            note = nil
            problem = nil
            let id = picked
            Task { await settings.loadModels(id, again: true) }
        } catch { problem = "The Keychain did not take it: \(error.localizedDescription)" }
    }

    func saveVariables() { do { try settings.setVariables(variables, picked); note = "The environment is saved." } catch { problem = error.localizedDescription } }

    /// Starts the agent and a session, without a question.
    func test() async {
        guard let provider = settings[picked], !isTesting else { return }
        isTesting = true
        (note, problem) = (nil, nil)
        defer { isTesting = false }
        let words = variables
        let work = Task { try await ProgramChat.answer(.init(provider: provider, path: "", system: "", messages: [], bridge: nil, bridgeFolder: nil, variables: words)) { _ in } }
        let limit = Task { try await Task.sleep(for: .seconds(30)); work.cancel() }
        defer { limit.cancel() }
        do {
            try await work.value
            note = "The agent works."
        } catch { problem = work.isCancelled ? "The agent did not answer within 30 seconds." : error.localizedDescription }
    }
}

struct AIPane: View {
    @Bindable var model: AIPaneModel
    @Bindable var settings: ChatSettings
    private let programs = ChatPrograms.shared

    init(model: AIPaneModel) {
        self.model = model
        settings = model.settings
    }

    var body: some View {
        let removing = model.removing
        VStack(alignment: .leading, spacing: 12) {
            Toggle("Enable Assistant Tab on the Right Sidebar", isOn: $settings.isOn).toggleStyle(.checkbox).uiID("ai.on", text: settings.isOn ? "on" : "off")
            Text("Questions, the definitions of tables and the rows it reads go straight from this Mac to the provider you choose.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .top, spacing: 14) {
                list.frame(width: 180)
                Divider()
                if let provider = settings[model.picked] { ScrollView { form(provider).padding(3).frame(maxWidth: .infinity, alignment: .leading) }.scrollBounceBehavior(.basedOnSize) }
            }
        }
        .task { await programs.look(settings) }
        .alert("Remove “\(removing?.name ?? "")”?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { model.removing = nil } }), presenting: removing) { provider in
            Button("Remove", role: .destructive) {
                settings.remove(provider.id)
                model.pick(ChatProvider.Kind.anthropic.rawValue)
            }
            Button("Cancel", role: .cancel) {}
        } message: { provider in
            Text("\(provider.kind.rawValue)\n\(provider.kind == .agent ? provider.command : provider.host)\nWhat the Keychain holds for it is removed too.")
        }
    }

    private var list: some View {
        VStack(spacing: 6) {
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(settings.providers) { provider in
                        let isReady = settings.isReady(provider)
                        Button { model.pick(provider.id) } label: {
                            HStack(spacing: 6) {
                                Circle().fill(isReady ? Color.green : Color.secondary.opacity(0.3)).frame(width: 7, height: 7)
                                Text(provider.name).lineLimit(1)
                                Spacer(minLength: 0)
                                if settings.standard?.id == provider.id { Image(systemName: "star.fill").font(.caption).help("Default Vendor") }
                            }
                            .padding(.horizontal, 8).padding(.vertical, 5)
                            .background(model.picked == provider.id ? Color.accentColor.opacity(0.25) : .clear, in: RoundedRectangle(cornerRadius: 6))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).help(isReady ? "Ready" : "Not set up").uiID("ai.provider.\(provider.name)", text: isReady ? "ready" : "")
                    }
                }
            }
            HStack {
                Menu {
                    Button("Custom LLM") { model.pick(settings.add(.custom)) }
                    Button("Custom Agent (ACP)") { model.pick(settings.add(.agent)) }
                } label: { Image(systemName: "plus") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Add").accessibilityLabel("Add").uiID("ai.add")
                Button { model.removing = settings[model.picked] } label: { Image(systemName: "trash") }
                    .buttonStyle(.borderless).help("Remove").accessibilityLabel("Remove").uiID("ai.remove")
                    .disabled(settings[model.picked].map { ChatProvider.Kind.builtIn.contains($0.kind) } ?? true)
                Spacer()
            }
        }
    }

    private func field(_ title: String, _ path: WritableKeyPath<ChatProvider, String>, prompt: String = "", id: String) -> some View {
        let picked = model.picked
        return VStack(alignment: .leading, spacing: 3) {
            if !title.isEmpty { Text(title).font(.callout) }
            TextField("", text: Binding(get: { settings[picked]?[keyPath: path] ?? "" }, set: { settings[picked]?[keyPath: path] = $0 }), prompt: Text(prompt)).textFieldStyle(.roundedBorder).uiID(id)
        }
    }

    @ViewBuilder private func form(_ provider: ChatProvider) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(provider.name).font(.headline).uiID("ai.title", text: provider.name)
            if provider.kind == .custom || provider.kind == .agent { field("Name", \.name, id: "ai.name") }
            if provider.kind == .custom || provider.kind == .ollama { field("Host", \.host, prompt: provider.kind == .ollama ? ChatProvider.Kind.ollama.base : "https://api.example.com", id: "ai.host") }
            if provider.kind == .custom {
                field("Sub Path", \.path, prompt: "/v1", id: "ai.path")
                Text("A server with the OpenAI chat API. Questions go to \((try? provider.chatURL())?.absoluteString ?? "the host").").font(.caption).foregroundStyle(.secondary).uiID("ai.url")
                if let host = try? provider.chatURL(), host.scheme == "http", !["localhost", "127.0.0.1", "::1"].contains(host.host ?? "") {
                    Label("http is not encrypted: others in the network can read the key and the chat.", systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange).uiID("ai.plain")
                }
            }
            if provider.kind.needsKey || provider.kind == .custom { keyField(provider) }
            if provider.kind == .claude || provider.kind == .codex { program(provider) }
            if provider.kind == .agent { agent(provider) } else {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Default Model").font(.callout)
                    HStack {
                        if provider.kind == .custom || provider.kind.isProgram { field("", \.model, prompt: provider.kind.isProgram ? "Default" : "Name of the model", id: "ai.modelName") }
                        Menu(provider.model.isEmpty ? "Choose..." : provider.model) { ModelChoices(settings: settings, id: provider.id) }.fixedSize().uiID("ai.model", text: provider.model)
                        if settings.loading.contains(provider.id) { ProgressView().controlSize(.small) } else if !provider.kind.isProgram {
                            Button { Task { await settings.loadModels(provider.id, again: true) } } label: { Image(systemName: "arrow.clockwise") }.buttonStyle(.borderless).help("Refresh").accessibilityLabel("Refresh").uiID("ai.refresh")
                        }
                    }
                }
                if let problem = settings.problems[provider.id] { Text(problem).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true).textSelection(.enabled).uiID("ai.modelProblem", text: problem) }
            }
            let isReady = settings.isReady(provider)
            Toggle("Default Vendor", isOn: Binding(get: { settings.standard?.id == provider.id }, set: { if $0 { settings.defaultID = provider.id } }))
                .toggleStyle(.checkbox).disabled(!isReady || settings.standard?.id == provider.id).help("New chats ask this one").uiID("ai.default", text: settings.standard?.id == provider.id ? "on" : "off")
            if let note = model.note { Label(note, systemImage: "checkmark.circle.fill").foregroundStyle(.green).uiID("ai.note", text: note) }
            if let problem = model.problem { Text(problem).font(.callout).foregroundStyle(.red).textSelection(.enabled).fixedSize(horizontal: false, vertical: true).uiID("ai.problem", text: problem) }
        }
    }

    private func keyField(_ provider: ChatProvider) -> some View {
        let isSet = settings.keyed.contains(provider.id)
        return VStack(alignment: .leading, spacing: 3) {
            Text("API Key").font(.callout)
            HStack {
                SecureField("", text: $model.key, prompt: Text(isSet ? "In the Keychain" : provider.kind == .custom ? "None" : "Paste your key")).textFieldStyle(.roundedBorder).onSubmit { if !model.key.isEmpty { model.saveKey(model.key) } }.uiID("ai.key", text: isSet ? "set" : "")
                Button("Save") { model.saveKey(model.key) }.disabled(model.key.trimmingCharacters(in: .whitespaces).isEmpty).uiID("ai.key.save")
                if isSet { Button { model.saveKey("") } label: { Image(systemName: "trash") }.buttonStyle(.borderless).help("Remove the key").accessibilityLabel("Remove the key").uiID("ai.key.remove") }
            }
            Text("Kept in the Keychain of this Mac.").font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func program(_ provider: ChatProvider) -> some View {
        let tool = programs.found[provider.id], name = provider.kind == .claude ? "claude" : "codex"
        field("Path", \.command, prompt: tool?.path ?? "Found by itself", id: "ai.command")
        HStack {
            let text = tool == nil ? "Looking..." : tool?.path == nil ? "Not found. Install it, or enter its path." : "\(tool?.version ?? "") · \(tool?.signedIn == true ? "signed in" : tool?.signedIn == false ? "not signed in" : "sign-in not known")"
            Text(text).font(.callout).uiID("ai.status", text: text)
            if programs.isLooking { ProgressView().controlSize(.small) } else {
                Button { Task { await programs.look(settings) } } label: { Image(systemName: "arrow.clockwise") }.buttonStyle(.borderless).help("Refresh").accessibilityLabel("Refresh").uiID("ai.program.refresh")
            }
        }
        if tool?.path != nil, tool?.signedIn == false {
            let command = provider.kind == .claude ? "claude auth login" : "codex login"
            HStack {
                Text("Sign in with \(command) in Terminal.").font(.callout)
                Button { ChatModel.copy(command) } label: { Image(systemName: "doc.on.doc") }.buttonStyle(.borderless).help("Copy").accessibilityLabel("Copy the command").uiID("ai.signin.copy")
            }
        }
        Text("Runs \(name) of this Mac with its own account. It reaches your databases through the MCP server, with the approval set there (Settings > MCP).").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private func agent(_ provider: ChatProvider) -> some View {
        field("Command", \.command, prompt: "/path/to/agent", id: "ai.command")
        field("Arguments", \.arguments, prompt: "--acp", id: "ai.arguments")
        VStack(alignment: .leading, spacing: 3) {
            Text("Environment").font(.callout)
            TextField("", text: $model.variables, prompt: Text("NAME=value, a line for each"), axis: .vertical).lineLimit(2...6).textFieldStyle(.roundedBorder).uiID("ai.environment")
            HStack {
                Button("Save") { model.saveVariables() }.uiID("ai.environment.save")
                Text("Kept in the Keychain of this Mac.").font(.caption).foregroundStyle(.secondary)
            }
        }
        HStack {
            Button("Test Agent") { Task { await model.test() } }.disabled(model.isTesting || provider.command.isEmpty).uiID("ai.test")
            if model.isTesting { ProgressView().controlSize(.small) }
        }
        Text("Any agent that speaks the Agent Client Protocol. It reaches your databases through the MCP server (Settings > MCP).").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}
