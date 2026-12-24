import SwiftUI
import UniformTypeIdentifiers

/// The connection form. The common part comes first, then the driver's own
/// fields, then "Over SSH", then the buttons.
struct ConnectionFormView: View {
    /// The Tag popup's value for its "Add/remove tags..." entry; no tag can have this name.
    private static let manageTags = "\u{1}manage-tags"

    @Bindable var form: ConnectionFormModel
    let style: AppStyle
    let onSave: () -> Void
    let onConnect: () -> Void
    let onCancel: () -> Void

    private let labelWidth: CGFloat = 96
    /// The five of the theme.
    private var statusColors: [String] { ThemeColor.connections.map { style.hex($0).hex } }

    private var driver: Driver { form.draft.driver }

    /// The height the fields need, so the sheet opens showing all of them when it can.
    private var formHeight: CGFloat {
        let rows: CGFloat = switch driver {
        case .sqlite: 3
        case .mongodb: 3
        case .postgres: 7
        case .mysql: 8
        case .mariadb: 7
        case .redis, .valkey: 5
        }
        let sshRows: CGFloat = !driver.supportsSSH ? 0 : (form.draft.ssh.isEnabled ? (form.draft.ssh.usesKey ? 6 : 5) : 1)
        let lookRows: CGFloat = form.draft.look.opacity == nil ? 3 : 5
        return (3 + rows + sshRows + lookRows) * 34 + 70
    }

    /// The most height the fields may take on this screen; above it they scroll.
    private var room: CGFloat {
        (NSScreen.main?.visibleFrame.height ?? 800) - 160
    }

    var body: some View {
        VStack(spacing: 0) {
            if formHeight > room {
                ScrollView { fields }
                    .frame(height: room)
            } else {
                fields
            }

            Divider()
            footer
        }
        .frame(width: 600)
        .fixedSize(horizontal: false, vertical: true)
        .foregroundStyle(style.foreground.color)
        .tint(style.accent.color)
        // On the whole form, not on the Tag popup: the popup is rebuilt when the
        // window loses the keyboard to the sheet, which would close the sheet.
        .sheet(item: $form.tagManager) { manager in
            TagManagerView(model: manager) { form.tagManager = nil }
        }
    }

    private var fields: some View {
        VStack(alignment: .leading, spacing: 10) {
            common
            Divider().padding(.vertical, 2)
            driverFields
            if driver.supportsSSH {
                Divider().padding(.vertical, 2)
                ssh
            }
            Divider().padding(.vertical, 2)
            look
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .padding(.bottom, 14)
    }

    // MARK: Common part

    private var common: some View {
        VStack(alignment: .leading, spacing: 10) {
            row("Name") {
                TextField("", text: $form.draft.name, prompt: Text("Connection name"))
                    .textFieldStyle(.roundedBorder)
                    .uiID("form.name")
            }
            row("Status color") {
                HStack(spacing: 8) {
                    ForEach(statusColors, id: \.self) { hex in
                        let isChosen = form.draft.statusColor == hex
                        Button {
                            form.draft.statusColor = isChosen ? "" : hex
                        } label: {
                            Circle()
                                .fill(HexColor(hex).color)
                                .frame(width: 18, height: 18)
                                .overlay(Circle().strokeBorder(.primary.opacity(isChosen ? 0.9 : 0), lineWidth: 2).padding(-3))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Status color \(hex)")
                        .uiID("form.color.\(hex)")
                        .accessibilityAddTraits(isChosen ? .isSelected : [])
                    }
                    ColorPicker(
                        "Other color",
                        selection: Binding(
                            get: { HexColor(form.draft.statusColor).isValid ? HexColor(form.draft.statusColor).color : .gray },
                            set: { form.draft.statusColor = HexColor(NSColor($0)).hex }
                        ),
                        supportsOpacity: false
                    )
                    .labelsHidden()
                    .help("Any color")
                    Spacer()
                    Text("Tag")
                    Picker(
                        "Tag",
                        selection: Binding(
                            get: { form.draft.tag },
                            set: { chosen in
                                // The last entry opens the tag manager and leaves the tag as it is.
                                if chosen == Self.manageTags {
                                    form.openTagManager()
                                } else {
                                    form.draft.tag = chosen
                                }
                            }
                        )
                    ) {
                        Text("NO TAG").tag("")
                        Divider()
                        ForEach(form.tags) { tag in
                            Text(tag.name).tag(tag.name)
                        }
                        Divider()
                        Text("Add/remove tags...").tag(Self.manageTags)
                    }
                    .labelsHidden()
                    .frame(width: 150)
                    .uiID("form.tag")
                }
            }
            row("Safe Mode") {
                Picker("Safe Mode", selection: $form.draft.safeMode) {
                    ForEach(SafeMode.allCases, id: \.self) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .labelsHidden()
                .frame(width: 180)
                .uiID("form.safeMode", text: form.draft.safeMode.label)
                Spacer()
            }
        }
    }

    // MARK: Driver fields

    @ViewBuilder
    private var driverFields: some View {
        switch driver {
        case .sqlite:
            row("File path") {
                TextField("", text: $form.draft.filePath, prompt: Text("/path/to/database.sqlite"))
                    .textFieldStyle(.roundedBorder)
                    .uiID("form.filePath")
                Button("Select file...") {
                    if let path = Self.chooseFile(title: "Select the database file") {
                        form.draft.filePath = path
                    }
                }
            }
            row("Passphrase") {
                SecureField("", text: $form.sqlitePassphrase, prompt: Text("Only for an encrypted file"))
                    .textFieldStyle(.roundedBorder)
                    .help("The passphrase of a file encrypted with SQLCipher, or its raw key as x'…' with 64 hex digits")
                    .uiID("form.passphrase")
            }
            bootstrapRow
        case .mongodb:
            row("URL") {
                TextField("", text: $form.draft.url, prompt: Text("mongodb://localhost:27017/admin"))
                    .textFieldStyle(.roundedBorder)
                    .uiID("form.url")
            }
            sslRow(keyLabel: "Certificate Key", certLabel: nil, caLabel: "Certificate Authority")
        default:
            serverFields
        }
    }

    @ViewBuilder
    private var serverFields: some View {
        row(driver == .postgres ? "Host/Socket" : (driver.supportsSocket ? "" : "Host")) {
            if driver.supportsSocket {
                Picker("Address kind", selection: $form.draft.usesSocket) {
                    Text("Host/IP").tag(false)
                    Text("Socket").tag(true)
                }
                .labelsHidden()
                .frame(width: 96)
            }
            TextField("", text: $form.draft.host, prompt: Text(form.draft.usesSocket ? "/path/to/server.sock" : "127.0.0.1"))
                .textFieldStyle(.roundedBorder)
                .uiID("form.host")
            if !form.draft.usesSocket {
                Text("Port")
                TextField("", text: $form.draft.port, prompt: Text(driver.defaultPort.map { String($0) } ?? ""))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 70)
                    .uiID("form.port")
            }
        }
        row("User") {
            TextField("", text: $form.draft.user, prompt: Text(driver == .redis || driver == .valkey ? "default" : "user name"))
                .textFieldStyle(.roundedBorder)
                .uiID("form.user")
        }
        row("Password") {
            SecureField("", text: $form.password, prompt: Text(passwordPrompt))
                .textFieldStyle(.roundedBorder)
                .disabled(form.draft.passwordMode != .keychain)
                .uiID("form.password")
            Picker("Password storage", selection: $form.draft.passwordMode) {
                ForEach(driver.passwordModes, id: \.self) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            .labelsHidden()
            .frame(width: 160)
            .uiID("form.passwordMode")
            if form.draft.passwordMode == .commandLine {
                Button("Command...") { form.showsPasswordCommand = true }
                    .popover(isPresented: $form.showsPasswordCommand) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Command that prints the password")
                                .font(.headline)
                            TextField("", text: $form.draft.passwordCommand, prompt: Text("op read op://vault/item/password"))
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 340)
                            Text("It runs each time the connection opens. Its first line of output is used.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(14)
                    }
            }
        }
        if driver != .redis && driver != .valkey {
            row("Database") {
                TextField("", text: $form.draft.database, prompt: Text("database name"))
                    .textFieldStyle(.roundedBorder)
                    .uiID("form.database")
            }
        }
        if driver == .mysql {
            row("SNI routing") {
                TextField("", text: $form.draft.sniName, prompt: Text("server name, optional"))
                    .textFieldStyle(.roundedBorder)
            }
        }
        sslRow(keyLabel: "Key...", certLabel: "Cert...", caLabel: "CA Cert...")
        if driver == .postgres {
            row("Negotiation") {
                Picker("Negotiation", selection: $form.draft.sslNegotiation) {
                    Text("POSTGRES").tag("POSTGRES")
                    Text("DIRECT").tag("DIRECT")
                }
                .labelsHidden()
                .frame(width: 180)
                Spacer()
            }
        }
        if driver == .redis || driver == .valkey {
            row("Mode") {
                Picker("Mode", selection: $form.draft.redisMode) {
                    Text("Default").tag("Default")
                    Text("Sentinel").tag("Sentinel")
                }
                .labelsHidden()
                .frame(width: 180)
                if form.draft.redisMode == "Sentinel" {
                    Text("Host/IP takes one or more Sentinel addresses, separated by commas.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
        }
        if !driver.dialects.isEmpty {
            row("Dialect") { dialectPicker }
        }
        if driver.supportsBootstrap || !otherOptions.isEmpty {
            bootstrapRow
        }
    }

    private var passwordPrompt: String {
        switch form.draft.passwordMode {
        case .keychain: "password"
        case .askEveryTime: "asked when connecting"
        case .noPassword: "no password"
        case .commandLine: "from the command"
        }
    }

    private var dialectPicker: some View {
        HStack {
            Picker("Dialect", selection: Binding(
                get: { form.draft.dialect.isEmpty ? (driver.dialects.first ?? "") : form.draft.dialect },
                set: { form.draft.dialect = $0 }
            )) {
                ForEach(driver.dialects, id: \.self) { Text($0).tag($0) }
            }
            .labelsHidden()
            .uiID("form.dialect")
            .frame(width: 240, alignment: .leading)
            Spacer()
        }
    }

    private func sslRow(keyLabel: String, certLabel: String?, caLabel: String) -> some View {
        row("SSL mode") {
            Picker("SSL mode", selection: Binding(
                get: { form.draft.effectiveSSLMode },
                set: { form.draft.sslMode = $0 }
            )) {
                ForEach(driver.sslModes, id: \.self) { Text($0).tag($0) }
            }
            .labelsHidden()
            .frame(width: 180)
            .uiID("form.sslMode")
            fileButton(keyLabel, path: $form.draft.sslKeyPath)
            if let certLabel {
                fileButton(certLabel, path: $form.draft.sslCertPath)
            }
            fileButton(caLabel, path: $form.draft.sslCAPath)
            if !(form.draft.sslKeyPath + form.draft.sslCertPath + form.draft.sslCAPath).isEmpty {
                Button {
                    form.clearSSLFiles()
                } label: {
                    Image(systemName: "xmark.circle")
                }
                .buttonStyle(.borderless)
                .help("Clear")
                .accessibilityLabel("Clear SSL files")
            }
            Spacer(minLength: 0)
        }
    }

    /// A button that picks a file. Once a file is chosen it shows a tick and the path as its tooltip.
    private func fileButton(_ label: String, path: Binding<String>) -> some View {
        Button {
            if let chosen = Self.chooseFile(title: label.replacingOccurrences(of: "...", with: "")) {
                path.wrappedValue = chosen
            }
        } label: {
            if path.wrappedValue.isEmpty {
                Text(label)
            } else {
                Label(label.replacingOccurrences(of: "...", with: ""), systemImage: "checkmark")
            }
        }
        .help(path.wrappedValue.isEmpty ? "Choose a file" : path.wrappedValue)
    }

    private var otherOptions: [(String, String)] {
        switch driver {
        case .postgres:
            [("Load system schemas", SavedConnection.Option.loadSystemSchemas),
             ("Disable channel binding", SavedConnection.Option.disableChannelBinding)]
        case .mysql, .mariadb:
            [("Enable CLEARTEXT_PLUGIN", SavedConnection.Option.cleartextPlugin),
             ("Enable LOAD DATA LOCAL INFILE", SavedConnection.Option.loadDataLocalInfile)]
        default:
            []
        }
    }

    private var bootstrapRow: some View {
        row("") {
            if driver.supportsBootstrap {
                Button {
                    form.showsBootstrap = true
                } label: {
                    let isSet = !(form.draft.bootstrapSQL + form.draft.bootstrapScript)
                        .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    Label("Bootstrap commands", systemImage: isSet ? "checkmark" : "terminal")
                }
                .popover(isPresented: $form.showsBootstrap) { bootstrapPopover }
            }
            if !otherOptions.isEmpty {
                Menu("Other options") {
                    ForEach(otherOptions, id: \.1) { label, name in
                        Toggle(label, isOn: Binding(
                            get: { form.draft.options.contains(name) },
                            set: { form.setOption(name, $0) }
                        ))
                    }
                }
                .fixedSize()
            }
            Spacer()
        }
    }

    private var bootstrapPopover: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("SQL Statements")
                .font(.headline)
            Text("Run right after the connection opens.")
                .font(.caption)
                .foregroundStyle(.secondary)
            TextEditor(text: $form.draft.bootstrapSQL)
                .font(.system(.body, design: .monospaced))
                .frame(width: 420, height: 90)
                .border(.quaternary)
            Text("Bash Script")
                .font(.headline)
                .padding(.top, 4)
            Text("Runs before the connection opens.")
                .font(.caption)
                .foregroundStyle(.secondary)
            TextEditor(text: $form.draft.bootstrapScript)
                .font(.system(.body, design: .monospaced))
                .frame(width: 420, height: 90)
                .border(.quaternary)
        }
        .padding(14)
    }

    // MARK: Over SSH

    private var ssh: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle("Over SSH", isOn: $form.draft.ssh.isEnabled)
                .toggleStyle(.switch)
                .uiID("form.ssh")
            if form.draft.ssh.isEnabled {
                row("Server") {
                    TextField("", text: $form.draft.ssh.host, prompt: Text("ssh.example.com"))
                        .textFieldStyle(.roundedBorder)
                        .uiID("form.sshHost")
                    Text("Port")
                    TextField("", text: $form.draft.ssh.port, prompt: Text("22"))
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 70)
                        .uiID("form.sshPort")
                }
                if form.draft.namesSSHServerAsHost {
                    row("") {
                        Label("The database host is the SSH server itself. Seen from there it is usually 127.0.0.1.", systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                            .uiID("form.sameHost")
                        Spacer(minLength: 0)
                    }
                }
                row("User") {
                    TextField("", text: $form.draft.ssh.user, prompt: Text("user name"))
                        .textFieldStyle(.roundedBorder)
                        .uiID("form.sshUser")
                }
                row("Password") {
                    SecureField("", text: $form.sshPassword, prompt: Text(form.draft.ssh.passwordMode == .keychain ? "password" : ""))
                        .textFieldStyle(.roundedBorder)
                        .disabled(form.draft.ssh.passwordMode != .keychain)
                    Picker("SSH password storage", selection: $form.draft.ssh.passwordMode) {
                        ForEach([PasswordMode.keychain, .askEveryTime, .noPassword], id: \.self) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 160)
                }
                row("") {
                    Toggle("Use SSH key", isOn: $form.draft.ssh.usesKey)
                        .uiID("form.sshUseKey")
                    if form.draft.ssh.usesKey {
                        Button(form.draft.ssh.keyPath.isEmpty ? "Import a private key..." : (form.draft.ssh.keyPath as NSString).lastPathComponent) {
                            if let path = Self.chooseFile(title: "Import a private key", startIn: "~/.ssh") {
                                form.draft.ssh.keyPath = path
                            }
                        }
                        .help(form.draft.ssh.keyPath.isEmpty ? "Choose the private key file" : form.draft.ssh.keyPath)
                        if !form.draft.ssh.keyPath.isEmpty {
                            Button {
                                form.draft.ssh.keyPath = ""
                            } label: {
                                Image(systemName: "xmark.circle")
                            }
                            .buttonStyle(.borderless)
                            .help("Clear")
                            .accessibilityLabel("Clear private key")
                        }
                    }
                    Spacer()
                }
                if form.draft.ssh.usesKey {
                    row("") {
                        Text(form.draft.ssh.keyPath.isEmpty
                            ? "No key chosen: ~/.ssh/config decides which key is used."
                            : "A passphrase, if the key has one, is asked when connecting.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                }
            }
        }
    }

    // MARK: Look

    private var look: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Look of this connection's windows")
                .font(.callout.weight(.medium))
            row("Appearance") {
                AppearanceChoice(mode: $form.draft.look.mode, id: "form.appearance")
                Spacer(minLength: 0)
            }
            row("Light style") {
                stylePicker($form.draft.look.lightStyle, dark: false)
                    .uiID("form.lightStyle")
                Text("Dark style")
                stylePicker($form.draft.look.darkStyle, dark: true)
                    .uiID("form.darkStyle")
                Spacer(minLength: 0)
            }
            row("Transparency") {
                Toggle("Own opacity and blur", isOn: Binding(
                    get: { form.draft.look.opacity != nil },
                    set: { on in
                        form.draft.look.opacity = on ? WindowAppearance.standard.opacity : nil
                        form.draft.look.blur = on ? WindowAppearance.standard.blur : nil
                    }
                ))
                .uiID("form.ownLook")
                Spacer()
            }
            if form.draft.look.opacity != nil {
                row("Opacity") {
                    Slider(
                        value: Binding(
                            get: { (form.draft.look.opacity ?? 1) * 100 },
                            set: { form.draft.look.opacity = $0 / 100 }
                        ),
                        in: 30...100, step: 5
                    )
                    .accessibilityLabel("Opacity")
                    Text("\(Int(((form.draft.look.opacity ?? 1) * 100).rounded()))%")
                        .monospacedDigit()
                        .frame(width: 44, alignment: .trailing)
                }
                row("Blur") {
                    Slider(
                        value: Binding(
                            get: { form.draft.look.blur ?? 0 },
                            set: { form.draft.look.blur = $0 }
                        ),
                        in: 0...100, step: 1
                    )
                    .accessibilityLabel("Blur")
                    Text("\(Int((form.draft.look.blur ?? 0).rounded()))")
                        .monospacedDigit()
                        .frame(width: 44, alignment: .trailing)
                }
            }
        }
    }

    private func stylePicker(_ selection: Binding<String?>, dark: Bool) -> some View {
        Picker("Style", selection: Binding(get: { selection.wrappedValue ?? "" }, set: { selection.wrappedValue = $0.isEmpty ? nil : $0 })) {
            Text("Default").tag("")
            Divider()
            ThemeChoices(themes: .shared, dark: dark)
        }
        .labelsHidden()
        .frame(width: 140)
    }

    // MARK: Footer

    private var footer: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let message = form.message {
                messageView(message)
            }
            HStack {
                Button("Test") {
                    Task { await form.test() }
                }
                .disabled(form.message == .testing)
                .uiID("form.test")
                Spacer()
                Button("Cancel", role: .cancel, action: onCancel)
                    .keyboardShortcut(.cancelAction)
                    .uiID("form.cancel")
                Button("Save", action: onSave)
                    .uiID("form.save")
                Button("Connect", action: onConnect)
                    .keyboardShortcut(.defaultAction)
                    .uiID("form.connect")
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    @ViewBuilder
    private func messageView(_ message: ConnectionFormModel.Message) -> some View {
        switch message {
        case .testing, .connecting:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(message == .testing ? "Testing the connection…" : "Connecting…")
            }
            .font(.callout)
        case .success(let text):
            Label(text, systemImage: "checkmark.circle.fill")
                .font(.callout)
                .foregroundStyle(style[.success])
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(style[.validInput], in: RoundedRectangle(cornerRadius: 6))
                .uiID("form.message")
        case .failure(let text):
            Label(text, systemImage: "exclamationmark.triangle.fill")
                .font(.callout)
                .foregroundStyle(style[.failure])
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(style[.invalidInput], in: RoundedRectangle(cornerRadius: 6))
                .uiID("form.message")
        }
    }

    // MARK: Helpers

    private func row(_ label: String, @ViewBuilder content: () -> some View) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(label)
                .frame(width: labelWidth, alignment: .trailing)
                .foregroundStyle(.secondary)
            content()
        }
    }

    /// Shows the system file dialog. Returns the chosen path, or `nil` when cancelled.
    @MainActor
    static func chooseFile(title: String, startIn folder: String? = nil) -> String? {
        let panel = NSOpenPanel()
        panel.title = title
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        if let folder {
            panel.directoryURL = URL(fileURLWithPath: (folder as NSString).expandingTildeInPath)
        }
        return panel.runModal() == .OK ? panel.url?.path : nil
    }
}
