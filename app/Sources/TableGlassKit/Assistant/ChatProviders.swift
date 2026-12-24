import Foundation
import Observation

/// Who answers in the chat.
struct ChatProvider: Codable, Equatable, Sendable, Identifiable {
    enum Kind: String, Codable, CaseIterable, Sendable {
        case openAI = "OpenAI", anthropic = "Anthropic", google = "Google AI", openRouter = "OpenRouter", deepSeek = "DeepSeek", ollama = "Ollama"
        case claude = "Claude CLI", codex = "Codex CLI", custom = "Custom LLM", agent = "Custom Agent (ACP)"

        static let builtIn: [Kind] = [.openAI, .anthropic, .google, .openRouter, .deepSeek, .ollama, .claude, .codex]
        /// Programs of this Mac that do the work themselves.
        var isProgram: Bool { [.claude, .codex, .agent].contains(self) }
        var needsKey: Bool { [.openAI, .anthropic, .google, .openRouter, .deepSeek].contains(self) }
        var wire: ChatWire { switch self { case .anthropic: .anthropic; case .openAI: .responses; default: .chat } }

        var base: String {
            switch self {
            case .openAI: "https://api.openai.com/v1"
            case .anthropic: "https://api.anthropic.com/v1"
            case .google: "https://generativelanguage.googleapis.com/v1beta/openai"
            case .openRouter: "https://openrouter.ai/api/v1"
            case .deepSeek: "https://api.deepseek.com"
            case .ollama: "http://localhost:11434"
            default: ""
            }
        }
    }

    var id: String
    var kind: Kind
    var name: String
    var model = ""
    /// Ollama and custom ones: where the server is.
    var host = ""
    /// A custom one: what comes before "/chat/completions".
    var path = "/v1"
    /// Programs: the file, or the command.
    var command = ""
    var arguments = ""

    init(_ kind: Kind, id: String? = nil) {
        self.kind = kind
        self.id = id ?? kind.rawValue
        name = kind.rawValue
        if kind == .ollama { host = kind.base }
    }

    private var base: String {
        func bare(_ text: String) -> String { text.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "/")) }
        switch kind {
        case .ollama: return bare(host) + "/v1"
        case .custom: return [bare(host), bare(path)].filter { !$0.isEmpty }.joined(separator: "/")
        default: return kind.base
        }
    }

    private func url(_ end: String) throws -> URL {
        guard let url = URL(string: base + end), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme), url.host?.isEmpty == false else {
            throw ConnectionFailure("The address of \(name) is not right. It looks like https://api.example.com.")
        }
        return url
    }
    func chatURL() throws -> URL { try url(kind.wire == .anthropic ? "/messages" : kind.wire == .responses ? "/responses" : "/chat/completions") }
    func modelsURL() throws -> URL { try url(kind.wire == .anthropic ? "/models?limit=1000" : "/models") }
}

/// The providers the user set up. Their keys are in the Keychain.
@MainActor
@Observable
public final class ChatSettings {
    public static let shared = ChatSettings()

    /// Whether the right sidebar has the Assistant.
    public var isOn: Bool { didSet { defaults.set(isOn, forKey: "ai.isOn") } }
    var providers: [ChatProvider] { didSet { save() } }
    var defaultID: String { didSet { defaults.set(defaultID, forKey: "ai.default") } }
    /// The models each provider offers, once asked for.
    private(set) var models: [String: [String]] = [:]
    private(set) var loading: Set<String> = []
    private(set) var problems: [String: String] = [:]
    /// Which have a key; the keys themselves stay in the Keychain.
    private(set) var keyed: Set<String>

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored var secrets: NamedSecrets
    @ObservationIgnored var programs = ChatPrograms.shared

    init(defaults: UserDefaults = .standard, secrets: NamedSecrets? = nil) {
        self.defaults = defaults
        self.secrets = secrets ?? (defaults.bool(forKey: "secrets.memory") ? MemoryNamedSecrets() : KeychainNamedSecrets())
        isOn = defaults.object(forKey: "ai.isOn") as? Bool ?? true
        defaultID = defaults.string(forKey: "ai.default") ?? ""
        keyed = Set(defaults.stringArray(forKey: "ai.keyed") ?? [])
        let kept = defaults.data(forKey: "ai.providers").flatMap { try? JSONDecoder().decode([ChatProvider].self, from: $0) } ?? []
        providers = ChatProvider.Kind.builtIn.map { kind in kept.first { $0.kind == kind } ?? ChatProvider(kind) } + kept.filter { !ChatProvider.Kind.builtIn.contains($0.kind) }
    }

    private func save() { if let data = try? JSONEncoder().encode(providers) { defaults.set(data, forKey: "ai.providers") } }

    subscript(_ id: String) -> ChatProvider? {
        get { providers.first { $0.id == id } }
        set { if let at = providers.firstIndex(where: { $0.id == id }), let newValue, providers[at] != newValue { providers[at] = newValue } }
    }

    /// Whether it can be asked something.
    func isReady(_ provider: ChatProvider) -> Bool {
        switch provider.kind {
        case .claude, .codex: programs.found[provider.id]?.path != nil
        case .agent: !provider.command.trimmingCharacters(in: .whitespaces).isEmpty
        case .ollama: !provider.model.isEmpty
        case .custom: !provider.host.isEmpty && !provider.model.isEmpty
        default: keyed.contains(provider.id)
        }
    }
    var ready: [ChatProvider] { providers.filter(isReady) }
    var standard: ChatProvider? { ready.first { $0.id == defaultID } ?? ready.first }

    func key(_ id: String) throws -> String { try secrets.secret("key." + id) ?? "" }
    func setKey(_ key: String, _ id: String) throws {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        try secrets.setSecret(key, "key." + id)
        if key.isEmpty { keyed.remove(id) } else { keyed.insert(id) }
        defaults.set(keyed.sorted(), forKey: "ai.keyed")
        models[id] = nil
        problems[id] = nil
    }

    /// What a custom agent gets in its environment, a line for each: NAME=value. Often a key, so it is in the Keychain.
    func variables(_ id: String) -> String { (try? secrets.secret("env." + id)) ?? "" }
    func setVariables(_ text: String, _ id: String) throws { try secrets.setSecret(text, "env." + id) }

    @discardableResult
    func add(_ kind: ChatProvider.Kind) -> String {
        var new = ChatProvider(kind, id: UUID().uuidString)
        let taken = Set(providers.map(\.name))
        var number = 2
        while taken.contains(new.name) { new.name = "\(kind.rawValue) \(number)"; number += 1 }
        providers.append(new)
        return new.id
    }

    func remove(_ id: String) {
        providers.removeAll { $0.id == id && !ChatProvider.Kind.builtIn.contains($0.kind) }
        try? setKey("", id)
        try? setVariables("", id)
    }

    func loadModels(_ id: String, again: Bool = false) async {
        guard let provider = self[id], !provider.kind.isProgram, again || models[id] == nil, !loading.contains(id) else { return }
        if provider.kind.needsKey, !keyed.contains(id) { return }
        loading.insert(id)
        defer { loading.remove(id) }
        problems[id] = nil
        do {
            let found = try await ChatNetwork.models(provider.modelsURL(), wire: provider.kind.wire, key: key(id))
            models[id] = provider.kind == .anthropic ? found : found.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            // The first one of Anthropic is its newest; others are not sorted, so the user chooses.
            if self[id]?.model.isEmpty == true, let first = models[id]?.first(where: { provider.kind != .anthropic || $0.contains("opus") }) ?? models[id]?.first, provider.kind == .anthropic || provider.kind == .ollama { self[id]?.model = first }
            if found.isEmpty { problems[id] = provider.kind == .ollama ? "Ollama has no model yet. Get one with: ollama pull <model>" : "The provider lists no models." }
        } catch { problems[id] = error.localizedDescription }
    }
}
