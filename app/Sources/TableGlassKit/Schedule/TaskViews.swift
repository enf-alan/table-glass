import AppKit
import SwiftUI

/// The scheduled tasks, in the place of the connection list.
struct TaskListView: View {
    @Bindable var model: TaskListModel
    @Bindable var settings: AppSettings
    let style: AppStyle

    var body: some View {
        let approving = model.center.approving
        VStack(spacing: 0) {
            HStack {
                Text("Backups").font(.headline).padding(.leading, 4)
                Spacer()
                Button { model.showHistory() } label: { Image(systemName: "list.bullet.clipboard").frame(width: 20, height: 20) }
                    .help("Schedule Task History...").accessibilityLabel("Schedule Task History").uiID("tasks.history")
                Button { model.edit(nil) } label: { Image(systemName: "plus").frame(width: 20, height: 20) }
                    .help("New Schedule").accessibilityLabel("New Schedule").uiID("tasks.add")
            }
            .buttonStyle(.glass)
            .tint(nil)
            .foregroundStyle(style.foreground.color)
            .padding(.horizontal, 14).padding(.top, 14).padding(.bottom, 8)
            if let problem = model.center.problem {
                Text(problem).font(.callout).foregroundStyle(.red).textSelection(.enabled).padding(14).uiID("tasks.problem", text: problem)
            }
            if model.center.tasks.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "clock.arrow.circlepath").font(.system(size: 40, weight: .light)).foregroundStyle(style.secondary)
                    Text("No schedules yet").font(.title3.weight(.semibold))
                    Text("A schedule backs up a database, or copies it to another one, again and again.").multilineTextAlignment(.center).foregroundStyle(style.secondary)
                    Button("New Schedule") { model.edit(nil) }.buttonStyle(.glass).uiID("tasks.new")
                }
                .padding(30)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(spacing: 4) { ForEach(model.center.tasks) { row($0) } }.padding(.horizontal, 10)
                }
                .frame(maxHeight: .infinity)
            }
            Divider().padding(.horizontal, 14)
            Toggle("Auto start TableGlass for scheduled tasks", isOn: $settings.startsForTasks)
                .toggleStyle(.checkbox)
                .font(.callout)
                .help("Off: tasks run while TableGlass is open, and one that was missed runs when it opens. On: macOS starts TableGlass in the background when a task is due.")
                .uiID("tasks.autostart", text: settings.startsForTasks ? "on" : "off")
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 18).padding(.vertical, 10)
        }
        .sheet(item: $model.form) { TaskForm(model: $0) { model.form = nil } }
        .sheet(item: Binding(get: { approving }, set: { model.center.approving = $0 })) { TaskApproval(asked: $0, center: model.center) }
        .sheet(item: $model.viewing) { run in TaskLog(run: run, center: model.center) { model.viewing = nil } }
        .alert("Delete this schedule?", isPresented: Binding(get: { model.deleting != nil }, set: { if !$0 { model.deleting = nil } }), presenting: model.deleting) { task in
            Button("Delete", role: .destructive) { model.center.delete(task.id) }
            Button("Cancel", role: .cancel) {}
        } message: { task in
            Text("\(task.name)\n\(task.rhythm.summary())\n\(ends(task))\n\nIts history and logs are deleted too." + (task.made.isEmpty ? "" : " The backups it made stay (\(task.made.count == 1 ? "1 file" : "\(task.made.count) files"))."))
        }
    }

    private func ends(_ task: ScheduledTask) -> String {
        let ends = model.center.connection(of: task)
        let from = ends.from?.title ?? task.fromFolder.map { ($0 as NSString).lastPathComponent } ?? "?"
        let to = ends.to?.title ?? task.toFolder.map { ($0 as NSString).lastPathComponent } ?? "?"
        let into = task.isSync && task.databases.count == 1 && !task.targetDatabase.isEmpty ? " (\(task.targetDatabase))" : ""
        return "\(from)\(task.databases.isEmpty ? "" : " (\(task.databases.joined(separator: ", ")))") → \(to)\(into)"
    }

    private func row(_ task: ScheduledTask) -> some View {
        let running = model.center.isRunning(task.id), attention = running ? nil : model.center.attention(task)
        return HStack(spacing: 10) {
            Image(systemName: task.isSync ? "arrow.triangle.2.circlepath" : "externaldrive.badge.timemachine").frame(width: 24).foregroundStyle(style.accent.color)
            VStack(alignment: .leading, spacing: 2) {
                Text(task.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                Text("\(task.rhythm.summary())  ·  \(ends(task))").font(.caption).foregroundStyle(style.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 4)
            if model.center.needsApproval(task) {
                Button("Approve...") { Task { await model.center.approve(task.id) } }.controlSize(.small).uiID("tasks.approve.\(task.name)")
            }
            if let attention {
                Button {
                    if let run = model.center.lastRun(task.id), run.outcome != .worked { model.viewing = run } else { model.edit(task) }
                } label: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
                    .buttonStyle(.plain).help(attention).accessibilityLabel(attention).uiID("tasks.attention.\(task.name)", text: attention)
            }
            Button {
                if running { model.center.stop(task.id) } else { model.center.run(task.id) }
            } label: { Image(systemName: running ? "stop.fill" : "play.fill").frame(width: 18, height: 18) }
                .buttonStyle(.borderless).help(running ? "Stop" : "Run Now").accessibilityLabel(running ? "Stop" : "Run Now")
                .uiID("tasks.run.\(task.name)", text: running ? "running" : "idle")
            Toggle("On", isOn: Binding(get: { task.isOn }, set: { model.center.turn(task.id, on: $0) }))
                .labelsHidden().toggleStyle(.switch).controlSize(.mini).help(task.isOn ? "Turn off" : "Turn on").uiID("tasks.switch.\(task.name)", text: task.isOn ? "on" : "off")
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { model.edit(task) }
        .contextMenu {
            Button(running ? "Stop" : "Run Now") { if running { model.center.stop(task.id) } else { model.center.run(task.id) } }
            Button(task.isOn ? "Turn Off" : "Turn On") { model.center.turn(task.id, on: !task.isOn) }
            if let run = model.center.runs.first(where: { $0.task == task.id }) { Button("Log") { model.viewing = run } }
            Divider()
            Button("Edit...") { model.edit(task) }
            Button("Duplicate") { model.center.duplicate(task.id) }
            if let folder = task.toFolder ?? task.fromFolder {
                Button("Reveal in Finder") {
                    let last = task.made.last { FileManager.default.fileExists(atPath: $0) }
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: last ?? folder)])
                }
            }
            Divider()
            Button("Delete...", role: .destructive) { model.deleting = task }
        }
        .uiID("tasks.row.\(task.name)", text: "\(task.rhythm.summary()) | \(ends(task))")
    }
}

/// One schedule.
struct TaskForm: View {
    @Bindable var model: TaskFormModel
    let cancel: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("Name", text: $model.task.name, prompt: Text("Nightly backup")).uiID("task.name")
                    when
                }
                Section("From") { from }
                Section("To") { to }
                if !model.task.isSync { Section("Scripts") { scripts } }
                Section {
                    Toggle(model.task.isSync ? "Notify when a sync works" : "Notify when a backup works", isOn: $model.task.notifies).uiID("task.notifies", text: model.task.notifies ? "on" : "off")
                } footer: { Text("A run that fails or is skipped always sends a notification.").font(.caption).foregroundStyle(.secondary) }
            }
            .formStyle(.grouped)
            HStack {
                if let problem = model.problem { Text(problem).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true).uiID("task.problem", text: problem) }
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction).uiID("task.cancel")
                Button(model.isNew ? "Create" : "Save") { model.save() }.keyboardShortcut(.defaultAction).uiID("task.save")
            }
            .padding(14)
        }
        .frame(width: 560, height: 500)
        .sheet(item: $model.nameEditor) { editor in
            FileNameSheet(model: editor) { if let pattern = $0 { model.task.pattern = pattern }; model.nameEditor = nil }
        }
    }

    // MARK: When

    @ViewBuilder
    private var when: some View {
        Picker("Repeat", selection: $model.task.rhythm.kind) { ForEach(TaskRepeat.Kind.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
            .uiID("task.repeat", text: model.task.rhythm.kind.rawValue)
        let rhythm = model.task.rhythm
        switch rhythm.kind {
        case .manually: EmptyView()
        case .hourly:
            Stepper("At minute \(rhythm.minute)", value: $model.task.rhythm.minute, in: 0...59, step: 5).uiID("task.minute", text: "\(rhythm.minute)")
        default:
            if rhythm.kind == .once { DatePicker("Date", selection: $model.task.rhythm.date, displayedComponents: .date).uiID("task.date") }
            if rhythm.kind == .weekly {
                LabeledContent("Days") {
                    HStack(spacing: 4) {
                        ForEach(1...7, id: \.self) { day in
                            let on = rhythm.weekdays.contains(day), name = Calendar.current.shortWeekdaySymbols[day - 1]
                            Button(name) { if on { model.task.rhythm.weekdays.remove(day) } else { model.task.rhythm.weekdays.insert(day) } }
                                .buttonStyle(.bordered).controlSize(.small).tint(on ? .accentColor : nil).uiID("task.day.\(day)", text: on ? "on" : "off")
                        }
                    }
                }
            }
            if rhythm.kind == .monthly {
                Stepper(rhythm.day > 28 ? "On day \(rhythm.day), or the last day of a shorter month" : "On day \(rhythm.day)", value: $model.task.rhythm.day, in: 1...31).uiID("task.monthDay", text: "\(rhythm.day)")
            }
            DatePicker("Time", selection: time, displayedComponents: .hourAndMinute).uiID("task.time", text: "\(rhythm.hour):\(rhythm.minute)")
        }
    }

    private var time: Binding<Date> {
        Binding(
            get: { Calendar.current.date(bySettingHour: model.task.rhythm.hour, minute: model.task.rhythm.minute, second: 0, of: Date()) ?? Date() },
            set: {
                let parts = Calendar.current.dateComponents([.hour, .minute], from: $0)
                model.task.rhythm.hour = parts.hour ?? 0
                model.task.rhythm.minute = parts.minute ?? 0
            }
        )
    }

    // MARK: Ends

    private static let folder = "folder"
    private func end(_ connection: UUID?, _ folder: String?) -> String { connection?.uuidString ?? (folder == nil ? "" : Self.folder) }
    private func short(_ path: String) -> String { (path as NSString).abbreviatingWithTildeInPath }

    private func picker(_ title: String, _ id: String, value: String, choices: [SavedConnection], pick: @escaping (UUID) -> Void, choose: @escaping () -> Void) -> some View {
        Picker(title, selection: Binding(get: { value }, set: { new in
            if let id = UUID(uuidString: new) { pick(id) } else if new == Self.folder { choose() }
        })) {
            if value.isEmpty { Text("Choose...").tag("") }
            ForEach(choices) { Text($0.title).tag($0.id.uuidString) }
            Divider()
            Text(id == "task.from" ? "A folder of dump files..." : "A folder...").tag(Self.folder)
        }
        .uiID(id, text: value)
    }
    private func chooseFolder(_ use: @escaping (URL) -> Void) {
        Task { if let chosen = await SyncWindowController.chooseFolder(orFiles: false) { use(chosen.folder) } }
    }
    private func folderRow(_ path: String, _ id: String, _ use: @escaping (URL) -> Void) -> some View {
        LabeledContent("Folder") {
            Text(short(path)).lineLimit(1).truncationMode(.head).help(path)
            Button("Change...") { chooseFolder(use) }.controlSize(.small).uiID("\(id).change")
        }
        .uiID("\(id).folder", text: path)
    }

    @ViewBuilder
    private var from: some View {
        picker("Copy", "task.from", value: end(model.task.fromConnection, model.task.fromFolder), choices: model.choices(model.to)) { id in Task { await model.pickFrom(id) } } choose: { chooseFolder { model.pickFrom(folder: $0) } }
        if let folder = model.task.fromFolder {
            folderRow(folder, "task.from") { model.pickFrom(folder: $0) }
            Text("Each run restores the newest file of each name, and never the same file twice.").font(.caption).foregroundStyle(.secondary)
        } else if model.from != nil {
            if model.isLoading { ProgressView().controlSize(.small) }
            if let problem = model.loadProblem { Text(problem).foregroundStyle(.red).uiID("task.loadProblem", text: problem) }
            ForEach(Array(Set(model.databases + model.task.databases)).sorted(), id: \.self) { name in
                let on = model.task.databases.contains(name)
                Toggle(isOn: Binding(get: { on }, set: { _ in model.toggle(name) })) {
                    HStack {
                        Text(name)
                        if on, let tables = model.task.tables[name] { Text("\(tables.count) tables").font(.caption).foregroundStyle(.secondary) }
                    }
                }
                .toggleStyle(.checkbox)
                .uiID("task.database.\(name)", text: on ? "on" : "off")
            }
            Button("Advanced...") { model.showsOptions = true }.controlSize(.small).uiID("task.advanced")
                .popover(isPresented: $model.showsOptions, arrowEdge: .trailing) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Dump options").font(.headline)
                        DumpOptionsForm(options: $model.task.options, family: model.task.family)
                    }
                    .padding(14).frame(width: 320)
                }
        }
    }

    @ViewBuilder
    private var to: some View {
        picker("Save to", "task.to", value: end(model.task.toConnection, model.task.toFolder), choices: model.choices(model.from)) { model.pickTo($0) } choose: { chooseFolder { model.pickTo(folder: $0) } }
        if let folder = model.task.toFolder {
            folderRow(folder, "task.to") { model.pickTo(folder: $0) }
            LabeledContent("File name") {
                Text(SyncJob.fileName(model.task.pattern, model.task.family, gzip: model.task.gzip)).lineLimit(1).truncationMode(.middle)
                Button("Edit name...") { model.editPattern() }.controlSize(.small).uiID("task.pattern")
            }
            Picker("Keep the last", selection: $model.task.keepLast) {
                Text("All files").tag(0)
                ForEach([1, 3, 5, 7, 14, 30, 60, 90], id: \.self) { Text($0 == 1 ? "1 file" : "\($0) files").tag($0) }
            }
            .help("Of each database. Only files this schedule made are removed.")
            .uiID("task.keep", text: "\(model.task.keepLast)")
            if model.task.family == .mysql { Toggle("Compress with gzip", isOn: $model.task.gzip).uiID("task.gzip", text: model.task.gzip ? "on" : "off") }
        } else if model.to != nil {
            if model.task.databases.count < 2 {
                TextField("Database", text: $model.task.targetDatabase, prompt: Text(model.task.databases.first ?? "The name of the file")).uiID("task.target")
            } else {
                LabeledContent("Database", value: "Each to the one of the same name")
            }
            Toggle("Create the database when it's missing", isOn: $model.task.createsMissing).uiID("task.creates", text: model.task.createsMissing ? "on" : "off")
            Text("Tables of the same name are replaced on every run. You approve that once, after saving.").font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: Scripts

    @ViewBuilder
    private var scripts: some View {
        script("Before backup", $model.task.before, "task.before")
        script("After backup", $model.task.after, "task.after")
        if !model.task.after.isEmpty {
            Picker("Run the after script", selection: $model.task.afterOnlyWhenWorked) {
                Text("Always").tag(false)
                Text("Only when the backup worked").tag(true)
            }
            .uiID("task.afterWhen", text: model.task.afterOnlyWhenWorked ? "worked" : "always")
        }
        if !model.task.before.isEmpty || !model.task.after.isEmpty {
            LabeledContent("Timeout") {
                TextField("", value: $model.task.timeout, format: .number.grouping(.never)).labelsHidden().frame(width: 70).multilineTextAlignment(.trailing).uiID("task.timeout", text: "\(model.task.timeout)")
                Text("seconds")
            }
            Button("Test") { Task { await model.testScripts() } }.controlSize(.small).help("Runs both scripts now, without a backup").uiID("task.test")
            if let test = model.test { Text(test).font(.system(.caption, design: .monospaced)).textSelection(.enabled).uiID("task.testResult", text: test) }
        }
        VStack(alignment: .leading, spacing: 2) {
            Text("The scripts are run by zsh and can read:")
            ForEach(TaskRunner.variables, id: \.name) { Text("$\($0.name)  \($0.about)") }
        }
        .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
    }

    private func script(_ title: String, _ text: Binding<String>, _ id: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
            TextField(title, text: text, prompt: Text("Nothing"), axis: .vertical).labelsHidden().lineLimit(1...6).font(.system(.callout, design: .monospaced)).uiID(id)
        }
    }
}

/// "Approve...": what a task may replace.
struct TaskApproval: View {
    @Bindable var asked: TaskCenter.Approving
    let center: TaskCenter

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Let \"\(asked.task.name)\" run by itself?").font(.headline)
            Text(asked.task.isSync
                ? "On every run (\(asked.task.rhythm.summary())) it replaces the tables below without asking. When it would replace others, it stops and asks you again."
                : "It reads \(asked.task.databases.joined(separator: ", ")) of a connection in Safe Mode on every run (\(asked.task.rhythm.summary())), without asking.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if asked.isReading { HStack { ProgressView().controlSize(.small); Text("Reading both sides...").foregroundStyle(.secondary) } }
            if let plan = asked.plan {
                ScrollView { SyncPlanLines(plan: plan, isFolder: false).frame(maxWidth: .infinity, alignment: .leading) }.frame(height: 240)
            }
            if let guarded = asked.guarded {
                SecureField("Password of \(guarded.title) (Safe Mode)", text: $asked.password).textFieldStyle(.roundedBorder).onSubmit { center.finishApproval() }.uiID("approve.password")
            }
            if let problem = asked.problem { Text(problem).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true).uiID("approve.problem", text: problem) }
            HStack {
                Spacer()
                Button("Cancel") { center.approving = nil }.keyboardShortcut(.cancelAction).uiID("approve.cancel")
                Button("Approve") { center.finishApproval() }.keyboardShortcut(.defaultAction)
                    .disabled(asked.isReading || asked.plan?.isBlocked == true || (asked.problem != nil && asked.guarded == nil)).uiID("approve.ok")
            }
        }
        .padding(18)
        .frame(width: 520)
    }
}

/// The log of one run.
struct TaskLog: View {
    let run: TaskRun
    let center: TaskCenter
    let close: () -> Void

    var body: some View {
        let now = center.runs.first { $0.id == run.id } ?? run
        let log = center.log(run.id)
        VStack(alignment: .leading, spacing: 10) {
            Text(now.name).font(.headline)
            Text("\(now.outcome.rawValue) · \(now.started.formatted(date: .abbreviated, time: .standard)) · \(now.byHand ? "Run by hand" : "Run by the clock")").font(.callout).foregroundStyle(.secondary)
            if !now.text.isEmpty { Text(now.text).foregroundStyle(now.outcome == .worked ? Color.primary : .red).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
            ScrollView {
                Text(log.isEmpty ? "The log is empty." : log).font(.system(.caption, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(8)
            }
            .frame(height: 260)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
            .uiID("taskLog.text", text: String(log.suffix(3000)))
            HStack {
                if now.files.contains(where: { FileManager.default.fileExists(atPath: $0) }) {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(now.files.map { URL(fileURLWithPath: $0) }) }.uiID("taskLog.reveal")
                }
                Spacer()
                Button("Close", action: close).keyboardShortcut(.defaultAction).uiID("taskLog.close")
            }
        }
        .padding(18)
        .frame(width: 600)
    }
}

/// "Schedule Task History": every run of every task.
@MainActor @Observable
final class TaskHistoryModel {
    let center: TaskCenter
    var selection: UUID?
    var viewing: TaskRun?
    init(center: TaskCenter) { self.center = center }
}

struct TaskHistoryView: View {
    @Bindable var model: TaskHistoryModel

    var body: some View {
        Table(model.center.runs, selection: $model.selection) {
            TableColumn("Task") { run in Text(run.name).lineLimit(1) }.width(min: 100, ideal: 180)
            TableColumn("Started") { run in
                TimelineView(.everyMinute) { _ in Text(run.started, format: .relative(presentation: .numeric)) }.help(run.started.formatted(date: .abbreviated, time: .standard))
            }.width(min: 80, ideal: 100)
            TableColumn("Took") { run in Text(run.ended.map { String(format: "%.1f s", $0.timeIntervalSince(run.started)) } ?? "").monospacedDigit() }.width(min: 50, ideal: 60)
            TableColumn("Result") { run in
                Label(run.outcome.rawValue, systemImage: run.outcome == .worked ? "checkmark.circle.fill" : run.outcome == .running ? "circle.dotted" : "exclamationmark.triangle.fill")
                    .foregroundStyle(run.outcome == .worked ? Color.green : run.outcome == .running ? .secondary : .orange)
            }.width(min: 80, ideal: 90)
            TableColumn("Details") { run in Text(run.text).lineLimit(1).truncationMode(.tail).help(run.text) }.width(min: 160, ideal: 360)
        }
        .contextMenu(forSelectionType: UUID.self) { ids in
            if let run = model.center.runs.first(where: { ids.contains($0.id) }) { Button("Log") { model.viewing = run } }
        } primaryAction: { ids in model.viewing = model.center.runs.first { ids.contains($0.id) } }
        .overlay { if model.center.runs.isEmpty { Text("No task has run yet").foregroundStyle(.secondary) } }
        .uiID("history.table", text: model.center.runs.map { "\($0.name)|\($0.outcome.rawValue)|\($0.text)" }.joined(separator: "\n"))
        .sheet(item: $model.viewing) { run in TaskLog(run: run, center: model.center) { model.viewing = nil } }
    }
}

final class TaskHistoryWindowController: NSWindowController {
    let model: TaskHistoryModel
    init(center: TaskCenter) {
        model = TaskHistoryModel(center: center)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 820, height: 440), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Schedule Task History"
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 560, height: 260)
        super.init(window: window)
        let host = NSHostingController(rootView: TaskHistoryView(model: model))
        host.sizingOptions = []
        window.contentViewController = host
        window.setContentSize(NSSize(width: 820, height: 440))
        window.center()
        #if DEBUG
        if DebugDriver.keepsWindowsHidden { window.level = DebugDriver.hiddenLevel }
        #endif
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("TaskHistoryWindowController is created in code") }
}
