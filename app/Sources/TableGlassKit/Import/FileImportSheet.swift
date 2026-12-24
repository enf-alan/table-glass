import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Asks for the file of an import. `nil` when the panel is cancelled.
@MainActor
enum ImportPanel {
    static func choose(types: [String], message: String) async -> URL? {
        #if DEBUG
        if let url = DebugDriver.panelURL() {
            return url
        }
        #endif
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = types.compactMap { UTType(filenameExtension: $0) }
        panel.allowsOtherFileTypes = true
        panel.prompt = "Import"
        panel.message = message
        return await panel.begin() == .OK ? panel.url : nil
    }
}

/// The import wizard of a CSV or JSON file.
struct FileImportSheet: View {
    @Bindable var model: FileImportModel
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(model.title)
                .font(.headline)
                .lineLimit(1)
                .truncationMode(.middle)
                .uiID("import.title", text: model.title)
            HStack(alignment: .top, spacing: 16) {
                options.frame(width: 300, alignment: .leading)
                mapping.frame(maxWidth: .infinity)
            }
            .disabled(model.isRunning || model.result != nil)
            previewGrid
            if let problem = model.problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .uiID("import.problem", text: problem)
            }
            if let result = model.result {
                Label(result, systemImage: "checkmark.circle.fill")
                    .font(.callout)
                    .foregroundStyle(.green)
                    .uiID("import.result", text: result)
            }
            HStack {
                if model.isRunning {
                    ProgressView().controlSize(.small)
                    Text("\(model.imported.formatted()) rows imported")
                        .font(.callout).monospacedDigit().foregroundStyle(.secondary)
                    Button("Stop") { model.cancel() }.uiID("import.stop")
                }
                Spacer()
                if model.result != nil {
                    Button("Done", action: close).keyboardShortcut(.defaultAction).uiID("import.done")
                } else {
                    Button("Cancel") {
                        model.cancel()
                        close()
                    }
                    .keyboardShortcut(.cancelAction)
                    .uiID("import.cancel")
                    Button("Import") { Task { await model.run() } }
                        .keyboardShortcut(.defaultAction)
                        .disabled(model.isRunning)
                        .uiID("import.import")
                }
            }
        }
        .padding(18)
        .frame(width: 780)
    }

    private var options: some View {
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
            GridRow {
                Text("Table")
                if model.createsTable {
                    TextField("", text: $model.newTableName, prompt: Text("Name of the new table"))
                        .textFieldStyle(.roundedBorder)
                        .uiID("import.newTable")
                } else {
                    Picker("Table", selection: $model.table) {
                        if model.table.isEmpty { Text("Choose a table").tag("") }
                        ForEach(model.tables, id: \.self) { Text($0).tag($0) }
                    }
                    .labelsHidden()
                    .uiID("import.table", text: model.table)
                }
            }
            GridRow {
                Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                Toggle("Create new table", isOn: $model.createsTable)
                    .disabled(!model.canCreateTable || model.isRunning)
                    .help("Make a table from the file's columns and put the rows in it")
                    .uiID("import.create", text: model.createsTable ? "on" : "off")
            }
            if model.createsTable {
                GridRow {
                    Text("Types")
                    Picker("Types", selection: $model.newTypes) {
                        ForEach(FileImportModel.NewTypes.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .labelsHidden()
                    .uiID("import.newTypes", text: model.newTypes.rawValue)
                }
            }
            if model.kind == .csv {
            GridRow {
                Text("Delimiter")
                HStack(spacing: 6) {
                    Picker("Delimiter", selection: $model.delimiter) {
                        ForEach(FileImportModel.Delimiter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .labelsHidden()
                    .uiID("import.delimiter", text: model.delimiter.rawValue)
                    if model.delimiter == .custom {
                        TextField("", text: $model.customDelimiter).frame(width: 40).uiID("import.customDelimiter")
                    }
                }
            }
            GridRow {
                Text("Quote")
                HStack(spacing: 6) {
                    Picker("Quote", selection: $model.quote) {
                        ForEach(FileImportModel.Quote.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .labelsHidden()
                    .uiID("import.quote", text: model.quote.rawValue)
                    if model.quote == .custom {
                        TextField("", text: $model.customQuote).frame(width: 40).uiID("import.customQuote")
                    }
                }
            }
            }
            GridRow {
                Text("Encoding")
                Picker("Encoding", selection: $model.encoding) {
                    ForEach(FileImportModel.Encoding.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden()
                .uiID("import.encoding", text: model.encoding.rawValue)
            }
            if model.kind == .csv {
                GridRow {
                    Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                    Toggle("First line is header", isOn: $model.firstLineIsHeader)
                        .uiID("import.header", text: model.firstLineIsHeader ? "on" : "off")
                }
            }
            GridRow {
                Text("Insert option")
                Picker("Insert option", selection: $model.insertOption) {
                    Text(FileImportModel.InsertOption.stop.rawValue).tag(FileImportModel.InsertOption.stop)
                    Divider()
                    Text(FileImportModel.InsertOption.replace.rawValue).tag(FileImportModel.InsertOption.replace)
                    Text(FileImportModel.InsertOption.update.rawValue).tag(FileImportModel.InsertOption.update)
                }
                .labelsHidden()
                // A new table has no row that could be there already.
                .disabled(model.createsTable)
                .help("What happens to a row whose primary key is already in the table: stop, delete it and insert the file's row, or update it with the file's values")
                .uiID("import.insertOption", text: model.insertOption.rawValue)
            }
        }
    }

    private var mapping: some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker("Matching", selection: $model.matching) {
                ForEach(CSVMatching.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .labelsHidden()
            .disabled(model.createsTable)
            .uiID("import.matching", text: model.matching.rawValue)
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(model.fileColumns.indices), id: \.self) { index in
                        HStack(spacing: 8) {
                            Text(model.fileColumns[index])
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .frame(width: 170, alignment: .leading)
                            Image(systemName: "arrow.right").foregroundStyle(.secondary).font(.caption)
                            if model.createsTable {
                                let names = model.newColumnNames
                                let shown = "\(index < names.count ? names[index] : "")  \(index < model.newColumnKinds.count ? model.newColumnKinds[index].type(for: model.driverForTypes) : "")"
                                Text(shown)
                                    .lineLimit(1)
                                    .foregroundStyle(.secondary)
                                    .uiID("import.newColumn.\(index)", text: shown)
                            } else {
                            Picker("", selection: Binding(
                                get: { index < model.targets.count ? (model.targets[index] ?? FileImportModel.skip) : FileImportModel.skip },
                                set: { model.setTarget($0 == FileImportModel.skip ? nil : $0, for: index) }
                            )) {
                                Text(FileImportModel.skip).tag(FileImportModel.skip)
                                Divider()
                                ForEach(model.choices(for: index), id: \.self) { Text($0).tag($0) }
                            }
                            .labelsHidden()
                            .uiID("import.target.\(index)", text: index < model.targets.count ? (model.targets[index] ?? FileImportModel.skip) : "")
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
            }
            .frame(height: 176)
            .background(RoundedRectangle(cornerRadius: 6).stroke(.quaternary))
            Text(model.matchText)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .uiID("import.status", text: model.matchText)
        }
    }

    private var previewGrid: some View {
        VStack(alignment: .leading, spacing: 4) {
            let count = model.preview.count
            let previewText = count == 0 ? "No rows to preview" : "Preview of the first \(count) row\(count == 1 ? "" : "s")"
            Text(previewText)
                .font(.callout)
                .foregroundStyle(.secondary)
                .uiID("import.preview", text: previewText)
            ScrollView([.horizontal, .vertical]) {
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 3) {
                    GridRow {
                        ForEach(Array(model.fileColumns.indices), id: \.self) { index in
                            Text(model.fileColumns[index]).font(.callout.weight(.semibold)).lineLimit(1)
                        }
                    }
                    Divider()
                    ForEach(Array(model.preview.indices), id: \.self) { row in
                        GridRow {
                            ForEach(Array(model.fileColumns.indices), id: \.self) { column in
                                cell(row < model.preview.count && column < model.preview[row].count ? model.preview[row][column] : .null)
                            }
                        }
                    }
                }
                .padding(8)
            }
            .defaultScrollAnchor(.topLeading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 150)
            .background(RoundedRectangle(cornerRadius: 6).stroke(.quaternary))
        }
    }

    private func cell(_ value: GridValue) -> some View {
        let shown = String(value.display.replacingOccurrences(of: "\n", with: " ").prefix(60))
        return Text(shown)
            .font(.callout)
            .foregroundStyle(value.isPlaceholder ? .tertiary : .primary)
            .lineLimit(1)
    }
}
