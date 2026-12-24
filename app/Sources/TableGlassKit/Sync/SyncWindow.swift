import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The window "Sync Database".
final class SyncWindowController: NSWindowController, NSWindowDelegate {
    let model: SyncModel

    init(model: SyncModel) {
        self.model = model
        let size = NSSize(width: 920, height: 620)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Sync Database"
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 760, height: 480)
        super.init(window: window)
        let host = NSHostingController(rootView: SyncView(model: model))
        host.sizingOptions = []
        window.contentViewController = host
        window.setContentSize(size)
        window.center()
        window.delegate = self
        #if DEBUG
        if DebugDriver.keepsWindowsHidden { window.level = DebugDriver.hiddenLevel }
        #endif
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("SyncWindowController is created in code") }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard model.isRunning else { return true }
        model.asksToStop = true
        return false
    }

    /// A folder, or dump files of one folder.
    static func chooseFolder(orFiles: Bool) async -> (folder: URL, files: [URL])? {
        var urls: [URL] = []
        #if DEBUG
        if let url = DebugDriver.panelURL() { urls = [url] } else if DebugDriver.keepsWindowsHidden { return nil }
        #endif
        if urls.isEmpty {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = orFiles
            panel.allowsMultipleSelection = orFiles
            panel.canCreateDirectories = true
            panel.prompt = "Choose"
            panel.message = orFiles ? "Choose a folder with dump files, or the files: .dump, .tar, .sql or .sql.gz" : "Choose the folder for the dump files"
            guard await panel.begin() == .OK else { return nil }
            urls = panel.urls
        }
        guard let first = urls.first else { return nil }
        var isFolder: ObjCBool = false
        FileManager.default.fileExists(atPath: first.path, isDirectory: &isFolder)
        return isFolder.boolValue ? (first, []) : (first.deletingLastPathComponent(), urls)
    }
}

/// The square with the letters of an engine.
struct DriverMark: View {
    let driver: Driver
    var body: some View {
        Text(driver.displayName.prefix(2))
            .font(.caption.weight(.bold))
            .frame(width: 26, height: 22)
            .background(Color.primary.opacity(0.1), in: RoundedRectangle(cornerRadius: 5))
    }
}

struct SyncView: View {
    @Bindable var model: SyncModel

    var body: some View {
        // Read here and not in the binding's closure, so that a change is seen.
        let taken = model.duplicates
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 0) {
                side(.from, "From", $model.from)
                VStack {
                    Image(systemName: "arrow.right")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                        .padding(.top, 40)
                        .accessibilityHidden(true)
                    Spacer()
                }
                .frame(width: 44)
                side(.to, "To", $model.to)
            }
            .frame(maxHeight: .infinity)
            Divider()
            footer
        }
        .sheet(isPresented: $model.showsPlan) { SyncPlanSheet(model: model) }
        .sheet(isPresented: $model.showsProgress) { SyncProgressSheet(model: model) }
        .alert("Some databases are there already", isPresented: Binding(get: { !taken.isEmpty }, set: { if !$0 { model.cancelDuplicates() } })) {
            Button("Skip Duplicates") { Task { await model.syncNow(.skip) } }
            Button("Override", role: .destructive) { Task { await model.syncNow(.override) } }
            Button("Keep Both") { Task { await model.syncNow(.keepBoth) } }
            Button("Cancel", role: .cancel) { model.cancelDuplicates() }
        } message: {
            Text("\(model.to.place?.title ?? "") has \(model.duplicates.joined(separator: ", ")). Override replaces the tables that are copied; Keep Both copies to a new name.")
        }
    }

    private func side(_ name: SyncModel.SideName, _ title: String, _ side: Binding<SyncModel.Side>) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            chooser(name, side)
            if side.wrappedValue.place == nil {
                hint(name == .from ? "Choose the database to copy: a connection, or a folder with dump files." : "Choose where the copy goes: a connection, or a folder for dump files.")
            } else {
                if side.wrappedValue.place?.connection != nil || name == .from {
                    TextField(side.wrappedValue.place?.connection == nil ? "Search for file..." : "Search for database...", text: side.search)
                        .textFieldStyle(.roundedBorder)
                        .uiID("sync.\(name.rawValue).search")
                }
                if let problem = side.wrappedValue.problem {
                    Text(problem).font(.callout).foregroundStyle(.red).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        .uiID("sync.\(name.rawValue).problem", text: problem)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        if side.wrappedValue.isLoading {
                            ProgressView().controlSize(.small).padding(8)
                        } else if name == .from { sources } else { targets }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                if name == .to { newDatabase }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func hint(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(.top, 6)
    }

    // MARK: Choosing a side

    private func chooser(_ name: SyncModel.SideName, _ side: Binding<SyncModel.Side>) -> some View {
        Button { side.wrappedValue.pickerSearch = ""; side.wrappedValue.isPicking = true } label: {
            HStack(spacing: 8) {
                switch side.wrappedValue.place {
                case .connection(let connection):
                    DriverMark(driver: connection.driver)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(connection.title).lineLimit(1).truncationMode(.middle)
                        Text(connection.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                case .folder(let url):
                    Image(systemName: "folder").frame(width: 26)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                        Text((url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                    }
                case nil:
                    Text(name == .from ? "Choose a Connection or Folder, Files..." : "Choose a Connection or Folder...").foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.up.chevron.down").font(.caption).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .frame(height: 40)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(model.isBusy)
        .uiID("sync.\(name.rawValue).choose", text: side.wrappedValue.place?.title ?? "")
        .popover(isPresented: side.isPicking, arrowEdge: .bottom) { picker(name, side) }
    }

    private func picker(_ name: SyncModel.SideName, _ side: Binding<SyncModel.Side>) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Search for connection...", text: side.pickerSearch).textFieldStyle(.roundedBorder).uiID("sync.pick.search")
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(model.choices(name)) { connection in
                        Button {
                            side.wrappedValue.isPicking = false
                            Task { await model.pick(connection, name) }
                        } label: {
                            HStack(spacing: 8) {
                                DriverMark(driver: connection.driver)
                                Text(connection.title).lineLimit(1).truncationMode(.middle)
                                Spacer(minLength: 0)
                            }
                            .padding(5)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .uiID("sync.pick.\(connection.title)")
                    }
                    if model.choices(name).isEmpty {
                        hint(model.connections.isEmpty ? "No PostgreSQL, MySQL or MariaDB connection is saved yet." : "No connection matches. Both sides must be of the same kind.")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 220)
            Divider()
            Button {
                side.wrappedValue.isPicking = false
                Task {
                    if let chosen = await SyncWindowController.chooseFolder(orFiles: name == .from) { await model.pick(folder: chosen.folder, files: chosen.files, name) }
                }
            } label: { Label(name == .from ? "Choose Folder, Files..." : "Choose Folder...", systemImage: "folder") }
                .buttonStyle(.plain)
                .uiID("sync.pick.folder")
        }
        .padding(12)
        .frame(width: 320)
    }

    // MARK: From

    @ViewBuilder
    private var sources: some View {
        let isServer = model.from.place?.connection != nil
        let edited = model.optionsFor
        ForEach(model.shownSources, id: \.self) { name in
            let on = model.ticked.contains(name)
            HStack(spacing: 6) {
                if isServer {
                    Button { Task { await model.expand(name) } } label: {
                        Image(systemName: model.open.contains(name) ? "chevron.down" : "chevron.right").font(.caption).frame(width: 14, height: 18).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(model.open.contains(name) ? "Hide the tables" : "Show the tables")
                    .accessibilityLabel(model.open.contains(name) ? "Hide the tables" : "Show the tables")
                    .uiID("sync.expand.\(name)")
                }
                Button { model.toggle(name) } label: {
                    HStack(spacing: 6) {
                        Image(systemName: !on ? "square" : model.someTables[name] == nil ? "checkmark.square.fill" : "minus.square.fill")
                            .foregroundStyle(on ? Color.accentColor : .secondary)
                        Text(name).lineLimit(1).truncationMode(.middle)
                        if on, let some = model.someTables[name] {
                            Text("\(some.count) of \(model.tables[name]?.count ?? 0) tables").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                    }
                    .frame(height: 24)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .uiID("sync.source.\(name)", text: on ? "on" : "off")
                if on, isServer {
                    Button("Options...") { model.showOptions(name) }
                        .controlSize(.small)
                        .uiID("sync.options.\(name)")
                        .popover(isPresented: Binding(get: { edited == name }, set: { if !$0, model.optionsFor == name { model.optionsFor = nil } }), arrowEdge: .trailing) {
                            SyncOptionsView(model: model)
                        }
                }
            }
            .disabled(model.isBusy)
            if model.open.contains(name) { tableList(name) }
        }
        if model.shownSources.isEmpty {
            hint(isServer ? "No database matches." : "No dump file is here. TableGlass reads .dump and .tar files of PostgreSQL, and .sql and .sql.gz files of MySQL and MariaDB.")
        }
    }

    @ViewBuilder
    private func tableList(_ name: String) -> some View {
        if let tables = model.tables[name] {
            ForEach(tables, id: \.self) { table in
                let on = model.isTicked(table, of: name)
                Button { model.toggle(table, of: name) } label: {
                    HStack(spacing: 6) {
                        Image(systemName: on ? "checkmark.square.fill" : "square").foregroundStyle(on ? Color.accentColor : .secondary)
                        Text(table.title).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 0)
                    }
                    .padding(.leading, 40)
                    .frame(height: 21)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .font(.callout)
                .disabled(model.isBusy)
                .uiID("sync.table.\(name).\(table.title)", text: on ? "on" : "off")
            }
            if tables.isEmpty { hint("This database has no tables.").padding(.leading, 40) }
        } else {
            ProgressView().controlSize(.small).padding(.leading, 40)
        }
    }

    // MARK: To

    @ViewBuilder
    private var targets: some View {
        if model.to.place?.connection == nil {
            // Files: one for each ticked database.
            ForEach(model.ticked, id: \.self) { name in
                HStack(spacing: 6) {
                    Image(systemName: "doc").foregroundStyle(.secondary)
                    if model.renaming == name {
                        TextField("Name", text: $model.renameText).textFieldStyle(.roundedBorder).onSubmit { model.finishRenaming() }.uiID("sync.renameText")
                        Button("Rename") { model.finishRenaming() }.controlSize(.small).uiID("sync.renameDone")
                    } else {
                        Text(model.targetName(of: name)).lineLimit(1).truncationMode(.middle).uiID("sync.file.\(name)", text: model.targetName(of: name))
                        Spacer(minLength: 0)
                        Button("Rename") { model.startRenaming(name) }.controlSize(.small).uiID("sync.rename.\(name)")
                    }
                }
                .frame(minHeight: 26)
            }
            if model.ticked.isEmpty { hint("Tick a database on the left. Each one becomes a file here.") }
            if model.from.place?.connection != nil, !model.ticked.isEmpty {
                Button("Pattern...") {
                    model.patternEditor = FileNameEditor(
                        pattern: DumpPlan.defaultPattern, standard: DumpPlan.defaultPattern,
                        place: .init(connection: model.from.place?.title ?? "", database: model.ticked[0], tag: model.from.place?.connection?.tag ?? ""), hasTable: false, folders: false
                    )
                }
                .controlSize(.small)
                .uiID("sync.pattern")
                .sheet(item: $model.patternEditor) { editor in
                    FileNameSheet(model: editor) { pattern in
                        model.patternEditor = nil
                        if let pattern { model.applyPattern(pattern) }
                    }
                }
                hint("A file that is there is never written over: the new one gets _2.")
            }
        } else if model.ticked.count > 1 {
            ForEach(model.ticked, id: \.self) { name in
                let goal = model.targetName(of: name)
                HStack {
                    Label(goal, systemImage: "cylinder").lineLimit(1)
                    Spacer()
                    mark(model.to.databases.contains(goal))
                }
                .frame(height: 24)
                .uiID("sync.goal.\(name)", text: goal)
            }
            hint("Each database goes to the one of the same name.")
        } else {
            ForEach(model.shownTargets, id: \.self) { name in
                let picked = model.target == name
                Button { model.pickTarget(name) } label: {
                    HStack {
                        Label(name, systemImage: "cylinder").lineLimit(1)
                        Spacer()
                        mark(model.to.databases.contains(name))
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 26)
                    .background(picked ? Color.accentColor.opacity(0.22) : .clear, in: RoundedRectangle(cornerRadius: 6))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(model.isBusy)
                .uiID("sync.target.\(name)", text: (picked ? "picked " : "") + (model.to.databases.contains(name) ? "exists" : "create"))
            }
            if model.shownTargets.isEmpty { hint("No database matches.") }
        }
    }

    private func mark(_ exists: Bool) -> some View {
        Text(exists ? "Exists" : "Create").font(.caption).foregroundStyle(exists ? Color.secondary : .green)
    }

    @ViewBuilder
    private var newDatabase: some View {
        if model.to.place?.connection != nil {
            if model.newName != nil {
                HStack(spacing: 6) {
                    TextField("Name", text: Binding(get: { model.newName ?? "" }, set: { model.newName = $0 }))
                        .textFieldStyle(.roundedBorder).onSubmit { model.addDatabase() }.uiID("sync.newName")
                    Button("Add") { model.addDatabase() }.uiID("sync.addDatabase")
                    Button("Cancel") { model.newName = nil; model.to.problem = nil }.uiID("sync.cancelDatabase")
                }
            } else if model.ticked.count < 2 {
                Button("New database") { model.newName = model.ticked.first ?? "" }.disabled(model.isBusy || model.to.isLoading).uiID("sync.newDatabase")
            }
            if model.family == .mysql {
                Toggle("Back up the target first", isOn: $model.backsUpTarget).toggleStyle(.checkbox).uiID("sync.backup", text: model.backsUpTarget ? "on" : "off")
                    .help("If the restore fails, you can put back what was there.")
            }
        } else if model.family == .mysql {
            Toggle("Compress with gzip", isOn: $model.gzip).toggleStyle(.checkbox).uiID("sync.gzip", text: model.gzip ? "on" : "off")
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 10) {
            status
            Spacer()
            Button("Schedule...") { model.schedule() }
                .disabled(model.problem != nil || model.isBusy)
                .help("Make a scheduled task that does this copy again and again")
                .uiID("sync.schedule")
            Button("Sync Now") { Task { await model.syncNow() } }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!model.canSync)
                .uiID("sync.now")
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 54)
    }

    @ViewBuilder
    private var status: some View {
        switch model.phase {
        case .planning:
            ProgressView().controlSize(.small)
            Text("Reading both sides...").foregroundStyle(.secondary).uiID("sync.status", text: "planning")
        case .running:
            ProgressView().controlSize(.small)
            Text("Copying...").foregroundStyle(.secondary).uiID("sync.status", text: "running")
        case .done(let text):
            Label(text, systemImage: "checkmark.circle.fill").foregroundStyle(.green).lineLimit(2).uiID("sync.status", text: "done: \(text)")
        case .failed(let text):
            Label(text, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).lineLimit(3).textSelection(.enabled).help(text)
                .uiID("sync.status", text: "failed: \(text)")
        case .idle:
            let text = model.problem ?? "Ready to copy \(model.ticked.count == 1 ? model.ticked[0] : "\(model.ticked.count) \(model.from.place?.connection == nil ? "files" : "databases")")"
            Text(text).foregroundStyle(.secondary).lineLimit(2).textSelection(.enabled).uiID("sync.status", text: text)
        }
    }
}

/// What the sync would do, before anything is written.
struct SyncPlanSheet: View {
    @Bindable var model: SyncModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Copy from \(model.from.place?.title ?? "") to \(model.to.place?.title ?? "")?").font(.headline)
            if let plan = model.plan {
                ScrollView { SyncPlanLines(plan: plan, isFolder: model.to.place?.connection == nil).frame(maxWidth: .infinity, alignment: .leading) }
                    .frame(height: 280)
                if !plan.replaced.isEmpty {
                    Label("The rows in tables marked Replace are lost: they are written over by the source, not merged.", systemImage: "exclamationmark.triangle.fill")
                        .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
                if let guarded = model.guarded, !plan.isBlocked {
                    SecureField("Password of \(guarded.title) (Safe Mode)", text: $model.askedPassword).textFieldStyle(.roundedBorder)
                        .onSubmit { model.confirm() }.uiID("sync.password")
                    if let problem = model.passwordProblem { Text(problem).font(.callout).foregroundStyle(.red).uiID("sync.passwordProblem", text: problem) }
                }
                HStack {
                    if plan.items.contains(where: { !$0.dependents.isEmpty }) {
                        Button("Add Dependents") { Task { await model.addDependents() } }.uiID("sync.plan.dependents")
                    }
                    Spacer()
                    Button("Cancel") { model.showsPlan = false }.keyboardShortcut(.cancelAction).uiID("sync.plan.cancel")
                    Button("Sync") { model.confirm() }
                        .keyboardShortcut(.defaultAction).disabled(plan.isBlocked || model.isBusy).uiID("sync.plan.sync")
                }
            }
        }
        .padding(18)
        .frame(width: 560)
    }
}

struct SyncPlanLines: View {
    let plan: SyncPlan
    let isFolder: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(plan.items, id: \.unit.source) { item in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(item.unit.source).fontWeight(.semibold)
                        Image(systemName: "arrow.right").font(.caption).foregroundStyle(.secondary)
                        Text(item.unit.target).fontWeight(.semibold)
                        if item.unit.creates { Text("Create").font(.caption).foregroundStyle(.green) }
                        Spacer()
                        if !item.lines.isEmpty { Text(counts(item)).font(.caption).foregroundStyle(.secondary) }
                    }
                    if let problem = item.problem {
                        Label(problem, systemImage: "xmark.octagon.fill").font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                    }
                    if item.lines.isEmpty, item.problem == nil {
                        Text(isFolder
                            ? item.unit.tables.map { "\($0.count) of its tables are saved to this file." } ?? "The whole database is saved to this file."
                            : item.unit.file == nil ? "There are no tables; the rest of the database is copied." : "Tables of the file replace those of the same name.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    ForEach(item.lines, id: \.table) { line in
                        HStack {
                            Text(line.table.title).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Text(line.action.rawValue).foregroundStyle(line.action == .replace ? Color.orange : line.action == .create ? .green : .secondary)
                        }
                        .font(.callout)
                        .padding(.leading, 12)
                    }
                }
                .uiID("sync.plan.\(item.unit.source)", text: "\(item.unit.target) | \(counts(item)) | \(item.problem ?? "") | \(item.lines.map { "\($0.table.title)=\($0.action.rawValue)" }.joined(separator: ","))")
            }
        }
    }

    private func counts(_ item: SyncPlan.Item) -> String {
        [(SyncPlan.Action.replace, "replaced"), (.create, "created"), (.kept, "kept")].compactMap { item.count($0.0) == 0 ? nil : "\(item.count($0.0)) \($0.1)" }.joined(separator: ", ")
    }
}

struct SyncProgressSheet: View {
    @Bindable var model: SyncModel

    private var stages: [SyncJob.Stage] {
        model.to.place?.connection == nil ? [.prepare, .dump, .save, .done] : model.from.place?.connection == nil ? [.prepare, .transfer, .restore, .done] : [.prepare, .dump, .transfer, .restore, .done]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                ForEach(stages, id: \.self) { stage in
                    let at = stages.firstIndex(of: model.stage) ?? 0, own = stages.firstIndex(of: stage) ?? 0
                    let now = own == at && model.isRunning
                    Text(stage.rawValue).font(.callout.weight(now ? .semibold : .regular)).foregroundStyle(own <= at ? Color.primary : .secondary)
                    if stage != .done { Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary) }
                }
                Spacer()
                if model.isRunning { ProgressView().controlSize(.small) }
            }
            .uiID("sync.stage", text: model.stage.rawValue)
            ScrollView {
                Text(model.log.isEmpty ? " " : model.log).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(8)
            }
            .defaultScrollAnchor(.bottom)
            .frame(height: 280)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
            .uiID("sync.log", text: String(model.log.suffix(3000)))
            switch model.phase {
            case .done(let text): Label(text, systemImage: "checkmark.circle.fill").foregroundStyle(.green).uiID("sync.result", text: "done: \(text)")
            case .failed(let text):
                Label(text, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    .uiID("sync.result", text: "failed: \(text)")
            default: EmptyView()
            }
            if let rescue = model.rescue {
                Text("The restore stopped half way, so \(rescue.backupDatabase ?? "the target") may miss tables. A backup of it was made before the sync.")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if !model.savedFiles.isEmpty { Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(model.savedFiles) }.uiID("sync.reveal") }
                if model.rescue != nil { Button("Restore the Backup") { model.restoreBackup() }.uiID("sync.rescue") }
                Spacer()
                if model.isRunning {
                    Button("Cancel") { model.asksToStop = true }.keyboardShortcut(.cancelAction).uiID("sync.cancel")
                } else {
                    Button("Close") { model.showsProgress = false }.keyboardShortcut(.defaultAction).uiID("sync.close")
                }
            }
        }
        .padding(18)
        .frame(width: 640)
        .interactiveDismissDisabled(model.isRunning)
        .alert("Stop the sync?", isPresented: $model.asksToStop) {
            Button("Stop Sync", role: .destructive) { model.stop() }
            Button("Continue", role: .cancel) {}
        } message: {
            Text("\(model.from.place?.title ?? "") to \(model.to.place?.title ?? "") is being copied. "
                + (model.family == .mysql && model.to.place?.connection != nil ? "A MySQL database that is half restored stays so; its backup can be put back." : "The database that is being written stays as it was before."))
        }
    }
}

/// "Options..." beside a ticked database.
struct SyncOptionsView: View {
    @Bindable var model: SyncModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Dump options").font(.headline)
            DumpOptionsForm(options: $model.editedOptions, family: model.family ?? .postgres)
            HStack(spacing: 6) {
                TextField("Add flag manually...", text: $model.flagText).textFieldStyle(.roundedBorder).font(.system(.callout, design: .monospaced))
                    .onSubmit { model.addFlag(model.flagText) }.uiID("sync.flag")
                Menu("Choose...") {
                    ForEach(model.offeredFlags, id: \.option) { flag in Button("\(flag.option)  —  \(flag.about)") { model.addFlag(flag.option) } }
                }
                .fixedSize().uiID("sync.flags")
            }
            if let problem = model.flagProblem { Text(problem).font(.caption).foregroundStyle(.red).uiID("sync.flagProblem", text: problem) }
            Picker("Apply to", selection: Binding(get: { model.optionsAll }, set: { model.applyOptions(toAll: $0) })) {
                Text("All databases").tag(true)
                Text("This database").tag(false)
            }
            .pickerStyle(.segmented)
            .uiID("sync.applyTo", text: model.optionsAll ? "all" : "this")
        }
        .padding(14)
        .frame(width: 380)
    }
}

/// The switches of a dump, and the flags the user added.
struct DumpOptionsForm: View {
    @Binding var options: SyncOptions
    let family: DumpFamily

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if family == .postgres {
                Toggle("Compression", isOn: $options.compresses).help("Makes the dump file smaller").uiID("dump.compress", text: options.compresses ? "on" : "off")
            } else {
                Picker("Locking", selection: $options.locksTables) {
                    Text("No locks").tag(false)
                    Text("Lock tables").tag(true)
                }
                .fixedSize()
                .help("No locks reads one consistent snapshot, for InnoDB tables. Lock tables is for MyISAM.")
                .uiID("dump.locking", text: options.locksTables ? "lock" : "none")
                Toggle("Routines and triggers", isOn: $options.routines).uiID("dump.routines", text: options.routines ? "on" : "off")
                Toggle("Events", isOn: $options.events).uiID("dump.events", text: options.events ? "on" : "off")
                Toggle("Binary columns as hex", isOn: $options.hexBinary).uiID("dump.hex", text: options.hexBinary ? "on" : "off")
            }
            ForEach(options.flags, id: \.self) { flag in
                HStack {
                    Text(flag).font(.system(.callout, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button { options.flags.removeAll { $0 == flag } } label: { Image(systemName: "xmark") }
                        .buttonStyle(.plain).help("Remove").accessibilityLabel("Remove \(flag)").uiID("dump.remove.\(flag)")
                }
            }
        }
        .toggleStyle(.checkbox)
    }
}
