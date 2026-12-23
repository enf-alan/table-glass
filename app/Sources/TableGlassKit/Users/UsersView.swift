import SwiftUI

extension WorkspaceModel {
    private var userManager: (UserManaging, UserDialect)? {
        guard let manager = backend as? UserManaging, let dialect = manager.userDialect else { return nil }
        return (manager, dialect)
    }

    /// Whether this connection has users to manage.
    public var managesUsers: Bool { userManager != nil }

    /// "Tools > User Management".
    public func openUserManagement() {
        guard let (manager, dialect) = userManager else { return }
        let users = UsersModel(dialect: dialect, manager: manager)
        users.confirm = { [weak self] statements in
            guard let self else { return false }
            guard SafeGate.asks(self.connection.safeMode, for: statements) else { return true }
            // One sheet at a time: the window steps aside for the question.
            self.showsUsers = false
            let goOn = await self.confirmSending(statements)
            self.showsUsers = true
            return goOn
        }
        users.log = { [weak self] text in self?.log(text) }
        self.users = users
        showsUsers = true
    }
}

/// The sheet "User Management".
struct UsersView: View {
    @Bindable var model: UsersModel
    let connectionName: String
    let close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("User Management")
                    .font(.headline)
                    .uiID("users.title", text: "User Management")
                Text(connectionName)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if model.isLoading || model.isApplying { ProgressView().controlSize(.small) }
                Spacer()
                iconButton("arrow.clockwise", "Reload", id: "users.reload") { Task { await model.reload() } }
                    .disabled(model.isLoading || model.isApplying)
            }
            .padding(.horizontal, 16)
            .frame(height: 46)
            Divider()
            HStack(spacing: 0) {
                list.frame(width: 240)
                Divider()
                detail.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            footer
        }
        .frame(width: 940, height: 580)
        .task { if !model.hasLoaded { await model.load() } }
    }

    private func iconButton(_ symbol: String, _ label: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help(label)
        .accessibilityLabel(label)
        .uiID(id)
    }

    // MARK: The list on the left

    private var list: some View {
        VStack(spacing: 0) {
            TextField("Search for \(model.noun)s...", text: $model.search)
                .textFieldStyle(.roundedBorder)
                .padding(10)
                .uiID("users.search")
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(model.visibleUsers) { user in
                        let state = user.isNew ? "new" : model.isChanged(user) ? "changed" : ""
                        Button { model.pick(user.id) } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "person")
                                    .foregroundStyle(.secondary)
                                Text(user.title.isEmpty ? "(no name)" : user.title)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer(minLength: 4)
                                if !state.isEmpty {
                                    Text(state)
                                        .font(.caption)
                                        .foregroundStyle(.orange)
                                }
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(model.selection == user.id ? Color.accentColor.opacity(0.22) : .clear, in: RoundedRectangle(cornerRadius: 6))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .uiID("users.row.\(user.title)", text: "\(model.selection == user.id ? "picked" : "open") \(state)")
                        .contextMenu {
                            Button("New") { model.add() }
                            Button("Delete", role: .destructive) { model.delete(user.id) }
                        }
                    }
                    if model.visibleUsers.isEmpty, model.hasLoaded {
                        let text = model.users.isEmpty ? "No \(model.noun)s" : "No \(model.noun) matches"
                        Text(text)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .padding(10)
                            .uiID("users.empty", text: text)
                    }
                }
                .padding(.horizontal, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .contextMenu { Button("New") { model.add() } }
            .uiID("users.names", text: model.visibleUsers.map(\.title).joined(separator: ","))
            Divider()
            HStack(spacing: 4) {
                iconButton("plus", "Add", id: "users.add") { model.add() }
                iconButton("trash", "Delete", id: "users.delete") { model.delete() }
                    .disabled(model.selected == nil)
                Spacer()
                let count = model.users.count
                Text(count == 1 ? "1 \(model.noun)" : "\(count) \(model.noun)s")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .uiID("users.count", text: "\(count)")
            }
            .padding(.horizontal, 10)
            .frame(height: 34)
        }
    }

    // MARK: The picked user

    @ViewBuilder private var detail: some View {
        if let user = model.selected {
            VStack(spacing: 0) {
                HStack(spacing: 4) {
                    ForEach(model.tabs, id: \.self) { tab in
                        Button { model.tab = tab } label: {
                            Text(model.title(of: tab))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 5)
                                .background(model.tab == tab ? Color.accentColor.opacity(0.25) : Color.primary.opacity(0.05), in: Capsule())
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .uiID("users.tab.\(model.title(of: tab))", text: model.tab == tab ? "picked" : "")
                    }
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                Divider()
                Group {
                    switch model.tab {
                    case .general: general(user)
                    case .global: global(user)
                    case .scoped: scoped(user)
                    case .resource: resource
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        } else {
            let text = model.hasLoaded && model.users.isEmpty && model.problem != nil
                ? "The \(model.noun)s could not be read"
                : "Select a \(model.noun) on the left, or add one with +"
            Text(text)
                .foregroundStyle(.secondary)
                .uiID("users.hint", text: text)
        }
    }

    private func field(_ label: String, @ViewBuilder _ content: () -> some View) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label)
                .frame(width: 120, alignment: .trailing)
                .foregroundStyle(.secondary)
            content()
        }
    }

    private func general(_ user: ServerUser) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            field("Username") {
                TextField("", text: Binding(get: { user.name }, set: { model.setName($0) }))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 280)
                    .uiID("users.name", text: user.name)
            }
            if model.dialect.isMySQL {
                field("Domain") {
                    TextField("% for any host", text: Binding(get: { user.host }, set: { model.setHost($0) }))
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 280)
                        .help("The host the user connects from. % means any host.")
                        .uiID("users.host", text: user.host)
                }
            }
            field("Password") {
                SecureField(user.isNew ? "No password" : "Unchanged", text: Binding(get: { model.password(of: user.id) }, set: { model.setPassword($0) }))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 280)
                    .uiID("users.password", text: model.password(of: user.id).isEmpty ? "empty" : "set")
            }
            Text(user.isNew
                ? "This \(model.noun) is created when you press Apply."
                : "Leave the password empty to keep the one it has.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(.leading, 132)
        }
        .padding(20)
    }

    private func global(_ user: ServerUser) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if model.dialect.isMySQL {
                    HStack {
                        Button("Check all") { model.setAllGlobal(true) }.uiID("users.checkAll")
                        Button("Uncheck all") { model.setAllGlobal(false) }.uiID("users.uncheckAll")
                    }
                }
                ForEach(UserSQL.globalGroups(model.dialect)) { group in
                    VStack(alignment: .leading, spacing: 6) {
                        if model.dialect.isMySQL {
                            Text(group.title)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: model.dialect.isMySQL ? 3 : 1), alignment: .leading, spacing: 6) {
                            ForEach(group.privileges) { privilege in
                                let isOn = user.global.contains(privilege.sql)
                                Toggle(privilege.label, isOn: Binding(get: { isOn }, set: { model.setGlobal(privilege.sql, $0) }))
                                    .toggleStyle(.checkbox)
                                    .uiID("users.global.\(privilege.sql)", text: isOn ? "on" : "off")
                            }
                        }
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .uiID("users.globals", text: UserSQL.globalGroups(model.dialect).flatMap(\.privileges).map(\.sql).filter(user.global.contains).joined(separator: ","))
    }

    private func scoped(_ user: ServerUser) -> some View {
        HStack(alignment: .top, spacing: 12) {
            column(model.dialect.isMySQL ? "Databases" : "Tables") {
                TextField("Search for \(model.scopeNoun)...", text: $model.scopeSearch)
                    .textFieldStyle(.roundedBorder)
                    .uiID("users.scopeSearch")
                box {
                    ForEach(model.visibleScopes, id: \.self) { scope in
                        let count = model.grantCount(on: scope)
                        Button { model.pickScope(scope) } label: {
                            HStack {
                                Text(scope).lineLimit(1).truncationMode(.middle)
                                Spacer(minLength: 4)
                                if count > 0 {
                                    Text("\(count)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(model.scope == scope ? Color.accentColor.opacity(0.22) : .clear, in: RoundedRectangle(cornerRadius: 6))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .uiID("users.scope.\(scope)", text: "\(model.scope == scope ? "picked" : "open") \(count)")
                    }
                    if model.visibleScopes.isEmpty {
                        Text(model.scopes.isEmpty ? "No \(model.scopeNoun)s" : "No \(model.scopeNoun) matches")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .padding(8)
                    }
                }
                .uiID("users.scopes", text: model.visibleScopes.joined(separator: ","))
            }
            column("Available Privileges") {
                box {
                    ForEach(model.available) { privilege in
                        move(privilege, symbol: "plus.circle", label: "Grant", id: "users.grant.\(privilege.sql)") { model.grant(privilege.sql) }
                    }
                }
                .uiID("users.available", text: model.available.map(\.sql).joined(separator: ","))
                Button("Grant all") { model.grantAll() }
                    .disabled(model.scope == nil || model.available.isEmpty)
                    .uiID("users.grantAll")
            }
            column("Granted Privileges") {
                box {
                    ForEach(model.granted) { privilege in
                        move(privilege, symbol: "minus.circle", label: "Revoke", id: "users.revoke.\(privilege.sql)") { model.revoke(privilege.sql) }
                    }
                    if model.granted.isEmpty, let scope = model.scope {
                        Text("Nothing granted on \(scope)")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .padding(8)
                    }
                }
                .uiID("users.granted", text: model.granted.map(\.sql).joined(separator: ","))
                Button("Revoke all") { model.revokeAll() }
                    .disabled(model.granted.isEmpty)
                    .uiID("users.revokeAll")
            }
        }
        .padding(16)
    }

    private func column(_ title: String, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func box(@ViewBuilder _ content: () -> some View) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 1) { content() }
                .padding(4)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
    }

    /// A privilege that moves to the other list with its button or a double click.
    private func move(_ privilege: UserPrivilege, symbol: String, label: String, id: String, action: @escaping () -> Void) -> some View {
        HStack {
            Text(privilege.label)
                .font(.callout)
            Spacer(minLength: 4)
            Button(action: action) {
                Image(systemName: symbol)
            }
            .buttonStyle(.borderless)
            .help("\(label) \(privilege.label)")
            .accessibilityLabel("\(label) \(privilege.label)")
            .uiID(id)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .contentShape(Rectangle())
        .onTapGesture(count: 2, perform: action)
    }

    private var resource: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(UserSQL.limits, id: \.key) { limit in
                field(limit.label) {
                    TextField("0", value: Binding(get: { model.limit(limit.key) }, set: { model.setLimit(limit.key, $0) }), format: .number.grouping(.never))
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 120)
                        .uiID("users.limit.\(limit.key)", text: "\(model.limit(limit.key))")
                }
            }
            Text("0 means no limit. Connections are those open at the same time; questions and updates are counted per hour.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 132)
        }
        .padding(20)
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 10) {
            if let problem = model.problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
                    .lineLimit(3)
                    .textSelection(.enabled)
                    .help(problem)
                    .uiID("users.problem", text: problem)
            } else if let note = model.note {
                Text(note)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .uiID("users.note", text: note)
            }
            Spacer()
            Button(model.pendingText) { model.showsPreview = true }
                .buttonStyle(.link)
                .disabled(!model.hasChanges)
                .help("Show the statements Apply will send")
                .uiID("users.pending", text: model.preview.joined(separator: "; "))
                .popover(isPresented: $model.showsPreview, arrowEdge: .top) {
                    ScrollView {
                        Text(model.preview.map { $0 + ";" }.joined(separator: "\n"))
                            .font(.system(.callout, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                    }
                    .frame(width: 560, height: 220)
                    .uiID("users.preview", text: "shown")
                }
            Button("Cancel") { close() }
                .keyboardShortcut(.cancelAction)
                .uiID("users.cancel")
            Button("Apply") { Task { await model.apply() } }
                .keyboardShortcut("s", modifiers: .command)
                .buttonStyle(.borderedProminent)
                .disabled(!model.hasChanges || model.isApplying)
                .help("Send the changes (⌘S)")
                .uiID("users.apply")
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 52)
    }
}
