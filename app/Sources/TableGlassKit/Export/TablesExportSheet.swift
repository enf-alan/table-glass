import AppKit
import SwiftUI

/// The export window for several tables.
struct TablesExportSheet: View {
    @Bindable var model: TablesExportModel
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Export tables")
                .font(.headline)
                .uiID("exportTables.title")
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Items").font(.callout)
                        Text("\(model.tickedCount) of \(model.items.count)").font(.callout).foregroundStyle(.secondary).monospacedDigit()
                            .uiID("exportTables.count", text: "\(model.tickedCount) of \(model.items.count)")
                        Spacer()
                        Button("All") { model.setAll(true) }.controlSize(.small).uiID("exportTables.all")
                        Button("None") { model.setAll(false) }.controlSize(.small).uiID("exportTables.none")
                    }
                    if showsParts {
                        HStack(spacing: 0) {
                            Text("Syntax includes:").foregroundStyle(.secondary)
                            Spacer()
                            heading("Structure", \.structure)
                            heading("Drop", \.drop)
                            heading("Data", \.data)
                        }
                        .font(.caption)
                        .padding(.horizontal, 8)
                    }
                    ScrollView {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(Array(model.items.indices), id: \.self) { index in
                                HStack(spacing: 0) {
                                    Toggle(model.items[index].name, isOn: $model.items[index].isOn)
                                        .toggleStyle(.checkbox)
                                        .lineLimit(1)
                                        .help(model.items[index].name)
                                        .uiID("exportTables.item.\(model.items[index].name)", text: model.items[index].isOn ? "on" : "off")
                                    Spacer(minLength: 6)
                                    if showsParts {
                                        part("structure", index, $model.items[index].structure)
                                        part("drop", index, $model.items[index].drop)
                                        part("data", index, $model.items[index].data)
                                    }
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                    }
                    .frame(height: 240)
                    .background(RoundedRectangle(cornerRadius: 6).stroke(.quaternary))
                }
                .frame(maxWidth: .infinity)
                .disabled(model.isRunning)
                ExportFormatView(options: $model.options, formats: ExportOptions.Format.allCases)
                    .frame(width: 300)
                    .disabled(model.isRunning)
            }
            if let problem = model.problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .uiID("exportTables.problem", text: problem)
            }
            if let result = model.result {
                Label(result, systemImage: "checkmark.circle.fill")
                    .font(.callout)
                    .foregroundStyle(.green)
                    .fixedSize(horizontal: false, vertical: true)
                    .uiID("exportTables.result", text: result)
            }
            HStack {
                if model.isRunning {
                    ProgressView().controlSize(.small)
                    Text("\(model.current): \(model.written.formatted()) rows, \(model.tablesDone) of \(model.tickedCount) tables")
                        .font(.callout).monospacedDigit().foregroundStyle(.secondary)
                    Button("Stop") { model.cancel() }.uiID("exportTables.stop")
                } else {
                    Text(filesText).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                        .uiID("exportTables.files", text: filesText)
                    Button("Customize") { model.customizeName() }.controlSize(.small).uiID("exportTables.customize")
                }
                Spacer()
                if model.result != nil {
                    if AppSettings.shared.offersFolder { Button("Open containing folder") { model.openFolder() }.uiID("exportTables.openFolder") }
                    Button("Done", action: close).keyboardShortcut(.defaultAction).uiID("exportTables.done")
                } else {
                    Button("Cancel") {
                        model.cancel()
                        close()
                    }
                    .keyboardShortcut(.cancelAction)
                    .uiID("exportTables.cancel")
                    Button("Export...") { export() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(model.isRunning)
                        .uiID("exportTables.export")
                }
            }
        }
        .padding(18)
        .frame(width: 720)
        .sheet(item: $model.nameEditor) { editor in FileNameSheet(model: editor) { model.finishName($0) } }
    }

    private var showsParts: Bool { model.options.format == .sql && model.offersStructure }

    private func part(_ name: String, _ index: Int, _ value: Binding<Bool>) -> some View {
        Toggle(name, isOn: value)
            .toggleStyle(.checkbox)
            .labelsHidden()
            .frame(width: 62)
            .disabled(!model.items[index].isOn)
            .uiID("exportTables.\(name).\(model.items[index].name)", text: value.wrappedValue ? "on" : "off")
    }

    /// A click on a column's title ticks it for every item, or clears it when all are ticked.
    private func heading(_ title: String, _ part: WritableKeyPath<TablesExportModel.Item, Bool>) -> some View {
        Button(title) { model.setAll(part, !model.items.allSatisfy { $0[keyPath: part] }) }
            .buttonStyle(.plain)
            .frame(width: 62)
            .help("\(title) for every item, or for none")
            .uiID("exportTables.all.\(title)")
    }

    private var filesText: String {
        let names = model.fileNames
        switch names.count {
        case 0: return "No table selected"
        case 1: return "File name: \(names[0])"
        default: return "\(names.count) files: \(names.prefix(3).joined(separator: ", "))\(names.count > 3 ? ", ..." : "")"
        }
    }

    private func export() {
        guard model.check() else { return }
        Task {
            guard let folder = await chooseFolder() else { return }
            await model.run(to: folder)
        }
    }

    private func chooseFolder() async -> URL? {
        #if DEBUG
        if let url = DebugDriver.panelURL() {
            return url
        }
        #endif
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Export"
        panel.message = "Choose the folder for the exported files"
        return await panel.begin() == .OK ? panel.url : nil
    }
}
