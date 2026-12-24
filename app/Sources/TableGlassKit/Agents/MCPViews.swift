import AppKit
import SwiftUI

/// What the MCP pane shows besides the server itself.
@MainActor
@Observable
final class MCPPaneModel {
    let center: MCPCenter
    @ObservationIgnored var setup = ClientSetup()
    @ObservationIgnored var showActivity: () -> Void = {}

    var portText: String
    var portProblem: String?
    var form: TokenFormModel?
    /// The new token, shown once.
    var secret: (name: String, text: String)?
    var selected: UUID?
    var viewing: AccessToken?
    var deleting: AccessToken?
    var revoking: AccessToken?
    var states: [ClientSetup.Client: ClientSetup.State] = [:]
    var working: ClientSetup.Client?
    var note: String?
    var problem: String?
    var showsOthers = false
    var other = ClientSetup.Other.cursor
    var copied = false

    init(center: MCPCenter) {
        self.center = center
        portText = String(center.port)
        #if DEBUG
        if let home = UserDefaults.standard.string(forKey: "mcp.home") { setup.home = URL(fileURLWithPath: home) }
        #endif
        readStates()
    }

    func readStates() { for client in ClientSetup.Client.allCases { states[client] = setup.state(client) } }

    func keepPort() {
        guard let port = Int(portText.trimmingCharacters(in: .whitespaces)), MCPCenter.ports.contains(port) else {
            portProblem = "Use a port from \(MCPCenter.ports.lowerBound) to \(MCPCenter.ports.upperBound)."
            return
        }
        portProblem = nil
        portText = String(port)
        center.port = port
    }

    func toggle(_ client: ClientSetup.Client) async {
        guard working == nil else { return }
        working = client
        defer { working = nil; readStates() }
        note = nil
        problem = nil
        do {
            if states[client] == .added {
                try await setup.remove(client)
                note = "Removed from \(client.rawValue)."
            } else {
                try await setup.add(client)
                note = "Added to \(client.rawValue). Start it again to use the connections of TableGlass there."
            }
        } catch { problem = error.localizedDescription }
    }

    func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copied = true
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            copied = false
        }
    }

    func exportCertificate() async {
        #if DEBUG
        let chosen = DebugDriver.panelURL()
        #else
        let chosen: URL? = nil
        #endif
        var url = chosen
        if url == nil {
            let panel = NSSavePanel()
            panel.nameFieldStringValue = ServerCertificate.fileName
            url = await panel.begin() == .OK ? panel.url : nil
        }
        guard let url else { return }
        do {
            try Data(contentsOf: center.certificateFile).write(to: url, options: .atomic)
            note = "The certificate is in \(url.lastPathComponent). Trust it on the other computer."
        } catch { problem = "The certificate could not be saved: \(error.localizedDescription)" }
    }

    static func facts(_ token: AccessToken) -> String {
        ["\(token.prefix)…", token.permission.rawValue, "Created \(token.created.formatted(date: .abbreviated, time: .shortened))",
         token.lastUsed.map { "Last used \($0.formatted(date: .abbreviated, time: .shortened))" } ?? "Never used"].joined(separator: "\n")
    }
}

/// A new access token.
@MainActor
@Observable
final class TokenFormModel: Identifiable {
    nonisolated let id = UUID()
    let connections: [SavedConnection]
    let groups: [(id: UUID, name: String)]
    var name = "" { didSet { problem = nil } }
    var permission = AccessToken.Permission.readOnly { didSet { problem = nil } }
    var isLimited = false { didSet { problem = nil } }
    var chosen: Set<UUID> = [] { didSet { problem = nil } }
    var readOnly: Set<UUID> = []
    var problem: String?

    init(_ desk: AgentDesk) {
        connections = desk.environment.connections()
        var seen = Set<UUID>(), groups: [(id: UUID, name: String)] = []
        for connection in connections {
            var path: [String] = []
            for group in desk.environment.groups(connection.id) {
                path.append(group.name)
                if seen.insert(group.id).inserted { groups.append((group.id, path.joined(separator: " / "))) }
            }
        }
        self.groups = groups
    }

    func token() -> AccessToken? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { problem = "Give the token a name, such as the program that will use it."; return nil }
        guard permission == .full || !isLimited || !chosen.isEmpty else { problem = "Choose at least one connection."; return nil }
        var token = AccessToken(name: name)
        token.permission = permission
        token.limits = isLimited && permission != .full ? chosen : nil
        token.readOnly = permission == .custom ? readOnly : []
        return token
    }
}

struct MCPPane: View {
    @Bindable var model: MCPPaneModel
    @Bindable var center: MCPCenter

    init(model: MCPPaneModel) {
        self.model = model
        center = model.center
    }

    private var status: (text: String, color: Color) {
        switch center.state {
        case .off: ("MCP Server is off", .secondary)
        case .starting: ("MCP Server is starting...", .secondary)
        case .running(let port): ("MCP Server is Running on port: \(String(port))\(port == center.port ? "" : " (\(String(center.port)) is taken)") · \(center.clients.count) client\(center.clients.count == 1 ? "" : "s")", .green)
        case .failed(let reason): (reason, .red)
        }
    }

    var body: some View {
        // Read here, so that a change is seen.
        let form = model.form, secret = model.secret, deleting = model.deleting, revoking = model.revoking, viewing = model.viewing
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Toggle("Enable MCP Server", isOn: $center.isOn).uiID("mcp.on", text: center.isOn ? "on" : "off")
                    Spacer()
                    Button("Activity...") { model.showActivity() }.uiID("mcp.activity")
                }
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Circle().fill(status.color).frame(width: 8, height: 8)
                    Text(status.text).foregroundStyle(status.color == .red ? .red : .primary).fixedSize(horizontal: false, vertical: true)
                }
                .uiID("mcp.status", text: status.text)
                Text("Lets AI agents on this Mac use your connections: they list them, read tables and run queries, with an access token. Every request is in the activity log.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Text("Preferred Port")
                    TextField("", text: $model.portText).textFieldStyle(.roundedBorder).frame(width: 80).onSubmit { model.keepPort() }.uiID("mcp.port")
                    if model.portText != String(center.port) { Button("Apply") { model.keepPort() }.uiID("mcp.port.apply") }
                    if let problem = model.portProblem { Text(problem).font(.callout).foregroundStyle(.red).uiID("mcp.port.problem", text: problem) }
                }
                HStack {
                    Toggle("Allow remote access (TLS)", isOn: $center.allowsRemote).uiID("mcp.remote", text: center.allowsRemote ? "on" : "off")
                        .help("Other computers in your network can connect, with an access token. The connection is encrypted with a certificate of this Mac.")
                    Button("Export Certificate...") { Task { await model.exportCertificate() } }
                        .disabled(!center.allowsRemote || !(center.state.isRunning)).uiID("mcp.certificate")
                }
                Toggle("Approval needed for unsafe query", isOn: $center.asksBeforeChanges).uiID("mcp.approval", text: center.asksBeforeChanges ? "on" : "off")
                    .help("Asks you before an agent runs something that changes data or structure, also on connections in Silent Mode.")
                if !center.asksBeforeChanges {
                    Label("Agents can change data without a question on connections in Silent Mode.", systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(.orange).uiID("mcp.warning")
                }
                Toggle("Auto-generate Access Token for tableglass-mcp", isOn: $center.makesHelperToken).uiID("mcp.helperToken", text: center.makesHelperToken ? "on" : "off")
                    .help("tableglass-mcp is the program agents on this Mac start. With this it needs no token of its own.")
                Divider()
                setup
                Divider()
                tokens
                if let problem = center.problem { Text(problem).font(.callout).foregroundStyle(.red).uiID("mcp.fileProblem", text: problem) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.checkbox)
        .scrollBounceBehavior(.basedOnSize)
        .onAppear { model.readStates() }
        .sheet(isPresented: Binding(get: { form != nil }, set: { if !$0 { model.form = nil } })) {
            if let form { TokenForm(form: form, close: { model.form = nil }) { token in model.form = nil; model.secret = (token.name, center.add(token)) } }
        }
        .sheet(isPresented: Binding(get: { secret != nil && form == nil }, set: { if !$0 { model.secret = nil } })) {
            if let secret { NewToken(model: model, name: secret.name, secret: secret.text) }
        }
        .sheet(isPresented: $model.showsOthers) { OtherClients(model: model) }
        .sheet(isPresented: Binding(get: { viewing != nil }, set: { if !$0 { model.viewing = nil } })) {
            if let viewing { TokenDetails(token: viewing, desk: center.desk) { model.viewing = nil } }
        }
        .alert("Delete the access token \"\(deleting?.name ?? "")\"?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { model.deleting = nil } }), presenting: deleting) { token in
            Button("Delete", role: .destructive) { center.delete(token.id) }
            Button("Cancel", role: .cancel) {}
        } message: { Text(MCPPaneModel.facts($0) + "\n\nPrograms that use it are disconnected.") }
        .alert("Revoke the access token \"\(revoking?.name ?? "")\"?", isPresented: Binding(get: { revoking != nil }, set: { if !$0 { model.revoking = nil } }), presenting: revoking) { token in
            Button("Revoke", role: .destructive) { center.revoke(token.id) }
            Button("Cancel", role: .cancel) {}
        } message: { Text(MCPPaneModel.facts($0) + "\n\nPrograms that use it are disconnected. It cannot be used again.") }
    }

    private var setup: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Client Setup").font(.headline)
            HStack {
                ForEach(ClientSetup.Client.allCases, id: \.self) { client in
                    let state = model.states[client] ?? .absent
                    let title = switch state { case .absent: "Add to \(client.rawValue)"; case .added: "Remove from \(client.rawValue)"; case .stale: "Update in \(client.rawValue)" }
                    Button(title) { Task { await model.toggle(client) } }.disabled(model.working != nil).uiID("mcp.setup.\(client.rawValue)", text: title)
                }
                Button("Others...") { model.showsOthers = true }.uiID("mcp.setup.others")
                if model.working != nil { ProgressView().controlSize(.small) }
            }
            if let note = model.note { Text(note).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).uiID("mcp.note", text: note) }
            if let problem = model.problem { Text(problem).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true).uiID("mcp.problem", text: problem) }
        }
    }

    private var tokens: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Access Tokens").font(.headline)
                Spacer()
                Button { model.form = TokenFormModel(center.desk) } label: { Image(systemName: "plus") }.help("Add").uiID("mcp.token.add")
            }
            if center.tokens.isEmpty {
                Text("None. Programs of this Mac that use tableglass-mcp need none; others need one.").font(.callout).foregroundStyle(.secondary).uiID("mcp.token.empty")
            }
            ForEach(center.tokens) { token in
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(token.name).lineLimit(1)
                        TimelineView(.everyMinute) { _ in
                            Text("\(token.prefix)… · \(token.permission.rawValue) · \(token.revoked != nil ? "Revoked" : token.lastUsed.map { "used \($0.formatted(.relative(presentation: .numeric)))" } ?? "never used")")
                                .font(.caption).foregroundStyle(token.revoked != nil ? .red : .secondary).lineLimit(1)
                        }
                        .help(MCPPaneModel.facts(token))
                    }
                    Spacer()
                    if token.revoked == nil { Button("Revoke") { model.revoking = token }.uiID("mcp.token.revoke.\(token.name)") }
                    Button { model.deleting = token } label: { Image(systemName: "trash") }.help("Delete").uiID("mcp.token.delete.\(token.name)")
                }
                .padding(8)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { model.viewing = token }
                .uiID("mcp.token.row.\(token.name)", text: "\(token.permission.rawValue)|\(token.revoked == nil ? "active" : "revoked")")
            }
        }
    }
}

private extension MCPCenter.State { var isRunning: Bool { if case .running = self { true } else { false } } }

struct TokenForm: View {
    @Bindable var form: TokenFormModel
    let close: () -> Void
    let done: (AccessToken) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("New Access Token").font(.headline)
            HStack { Text("Token Name").frame(width: 120, alignment: .leading); TextField("Cursor on my laptop", text: $form.name).textFieldStyle(.roundedBorder).uiID("token.name") }
            HStack {
                Text("Permissions").frame(width: 120, alignment: .leading)
                Picker("", selection: $form.permission) { ForEach(AccessToken.Permission.allCases, id: \.self) { Text($0.rawValue).tag($0) } }.labelsHidden().fixedSize().uiID("token.permission", text: form.permission.rawValue)
            }
            Text(form.permission.about).font(.callout).foregroundStyle(.secondary).padding(.leading, 128)
            if form.permission != .full {
                HStack {
                    Text("Connection Access").frame(width: 120, alignment: .leading)
                    Picker("", selection: $form.isLimited) { Text("Allow All").tag(false); Text("Limited").tag(true) }.pickerStyle(.segmented).labelsHidden().fixedSize().uiID("token.access", text: form.isLimited ? "Limited" : "Allow All")
                }
                if form.isLimited || form.permission == .custom {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 6) {
                            if form.isLimited {
                                ForEach(form.groups, id: \.id) { group in
                                    Toggle(isOn: member(group.id, \.chosen)) { Label(group.name, systemImage: "folder") }.uiID("token.group.\(group.name)", text: form.chosen.contains(group.id) ? "on" : "off")
                                }
                            }
                            ForEach(form.connections) { connection in
                                HStack {
                                    if form.isLimited { Toggle(connection.title, isOn: member(connection.id, \.chosen)).uiID("token.connection.\(connection.title)", text: form.chosen.contains(connection.id) ? "on" : "off") } else { Text(connection.title) }
                                    Spacer()
                                    if form.permission == .custom {
                                        Picker("", selection: member(connection.id, \.readOnly)) { Text("Read & Write").tag(false); Text("Read Only").tag(true) }.labelsHidden().fixedSize().uiID("token.right.\(connection.title)", text: form.readOnly.contains(connection.id) ? "Read Only" : "Read & Write")
                                    }
                                }
                            }
                            if form.connections.isEmpty { Text("There are no saved connections.").foregroundStyle(.secondary) }
                        }
                        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(height: 170)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                }
            }
            if let problem = form.problem { Text(problem).font(.callout).foregroundStyle(.red).uiID("token.problem", text: problem) }
            HStack {
                Spacer()
                Button("Cancel", action: close).keyboardShortcut(.cancelAction).uiID("token.cancel")
                Button("Generate Token") { if let token = form.token() { done(token) } }.keyboardShortcut(.defaultAction).uiID("token.generate")
            }
        }
        .toggleStyle(.checkbox)
        .padding(18)
        .frame(width: 520)
    }

    private func member(_ id: UUID, _ set: ReferenceWritableKeyPath<TokenFormModel, Set<UUID>>) -> Binding<Bool> {
        Binding(get: { form[keyPath: set].contains(id) }, set: { if $0 { form[keyPath: set].insert(id) } else { form[keyPath: set].remove(id) } })
    }
}

private struct NewToken: View {
    let model: MCPPaneModel
    let name: String
    let secret: String

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Access token \"\(name)\"").font(.headline)
            Text("Copy it now. It is shown only this once; TableGlass keeps no copy of it.").font(.callout).foregroundStyle(.secondary)
            Text(secret).font(.system(.body, design: .monospaced)).textSelection(.enabled).padding(10).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8)).uiID("newToken.secret")
            HStack {
                Button(model.copied ? "Copied" : "Copy") { model.copy(secret) }.uiID("newToken.copy")
                Spacer()
                Button("Done") { model.secret = nil }.keyboardShortcut(.defaultAction).uiID("newToken.done")
            }
        }
        .padding(18)
        .frame(width: 480)
    }
}

private struct TokenDetails: View {
    let token: AccessToken
    let desk: AgentDesk
    let close: () -> Void

    var body: some View {
        let reached = desk.environment.connections().compactMap { connection -> String? in
            token.right(connection.id, groups: desk.environment.groups(connection.id).map(\.id)).map { "\(connection.title): \($0 == .write ? "read and write" : "read only")" }
        }
        let text = token.revoked.map { "Revoked \($0.formatted(date: .abbreviated, time: .shortened))" } ?? (reached.isEmpty ? "No connection." : reached.joined(separator: "\n"))
        VStack(alignment: .leading, spacing: 10) {
            Text(token.name).font(.headline)
            Text(MCPPaneModel.facts(token)).foregroundStyle(.secondary)
            ScrollView { Text(text).frame(maxWidth: .infinity, alignment: .leading).padding(8) }.frame(height: 160).background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8)).uiID("tokenDetails.text", text: text)
            HStack { Spacer(); Button("Close", action: close).keyboardShortcut(.defaultAction).uiID("tokenDetails.close") }
        }
        .padding(18)
        .frame(width: 420)
    }
}

private struct OtherClients: View {
    @Bindable var model: MCPPaneModel

    var body: some View {
        let text = model.other.text(program: model.setup.program, endpoint: model.center.endpoint)
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Set up").font(.headline)
                Picker("", selection: $model.other) { ForEach(ClientSetup.Other.allCases, id: \.self) { Text($0.rawValue).tag($0) } }.labelsHidden().fixedSize().uiID("others.client", text: model.other.rawValue)
            }
            Text("Put this into \(model.other.place).\(text.hasPrefix("{") ? " When the file has servers already, add the \"tableglass\" part to them." : "")").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Text(text).font(.system(.callout, design: .monospaced)).textSelection(.enabled).padding(10).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8)).uiID("others.text", text: text)
            HStack {
                Button(model.copied ? "Copied" : "Copy") { model.copy(text) }.uiID("others.copy")
                Spacer()
                Button("Close") { model.showsOthers = false }.keyboardShortcut(.defaultAction).uiID("others.close")
            }
        }
        .padding(18)
        .frame(width: 520)
    }
}

// MARK: Activity

@MainActor
@Observable
final class ActivityModel {
    enum Shown: String, CaseIterable { case activity = "Activity", clients = "Client" }
    enum Span: String, CaseIterable {
        case day = "Last 24 hours", week = "Last 7 days", month = "Last 30 days", all = "All time"
        var days: Double? { switch self { case .day: 1; case .week: 7; case .month: 30; case .all: nil } }
    }
    enum Clearing: String, CaseIterable { case month = "Older than 30 days", week = "Older than 7 days", all = "All" }

    let center: MCPCenter
    var shown = Shown.activity
    var search = ""
    var span = Span.all
    /// Empty: every token.
    var token = ""
    var selected: UUID?
    var chosen: Set<String> = []
    var clearing: Clearing?
    var problem: String?

    init(center: MCPCenter) { self.center = center }

    var entries: [AgentActivity] {
        let limit = span.days.map { Date().addingTimeInterval(-$0 * 86_400) }, words = search.trimmingCharacters(in: .whitespaces)
        return center.activity.filter { entry in
            (limit.map { entry.time >= $0 } ?? true) && (token.isEmpty || entry.token == token)
                && (words.isEmpty || [entry.action, entry.query, entry.connection, entry.client, entry.token, entry.address, entry.detail, entry.category].contains { $0.localizedCaseInsensitiveContains(words) })
        }
    }

    var tokenNames: [String] { Set(center.activity.map(\.token)).filter { !$0.isEmpty }.sorted() }

    func limit(_ clearing: Clearing) -> Date? {
        switch clearing { case .all: nil; case .week: Date().addingTimeInterval(-7 * 86_400); case .month: Date().addingTimeInterval(-30 * 86_400) }
    }

    func countToClear(_ clearing: Clearing) -> Int { limit(clearing).map { limit in center.activity.count { $0.time < limit } } ?? center.activity.count }

    static func csv(_ entries: [AgentActivity]) -> String {
        func cell(_ text: String) -> String {
            // A cell that starts like a formula is not run by a spreadsheet.
            let safe = text.first.map { "=+-@\t\r".contains($0) } == true ? "'" + text : text
            return safe.contains { ",\"\n\r".contains($0) } ? "\"" + safe.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : safe
        }
        let lines = entries.map { [$0.time.ISO8601Format(), $0.status.rawValue, $0.category, $0.token, $0.client, $0.address, $0.connection, $0.action, $0.query, String(format: "%.1f", $0.elapsedMs), $0.detail].map(cell).joined(separator: ",") }
        return (["time,status,category,token,client,address,connection,action,query,elapsed_ms,detail"] + lines).joined(separator: "\n") + "\n"
    }

    /// The lines that are shown now.
    func export() async {
        guard let url = await MetricsBoardModel.fileToWrite("tableglass-activity.csv") else { return }
        do { try Self.csv(entries).write(to: url, atomically: true, encoding: .utf8) } catch { problem = "The log could not be exported: \(error.localizedDescription)" }
    }
}

struct ActivityView: View {
    @Bindable var model: ActivityModel

    var body: some View {
        let clearing = model.clearing, problem = model.problem, entries = model.entries
        VStack(spacing: 0) {
            HStack {
                Picker("", selection: $model.shown) { ForEach(ActivityModel.Shown.allCases, id: \.self) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented).labelsHidden().fixedSize().uiID("activity.shown", text: model.shown.rawValue)
                if model.shown == .activity {
                    TextField("Search", text: $model.search).textFieldStyle(.roundedBorder).frame(minWidth: 120).uiID("activity.search")
                    Picker("", selection: $model.span) { ForEach(ActivityModel.Span.allCases, id: \.self) { Text($0.rawValue).tag($0) } }.labelsHidden().fixedSize().uiID("activity.span", text: model.span.rawValue)
                    Picker("", selection: $model.token) { Text("All tokens").tag(""); ForEach(model.tokenNames, id: \.self) { Text($0).tag($0) } }.labelsHidden().fixedSize().uiID("activity.token", text: model.token)
                    Button { Task { await model.export() } } label: { Image(systemName: "square.and.arrow.up") }.help("Export CSV").disabled(entries.isEmpty).uiID("activity.export")
                    Menu { ForEach(ActivityModel.Clearing.allCases, id: \.self) { choice in Button(choice.rawValue) { model.clearing = choice } } } label: { Image(systemName: "trash") }
                        .menuIndicator(.hidden).fixedSize().help("Clear Activity").disabled(model.center.activity.isEmpty).uiID("activity.clear")
                } else {
                    Spacer()
                    Button("Disconnect") { model.center.disconnect(model.chosen); model.chosen = [] }.disabled(model.chosen.isEmpty).uiID("activity.disconnect")
                }
            }
            .padding(10)
            Divider()
            if model.shown == .activity { log(entries) } else { clients }
        }
        .alert("Clear the activity log?", isPresented: Binding(get: { clearing != nil }, set: { if !$0 { model.clearing = nil } }), presenting: clearing) { choice in
            Button("Clear", role: .destructive) { model.center.clearActivity(olderThan: model.limit(choice)) }
            Button("Cancel", role: .cancel) {}
        } message: { choice in
            let count = model.countToClear(choice)
            Text("\(choice.rawValue): \(count.formatted()) \(count == 1 ? "entry" : "entries"). They cannot be brought back.")
        }
        .alert("Activity", isPresented: Binding(get: { problem != nil }, set: { if !$0 { model.problem = nil } })) { Button("OK") {} } message: { Text(problem ?? "") }
    }

    private func log(_ entries: [AgentActivity]) -> some View {
        VSplitView {
            Table(entries, selection: $model.selected) {
                TableColumn("Status") { entry in
                    Label(entry.status.rawValue, systemImage: entry.status == .ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill").foregroundStyle(entry.status == .ok ? Color.green : .orange)
                }.width(min: 70, ideal: 80)
                TableColumn("Time") { entry in TimelineView(.everyMinute) { _ in Text(entry.time, format: .relative(presentation: .numeric)) }.help(entry.time.formatted(date: .abbreviated, time: .standard)) }.width(min: 80, ideal: 105)
                TableColumn("Category") { Text($0.category) }.width(min: 60, ideal: 90)
                TableColumn("Token") { Text($0.token) }.width(min: 60, ideal: 100)
                TableColumn("Client") { entry in Text(entry.client.isEmpty ? entry.address : "\(entry.client) (\(entry.address))").lineLimit(1).help(entry.address) }.width(min: 80, ideal: 140)
                TableColumn("Connection") { Text($0.connection).lineLimit(1) }.width(min: 80, ideal: 140)
                TableColumn("Action") { Text($0.action) }.width(min: 80, ideal: 130)
                TableColumn("Query") { entry in Text(SQLScanner.oneLine(entry.query.isEmpty ? entry.detail : entry.query)).lineLimit(1).font(.system(.callout, design: .monospaced)) }.width(min: 120, ideal: 260)
            }
            .overlay { if entries.isEmpty { Text(model.center.activity.isEmpty ? "No request yet" : "Nothing matches").foregroundStyle(.secondary) } }
            .uiID("activity.table", text: entries.prefix(50).map { [$0.status.rawValue, $0.token, $0.client, $0.connection, $0.action, $0.query, $0.detail].joined(separator: "|") }.joined(separator: "\n"))
            .frame(minHeight: 160)
            if let entry = entries.first(where: { $0.id == model.selected }) {
                let text = "\(entry.action) · \(entry.status.rawValue) · \(entry.time.formatted(date: .abbreviated, time: .standard)) · \(NetworkStats.text(entry.elapsedMs))" + (entry.detail.isEmpty ? "" : "\n\(entry.detail)") + (entry.query.isEmpty ? "" : "\n\n\(entry.query)")
                ScrollView { Text(text).font(.system(.callout, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(10) }
                    .frame(minHeight: 80, idealHeight: 130).uiID("activity.details", text: text)
            }
        }
    }

    private var clients: some View {
        Table(model.center.clients, selection: $model.chosen) {
            TableColumn("Client") { Text($0.version.isEmpty ? $0.name : "\($0.name) \($0.version)") }
            TableColumn("Token") { Text($0.tokenName) }
            TableColumn("Address") { Text($0.address) }
            TableColumn("Connected") { client in TimelineView(.everyMinute) { _ in Text(client.connected, format: .relative(presentation: .numeric)) }.help(client.connected.formatted(date: .abbreviated, time: .standard)) }
            TableColumn("Last Active") { client in TimelineView(.everyMinute) { _ in Text(client.lastActive, format: .relative(presentation: .numeric)) }.help(client.lastActive.formatted(date: .abbreviated, time: .standard)) }
        }
        .overlay { if model.center.clients.isEmpty { Text("No client is connected").foregroundStyle(.secondary) } }
        .uiID("activity.clients", text: model.center.clients.map { "\($0.name)|\($0.version)|\($0.tokenName)" }.joined(separator: "\n"))
    }
}

final class ActivityWindowController: NSWindowController {
    let model: ActivityModel
    init(center: MCPCenter) {
        model = ActivityModel(center: center)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 520), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Integrations Activity"
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 720, height: 320)
        super.init(window: window)
        let host = NSHostingController(rootView: ActivityView(model: model))
        host.sizingOptions = []
        window.contentViewController = host
        window.setContentSize(NSSize(width: 1180, height: 520))
        window.center()
        #if DEBUG
        if DebugDriver.keepsWindowsHidden { window.level = DebugDriver.hiddenLevel }
        #endif
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("ActivityWindowController is created in code") }
}
