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
                    ScrollView {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(Array(model.items.indices), id: \.self) { index in
                                Toggle(model.items[index].name, isOn: $model.items[index].isOn)
                                    .toggleStyle(.checkbox)
                                    .uiID("exportTables.item.\(model.items[index].name)", text: model.items[index].isOn ? "on" : "off")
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
        .frame(width: 620)
    }

    private var filesText: String {
        let names = model.fileNames
        switch names.count {
        case 0: return "No table selected"
        case 1: return "File: \(names[0])"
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
