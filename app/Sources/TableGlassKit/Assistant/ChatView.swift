import SwiftUI

/// What the right sidebar shows: the row, or the Assistant.
struct RightSidebar: View {
    @Bindable var model: WorkspaceModel
    let style: AppStyle
    private let settings = ChatSettings.shared

    var body: some View {
        VStack(spacing: 0) {
            if settings.isOn {
                Picker("", selection: $model.showsAssistant) {
                    Text("Details").tag(false)
                    Text("Assistant").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(.horizontal, 12)
                .padding(.top, 8)
                .uiID("detail.tabs", text: model.showsAssistant ? "Assistant" : "Details")
            }
            if settings.isOn, model.showsAssistant {
                ChatView(model: model.assistant, style: style)
            } else {
                RowDetailSidebar(model: model, style: style)
            }
        }
    }
}

struct ChatView: View {
    @Bindable var model: ChatModel
    let style: AppStyle
    @FocusState private var isTyping: Bool

    var body: some View {
        let deleting = model.deletingMessage, deletingChat = model.deletingChat
        VStack(spacing: 0) {
            header
            if model.settings.ready.isEmpty {
                VStack(spacing: 10) {
                    Placeholder(symbol: "sparkles", title: "Set up the Assistant", text: "Add an API key, or choose a program of this Mac, in Settings > AI Agent.", style: style)
                        .frame(maxHeight: 220)
                    Button("AI Agent Settings...") { ChatSettings.openPane() }.uiID("chat.setup")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                messages
                box
            }
        }
        .task { await ChatPrograms.shared.look(model.settings) }
        .task(id: model.provider?.id) { if let id = model.provider?.id { await model.settings.loadModels(id) } }
        .alert("Clear this chat?", isPresented: $model.asksClear) {
            Button("Clear", role: .destructive) { model.clear() }
            Button("Cancel", role: .cancel) {}
        } message: { Text(facts(model.chat)) }
        .alert(deleting?.role == .user ? "Delete this question and its answers?" : "Delete this answer?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { model.deletingMessage = nil } }), presenting: deleting) { message in
            Button("Delete", role: .destructive) { model.delete(message) }
            Button("Cancel", role: .cancel) {}
        } message: { message in
            Text("“\(short(message.text.isEmpty ? message.calls.map(\.name).joined(separator: ", ") : message.text))”\n\(message.role == .user ? "You" : message.model), \(message.time.formatted(date: .abbreviated, time: .shortened))")
        }
        .alert("Delete the chat “\(short(deletingChat?.name ?? ""))”?", isPresented: Binding(get: { deletingChat != nil }, set: { if !$0 { model.deletingChat = nil } }), presenting: deletingChat) { chat in
            Button("Delete", role: .destructive) { model.delete(chat) }
            Button("Cancel", role: .cancel) {}
        } message: { Text(facts($0)) }
    }

    private func short(_ text: String) -> String { text.count > 160 ? text.prefix(160) + "…" : text }
    private func facts(_ chat: Chat) -> String {
        "\(chat.name)\n\(chat.messages.count { $0.role == .user }) questions, started \(chat.created.formatted(date: .abbreviated, time: .shortened)), last used \(chat.updated.formatted(date: .abbreviated, time: .shortened))"
    }

    // MARK: The top

    private var header: some View {
        HStack(spacing: 10) {
            Text(model.chat.name).font(.callout.weight(.semibold)).lineLimit(1).help(model.chat.name).uiID("chat.title", text: model.chat.name)
            Spacer(minLength: 4)
            icon("New Chat", "square.and.pencil", "chat.new") { model.newChat(); isTyping = true }
            icon("History", "clock.arrow.circlepath", "chat.history") { model.openHistory() }
                .popover(isPresented: $model.showsHistory, arrowEdge: .bottom) { ChatHistory(model: model) }
            Menu {
                Button("New Chat") { model.newChat() }
                Button("Clear Chat...") { model.asksClear = true }.disabled(model.chat.messages.isEmpty)
                Button("History") { model.openHistory() }
                Divider()
                Button("Settings...") { ChatSettings.openPane() }
            } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help("More").accessibilityLabel("More").uiID("chat.more")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func icon(_ title: String, _ symbol: String, _ id: String, _ act: @escaping () -> Void) -> some View {
        Button(action: act) { Image(systemName: symbol) }.buttonStyle(.borderless).help(title).accessibilityLabel(title).uiID(id)
    }

    // MARK: The messages

    private var messages: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                if model.chat.messages.isEmpty {
                    Text(model.isBoard ? "Ask for a chart, a table or a change of this board." : "Ask about your data, or for a query. It can look at tables and run queries that only read; it asks before it changes anything.")
                        .font(.callout).foregroundStyle(style.secondary).fixedSize(horizontal: false, vertical: true).padding(.top, 8)
                }
                ForEach(model.chat.messages) { ChatMessageView(model: model, message: $0, style: style) }
                if model.isRunning, model.chat.messages.last?.calls.contains(where: { $0.state == .waiting }) != true {
                    HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Working...").font(.callout).foregroundStyle(style.secondary) }.uiID("chat.working")
                }
                if let problem = model.problem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(.red)
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true).uiID("chat.problem", text: problem)
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .defaultScrollAnchor(model.chat.messages.isEmpty ? .top : .bottom)
    }

    // MARK: Where one writes

    private var box: some View {
        VStack(alignment: .leading, spacing: 7) {
            if model.needsServer {
                Label("\(model.provider?.name ?? "It") cannot reach your databases: turn on the MCP server in Settings > MCP.", systemImage: "info.circle")
                    .font(.caption).foregroundStyle(style.secondary).fixedSize(horizontal: false, vertical: true).uiID("chat.needsServer")
            }
            ScrollView(.horizontal) {
                HStack(spacing: 5) {
                    Button { model.picksContext = true } label: {
                        if model.reading.isEmpty { Text("@ Add context") } else { ProgressView().controlSize(.mini) }
                    }
                    .buttonStyle(.borderless).font(.caption).help("Send the definition of tables with the question").uiID("chat.context")
                    .popover(isPresented: $model.picksContext, arrowEdge: .top) { ChatContextPicker(model: model).onDisappear { model.endPicking() } }
                    ForEach(model.context) { table in
                        HStack(spacing: 4) {
                            Image(systemName: "tablecells")
                            Text(table.name).lineLimit(1)
                            Button { model.context.removeAll { $0.id == table.id } } label: { Image(systemName: "xmark") }
                                .buttonStyle(.borderless).help("Remove").accessibilityLabel("Remove \(table.name)").uiID("chat.context.remove.\(table.name)")
                        }
                        .font(.caption).padding(.horizontal, 7).padding(.vertical, 3)
                        .background(style.accent.color.opacity(0.18), in: Capsule())
                        .uiID("chat.context.\(table.name)")
                    }
                }
            }
            .scrollIndicators(.never)
            TextField("", text: $model.draft, prompt: Text("Ask anything..."), axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...8)
                .focused($isTyping)
                .onKeyPress(keys: [.return]) { press in
                    let editor = NSApp.keyWindow?.firstResponder as? NSTextView
                    // Return takes a word of an input method first.
                    if editor?.hasMarkedText() == true { return .ignored }
                    if press.modifiers.contains(.shift) { editor?.insertNewlineIgnoringFieldEditor(nil) } else { model.send() }
                    return .handled
                }
                .onChange(of: model.draft) { old, _ in model.draftChanged(from: old) }
                .uiID("chat.input", text: model.draft)
            HStack(spacing: 8) {
                Menu(model.provider?.name ?? "") {
                    ForEach(model.settings.ready) { provider in
                        Toggle(provider.name, isOn: Binding(get: { model.provider?.id == provider.id }, set: { _ in model.providerID = provider.id }))
                    }
                    Divider()
                    Button("AI Agent Settings...") { ChatSettings.openPane() }
                }
                .menuStyle(.borderlessButton).font(.caption).lineLimit(1).help("Who answers").uiID("chat.provider", text: model.provider?.name ?? "")
                if let provider = model.provider, provider.kind != .agent {
                    Menu(provider.model.isEmpty ? provider.kind.isProgram ? "Default" : "Model" : provider.model) { ModelChoices(settings: model.settings, id: provider.id) }
                        .menuStyle(.borderlessButton).font(.caption).lineLimit(1).help("Model: \(provider.model.isEmpty ? "the default" : provider.model)").uiID("chat.model", text: provider.model)
                }
                Spacer(minLength: 0)
                if model.isRunning {
                    icon("Stop", "stop.circle.fill", "chat.stop") { model.stop() }.font(.title2)
                } else {
                    icon("Send (Return)", "arrow.up.circle.fill", "chat.send") { model.send() }.font(.title2).foregroundStyle(model.canSend ? style.accent.color : style.secondary).disabled(!model.canSend)
                }
            }
            .disabled(model.workspace == nil)
        }
        .padding(10)
        .background(style.foreground.color.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(isTyping ? style.accent.color : style.foreground.color.opacity(0.15)))
        .padding(10)
    }
}

/// The models to choose from, for a menu.
struct ModelChoices: View {
    let settings: ChatSettings
    let id: String

    var body: some View {
        if let provider = settings[id] {
            // Programs know their own names for the newest models.
            let names = provider.kind == .claude ? ["", "opus", "sonnet", "haiku"] : provider.kind == .codex ? [""] : settings.models[id] ?? []
            let all = provider.model.isEmpty || names.contains(provider.model) ? names : [provider.model] + names
            ForEach(all, id: \.self) { name in
                Toggle(name.isEmpty ? "Default" : name, isOn: Binding(get: { settings[id]?.model == name }, set: { _ in settings[id]?.model = name }))
            }
            if let problem = settings.problems[id] { Text(problem) }
            if !provider.kind.isProgram {
                Divider()
                Button(settings.loading.contains(id) ? "Loading..." : "Load the List Again") { Task { await settings.loadModels(id, again: true) } }
            }
        }
    }
}

private struct ChatMessageView: View {
    let model: ChatModel
    let message: ChatMessage
    let style: AppStyle

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if message.role == .user {
                VStack(alignment: .leading, spacing: 5) {
                    if !message.context.isEmpty {
                        Label(message.context.map(\.name).joined(separator: ", "), systemImage: "tablecells").font(.caption).foregroundStyle(style.secondary)
                            .help(message.context.map(\.definition).joined(separator: "\n\n"))
                    }
                    Text(message.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 10).padding(.vertical, 7)
                .background(style.accent.color.opacity(0.18), in: RoundedRectangle(cornerRadius: 10))
            } else {
                // A program does its steps first and tells about them afterwards.
                ForEach(message.calls.filter(\.isOutside)) { ChatCallView(model: model, call: $0, style: style) }
                ForEach(Array(ChatBlock.blocks(message.text).enumerated()), id: \.offset) { _, block in blockView(block) }
                ForEach(message.calls.filter { !$0.isOutside }) { ChatCallView(model: model, call: $0, style: style) }
                if let problem = message.problem { Label(problem, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
            }
            if message.role == .user || !message.text.isEmpty, !model.isRunning || message.id != model.chat.messages.last?.id { buttons }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .uiID("chat.\(message.role.rawValue)", text: message.text)
    }

    private var buttons: some View {
        HStack(spacing: 9) {
            if !message.text.isEmpty { small("Copy", "doc.on.doc", "chat.copy") { ChatModel.copy(message.text) } }
            if message.role == .user { small("Send Again", "arrow.clockwise", "chat.resend") { model.resend(message) }.disabled(model.isRunning) }
            small("Delete", "trash", "chat.delete") { model.deletingMessage = message }.disabled(model.isRunning)
            Text(message.time, format: .relative(presentation: .named)).help(message.time.formatted(date: .complete, time: .standard))
        }
        .font(.caption2).foregroundStyle(style.secondary)
    }

    private func small(_ title: String, _ symbol: String, _ id: String, _ act: @escaping () -> Void) -> some View {
        Button(action: act) { Image(systemName: symbol) }.buttonStyle(.borderless).help(title).accessibilityLabel(title).uiID(id)
    }

    @ViewBuilder private func blockView(_ block: ChatBlock) -> some View {
        switch block {
        case .text(let text): Text(ChatBlock.styled(text)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        case .heading(let text): Text(ChatBlock.styled(text)).font(.headline).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        case .bullet(let text, let mark, let level):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(mark).foregroundStyle(style.secondary)
                Text(ChatBlock.styled(text)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, CGFloat(min(level, 5)) * 14)
        case .code(let text, let language):
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    Text(language.isEmpty ? "query" : language).foregroundStyle(style.secondary)
                    Spacer()
                    small("Copy", "doc.on.doc", "chat.code.copy") { ChatModel.copy(text) }
                    if ChatModel.isQuery(language) { small("Add to the SQL editor and run", "play.fill", "chat.code.run") { model.runInEditor(text) } }
                }
                .font(.caption).padding(.horizontal, 9).padding(.vertical, 5)
                Divider()
                ScrollView(.horizontal) { Text(text).font(.system(.callout, design: .monospaced)).textSelection(.enabled).padding(9) }
            }
            .background(style.foreground.color.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
            .uiID("chat.code", text: text)
        case .table(let rows):
            ScrollView(.horizontal) {
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 5) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                        GridRow { ForEach(Array(row.enumerated()), id: \.offset) { _, cell in Text(ChatBlock.styled(cell)).fontWeight(index == 0 ? .semibold : .regular).textSelection(.enabled) } }
                        if index == 0 { Divider() }
                    }
                }
                .font(.callout).padding(9)
            }
            .background(style.foreground.color.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
        }
    }
}

/// Something the model did, or wants to do.
private struct ChatCallView: View {
    @Bindable var model: ChatModel
    let call: ChatCall
    let style: AppStyle
    /// Short, for the narrow sidebar.
    private static let names = ["execute_read_query": "Read", "execute_query": "Run", "describe_table": "Describe"]

    private var state: (String, String, Color) {
        switch call.state {
        case .waiting: ("Waits for you", "hand.raised.fill", .orange)
        case .running: ("Running", "circle.dotted", style.secondary)
        case .done: ("Done", "checkmark.circle", .green)
        case .failed: ("Failed", "xmark.circle", .red)
        case .declined: ("Not allowed", "nosign", .orange)
        }
    }

    var body: some View {
        let isOpen = model.openCalls.contains(call.id), title = Self.names[call.name] ?? AgentTools.named(call.name)?.title ?? call.name, about = call.query.isEmpty ? call.table : SQLScanner.oneLine(call.query)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Button { if isOpen { model.openCalls.remove(call.id) } else { model.openCalls.insert(call.id) } } label: {
                    HStack(spacing: 6) {
                        Image(systemName: state.1).foregroundStyle(state.2)
                        Text(title).lineLimit(1)
                        if !about.isEmpty { Text(about).font(.system(.caption, design: .monospaced)).foregroundStyle(style.secondary).lineLimit(1) }
                        Spacer(minLength: 0)
                        Image(systemName: isOpen ? "chevron.down" : "chevron.right").font(.caption2).foregroundStyle(style.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).help(state.0).uiID("chat.call.\(call.name)", text: state.0)
            }
            if call.state == .waiting {
                Button("Approve SQL...") { model.reviewing = call.id }.uiID("chat.approve")
                    .popover(isPresented: Binding(get: { model.reviewing == call.id }, set: { if !$0, model.reviewing == call.id { model.reviewing = nil } }), arrowEdge: .leading) { review }
            }
            if isOpen {
                part(call.query.isEmpty ? call.input : call.query)
                if !call.output.isEmpty { part(String(call.output.prefix(5000)) + (call.output.count > 5000 ? "\n…" : "")) }
            }
        }
        .font(.callout)
        .padding(8)
        .background(style.foreground.color.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
    }

    private func part(_ text: String) -> some View {
        ScrollView { Text(text).font(.system(.caption, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
            .frame(maxHeight: 160).fixedSize(horizontal: false, vertical: true)
    }

    private var review: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Review SQL before execution").font(.headline)
            Text("The Assistant wants to run this on \(model.workspace?.connection.title ?? "").").font(.callout).foregroundStyle(.secondary)
            ScrollView { Text(call.query).font(.system(.callout, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(8).uiID("chat.review.sql", text: call.query) }
                .frame(minHeight: 80, maxHeight: 260)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
            HStack {
                Spacer()
                Button("Cancel") { model.answerApproval(call.id, allow: false) }.uiID("chat.review.cancel")
                Button("Approve") { model.answerApproval(call.id, allow: true) }.buttonStyle(.borderedProminent).uiID("chat.review.approve")
            }
        }
        .padding(16)
        .frame(width: 440)
    }
}

private struct ChatContextPicker: View {
    @Bindable var model: ChatModel
    @FocusState private var isSearching: Bool

    var body: some View {
        let offers = model.offers
        VStack(spacing: 8) {
            TextField("Search for a table...", text: $model.contextSearch).textFieldStyle(.roundedBorder).focused($isSearching)
                .onSubmit { if let first = offers.first { Task { await model.toggle(first) } } }.uiID("chat.pick.search")
            if offers.isEmpty { Text("No table found").foregroundStyle(.secondary).frame(maxHeight: .infinity) } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(offers) { item in
                            Button { Task { await model.toggle(item) } } label: {
                                HStack {
                                    Image(systemName: item.kind == .view ? "eye" : "tablecells").frame(width: 18)
                                    Text(item.name).lineLimit(1)
                                    Spacer()
                                    if model.isAdded(item) { Image(systemName: "checkmark") }
                                }
                                .padding(.vertical, 4).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).uiID("chat.pick.\(item.name)", text: model.isAdded(item) ? "added" : "")
                        }
                    }
                }
            }
            HStack { Spacer(); Button("Done") { model.picksContext = false }.uiID("chat.pick.done") }
        }
        .padding(12)
        .frame(width: 280, height: 320)
        .onAppear { isSearching = true }
    }
}

private struct ChatHistory: View {
    @Bindable var model: ChatModel

    var body: some View {
        let found = model.foundHistory
        VStack(spacing: 8) {
            TextField("Search in the chats...", text: $model.historySearch).textFieldStyle(.roundedBorder).uiID("chat.history.search")
            if found.isEmpty {
                Text(model.history.isEmpty ? "No chats yet" : "No chat has this text").foregroundStyle(.secondary).frame(maxHeight: .infinity).uiID("chat.history.empty")
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(found) { chat in
                            HStack {
                                Button { model.open(chat) } label: {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(chat.name).lineLimit(1).fontWeight(chat.id == model.chat.id ? .semibold : .regular)
                                        Text(chat.updated, format: .relative(presentation: .named)).font(.caption).foregroundStyle(.secondary).help(chat.updated.formatted(date: .complete, time: .standard))
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                                }
                                .buttonStyle(.plain).uiID("chat.history.\(chat.name)")
                                Button { model.showsHistory = false; model.deletingChat = chat } label: { Image(systemName: "trash") }
                                    .buttonStyle(.borderless).help("Delete").accessibilityLabel("Delete \(chat.name)").uiID("chat.history.delete.\(chat.name)")
                            }
                            .padding(.vertical, 5)
                        }
                    }
                }
            }
        }
        .padding(12)
        .frame(width: 320, height: 340)
    }
}
