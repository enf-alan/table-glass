import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The window "Backup" or "Restore".
final class BackupWindowController: NSWindowController {
    let model: BackupModel

    init(model: BackupModel) {
        self.model = model
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 980, height: 600),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = model.title
        window.isReleasedWhenClosed = false
        super.init(window: window)
        let host = NSHostingController(rootView: BackupView(model: model, chooseFile: { [weak self] name in await self?.chooseFile(saveAs: name) }))
        host.sizingOptions = [.preferredContentSize]
        window.contentViewController = host
        // The size is set before the window is placed, so that all of it is on the screen.
        window.setContentSize(NSSize(width: 980, height: 600))
        window.center()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("BackupWindowController is created in code")
    }

    /// Asks where to save the backup (`name` given) or which dump file to restore.
    private func chooseFile(saveAs name: String?) async -> URL? {
        #if DEBUG
        if let url = DebugDriver.panelURL() {
            // A folder stands for "save in here under the offered name".
            var isFolder: ObjCBool = false
            if let name, FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder), isFolder.boolValue {
                return url.appendingPathComponent(name)
            }
            return url
        }
        #endif
        let panel: NSSavePanel
        if let name {
            panel = NSSavePanel()
            panel.nameFieldStringValue = name
            panel.canCreateDirectories = true
        } else {
            let open = NSOpenPanel()
            open.allowsMultipleSelection = false
            open.canChooseDirectories = false
            open.message = "Pick a dump file: .sql, .sql.gz or a pg_dump custom file"
            panel = open
        }
        guard let window else { return await panel.begin() == .OK ? panel.url : nil }
        return await panel.beginSheetModal(for: window) == .OK ? panel.url : nil
    }
}

struct BackupView: View {
    @Bindable var model: BackupModel
    let chooseFile: (String?) async -> URL?
    /// The two windows can be open together, so their controls are named apart.
    private var prefix: String { model.mode == .backup ? "backup" : "restore" }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 0) {
                connections.frame(width: 270)
                Divider()
                databases.frame(width: 230)
                Divider()
                settings.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            Divider()
            footer
        }
        .frame(width: 980, height: 600)
        .alert(
            "Restore into \(model.database ?? "")?",
            isPresented: Binding(get: { model.pendingRestore != nil }, set: { if !$0 { model.pendingRestore = nil } })
        ) {
            Button("Restore", role: .destructive) {
                if let url = model.pendingRestore { Task { await model.restore(from: url) } }
                model.pendingRestore = nil
            }
            Button("Cancel", role: .cancel) { model.pendingRestore = nil }
        } message: {
            Text("The statements of \(model.pendingRestore?.lastPathComponent ?? "the file") are run against the database \(model.database ?? "") of \(model.connection?.title ?? ""). They can replace what is there. This cannot be undone.")
        }
    }

    private func heading(_ text: String) -> some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Connections

    private var connections: some View {
        VStack(spacing: 8) {
            heading("Connection")
            TextField("Search for connection...", text: $model.connectionSearch)
                .textFieldStyle(.roundedBorder)
                .uiID("\(prefix).connectionSearch")
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(model.visibleConnections) { connection in
                        let picked = model.connectionID == connection.id
                        Button { Task { await model.pickConnection(connection.id) } } label: {
                            HStack(spacing: 8) {
                                Text(connection.driver.displayName.prefix(2))
                                    .font(.caption.weight(.bold))
                                    .frame(width: 26, height: 22)
                                    .background(Color.primary.opacity(0.1), in: RoundedRectangle(cornerRadius: 5))
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(connection.title).lineLimit(1).truncationMode(.middle)
                                    Text(connection.subtitle)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(picked ? Color.accentColor.opacity(0.22) : .clear, in: RoundedRectangle(cornerRadius: 6))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(model.isRunning)
                        .uiID("\(prefix).connection.\(connection.title)", text: picked ? "picked" : "open")
                    }
                    if model.visibleConnections.isEmpty {
                        let text = model.connections.isEmpty ? "No PostgreSQL, MySQL or MariaDB connection is saved yet" : "No connection matches"
                        Text(text)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .padding(8)
                            .uiID("\(prefix).noConnections", text: text)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .uiID("\(prefix).connections", text: model.visibleConnections.map(\.title).joined(separator: ","))
        }
        .padding(12)
    }

    // MARK: Databases

    private var databases: some View {
        VStack(spacing: 8) {
            heading(model.mode == .backup ? "Database" : "Target database")
            TextField("Search for database...", text: $model.databaseSearch)
                .textFieldStyle(.roundedBorder)
                .uiID("\(prefix).databaseSearch")
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(model.visibleDatabases, id: \.self) { name in
                        let picked = model.database == name
                        Button { model.pickDatabase(name) } label: {
                            Label(name, systemImage: "cylinder")
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(picked ? Color.accentColor.opacity(0.22) : .clear, in: RoundedRectangle(cornerRadius: 6))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(model.isRunning)
                        .uiID("\(prefix).database.\(name)", text: picked ? "picked" : "open")
                    }
                    if model.isLoadingDatabases {
                        ProgressView().controlSize(.small).padding(8)
                    } else if let problem = model.databaseProblem {
                        Text(problem)
                            .font(.callout)
                            .foregroundStyle(.red)
                            .textSelection(.enabled)
                            .padding(8)
                            .uiID("\(prefix).databaseProblem", text: problem)
                    } else if model.visibleDatabases.isEmpty {
                        let text = model.connection == nil ? "Pick a connection first" : model.databases.isEmpty ? "No databases" : "No database matches"
                        Text(text)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .padding(8)
                            .uiID("\(prefix).noDatabases", text: text)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .uiID("\(prefix).databases", text: model.visibleDatabases.joined(separator: ","))
            if model.mode == .restore {
                if model.newDatabaseName != nil {
                    HStack(spacing: 6) {
                        TextField("Name", text: Binding(get: { model.newDatabaseName ?? "" }, set: { model.newDatabaseName = $0 }))
                            .textFieldStyle(.roundedBorder)
                            .onSubmit { Task { await model.createDatabase() } }
                            .uiID("\(prefix).newDatabaseName")
                        Button("Create") { Task { await model.createDatabase() } }
                            .uiID("\(prefix).createDatabase")
                    }
                } else {
                    Button("New database") { model.newDatabaseName = "" }
                        .disabled(model.connection == nil || model.isRunning)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .uiID("\(prefix).newDatabase")
                }
            }
        }
        .padding(12)
    }

    // MARK: Settings

    private var settings: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                heading(model.mode == .backup ? "Dump tool" : "Restore tool")
                if model.tools.isEmpty {
                    let text = model.family.map { "No \($0.dumpName) was found on this Mac. Install it with: \($0.installHint)" } ?? "Pick a connection to see its tools"
                    Text(text)
                        .font(.callout)
                        .foregroundStyle(model.family == nil ? Color.secondary : Color.orange)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .uiID("\(prefix).noTool", text: text)
                } else {
                    Picker("Choose version", selection: $model.toolID) {
                        ForEach(model.tools) { tool in
                            Text(model.mode == .backup ? tool.title : "\(tool.restoreName) (\(tool.folder))").tag(Optional(tool.id))
                        }
                    }
                    .labelsHidden()
                    .disabled(model.isRunning)
                    .uiID("\(prefix).tool", text: (model.mode == .backup ? model.tool?.name : model.tool?.restoreName) ?? "")
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                heading("Options")
                HStack(spacing: 8) {
                    TextField("None", text: $model.options)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.body, design: .monospaced))
                        .disabled(model.isRunning)
                        .uiID("\(prefix).options", text: model.options)
                    Menu("Add option...") {
                        ForEach(model.offeredOptions, id: \.option) { entry in
                            Button("\(entry.option)  —  \(entry.about)") { model.addOption(entry.option) }
                        }
                    }
                    .fixedSize()
                    .disabled(model.family == nil || model.offeredOptions.isEmpty || model.isRunning)
                    .uiID("\(prefix).addOption")
                }
                Text(model.mode == .backup
                    ? "Options of the dump tool, separated by spaces. The address, the user and the file are added for you."
                    : "Options of the restore tool, separated by spaces. A SQL file is run by \(model.family == .mysql ? "mysql" : "psql"); a custom format file by pg_restore.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if model.mode == .backup {
                VStack(alignment: .leading, spacing: 6) {
                    Toggle("Compress file using Gzip", isOn: $model.gzip)
                        .toggleStyle(.checkbox)
                        .disabled(model.isRunning)
                        .uiID("\(prefix).gzip", text: model.gzip ? "on" : "off")
                    if let advice = model.gzipAdvice {
                        Text(advice)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .uiID("\(prefix).gzipAdvice", text: advice)
                    }
                }
                VStack(alignment: .leading, spacing: 6) {
                    heading("File name")
                    HStack {
                        TextField(DumpPlan.defaultPattern, text: $model.pattern)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(.body, design: .monospaced))
                            .uiID("\(prefix).pattern", text: model.pattern)
                        Button("Customize") { model.customizeName() }.uiID("\(prefix).customize")
                    }
                    .disabled(model.isRunning)
                    .sheet(item: $model.nameEditor) { editor in FileNameSheet(model: editor) { model.finishName($0) } }
                    Text(model.fileName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .uiID("\(prefix).fileName", text: model.fileName)
                }
            }
            if !model.log.isEmpty {
                ScrollView {
                    Text(model.log)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                }
                .defaultScrollAnchor(.bottom)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                .uiID("\(prefix).log", text: String(model.log.suffix(600)))
            }
            Spacer(minLength: 0)
        }
        .padding(14)
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 10) {
            switch model.phase {
            case .running:
                ProgressView().controlSize(.small)
                Text(model.mode == .backup ? "Backing up \(model.database ?? "")..." : "Restoring into \(model.database ?? "")...")
                    .foregroundStyle(.secondary)
                    .uiID("\(prefix).status", text: "running")
            case let .done(text):
                Label(text, systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .lineLimit(2)
                    .uiID("\(prefix).status", text: "done: \(text)")
                if model.mode == .backup, let file = model.lastFile {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                        .uiID("\(prefix).reveal")
                }
            case let .failed(text):
                Label(text, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .lineLimit(3)
                    .textSelection(.enabled)
                    .help(text)
                    .uiID("\(prefix).status", text: "failed: \(text)")
            case .idle:
                if let problem = model.startProblem {
                    Text(problem)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .textSelection(.enabled)
                        .uiID("\(prefix).status", text: "idle: \(problem)")
                } else {
                    Text(model.mode == .backup ? "Ready to back up \(model.database ?? "")" : "Ready to restore into \(model.database ?? "")")
                        .foregroundStyle(.secondary)
                        .uiID("\(prefix).status", text: "ready")
                }
            }
            Spacer()
            if model.isRunning {
                Button("Stop") { model.cancel() }
                    .uiID("\(prefix).stop")
            }
            Button(model.mode == .backup ? "Start backup..." : "Start restore...") { start() }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!model.canStart)
                .uiID("\(prefix).start")
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 54)
    }

    private func start() {
        Task {
            if model.mode == .backup {
                if let url = await chooseFile(model.fileName) { await model.backup(to: url) }
            } else if let url = await chooseFile(nil) {
                model.pendingRestore = url
            }
        }
    }
}
