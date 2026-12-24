import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The export window of one table, filter result or page.
struct RowExportSheet: View {
    @Bindable var model: RowExportModel
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(model.title)
                .font(.headline)
                .uiID("export.title", text: model.title)
            if !model.conditions.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Conditions").font(.caption).foregroundStyle(.secondary)
                    Text(model.conditions.joined(separator: "\nAND "))
                        .font(.callout.monospaced())
                        .textSelection(.enabled)
                        .uiID("export.conditions", text: model.conditions.joined(separator: " AND "))
                }
            }
            HStack(alignment: .top, spacing: 16) {
                fields
                ExportFormatView(options: $model.options, formats: model.formats, sqlParts: model.offersStructure ? .all : .contentOnly)
                .frame(width: 300)
            }
            if let problem = model.problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .uiID("export.problem", text: problem)
            }
            if let result = model.result {
                Label(result, systemImage: "checkmark.circle.fill")
                    .font(.callout)
                    .foregroundStyle(.green)
                    .uiID("export.result", text: result)
            }
            HStack {
                if model.isRunning {
                    ProgressView().controlSize(.small)
                    Text("\(model.written.formatted()) rows").font(.callout).monospacedDigit().foregroundStyle(.secondary)
                    Button("Stop") { model.cancel() }.uiID("export.stop")
                } else {
                    FileNameLine(name: model.fileName, id: "export") { model.customizeName() }
                }
                Spacer()
                if model.result != nil {
                    if AppSettings.shared.offersFolder { Button("Open containing folder") { model.openFolder() }.uiID("export.openFolder") }
                    Button("Done", action: close).keyboardShortcut(.defaultAction).uiID("export.done")
                } else {
                    Button("Cancel") {
                        model.cancel()
                        close()
                    }
                    .keyboardShortcut(.cancelAction)
                    .uiID("export.cancel")
                    Button("Export...") { export() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(model.isRunning)
                        .uiID("export.export")
                }
            }
        }
        .padding(18)
        .frame(width: 640)
        .sheet(item: $model.nameEditor) { editor in FileNameSheet(model: editor) { model.finishName($0) } }
    }

    private var fields: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Select fields to export").font(.callout)
                Spacer()
                Button("All") { model.setAll(true) }.controlSize(.small).uiID("export.all")
                Button("None") { model.setAll(false) }.controlSize(.small).uiID("export.none")
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(model.fields.indices), id: \.self) { index in
                        Toggle(model.fields[index].name, isOn: $model.fields[index].isOn)
                            .toggleStyle(.checkbox)
                            .uiID("export.field.\(index + 1)", text: model.fields[index].isOn ? "on" : "off")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
            }
            .frame(height: 210)
            .background(RoundedRectangle(cornerRadius: 6).stroke(.quaternary))
        }
        .frame(maxWidth: .infinity)
    }

    private func export() {
        guard model.check() else { return }
        Task {
            guard let url = await chooseFile() else { return }
            await model.run(to: url)
        }
    }

    private func chooseFile() async -> URL? {
        #if DEBUG
        if let url = DebugDriver.panelURL() {
            return url
        }
        #endif
        let panel = NSSavePanel()
        panel.nameFieldStringValue = model.fileName
        if let ending = model.options.fileExtension.split(separator: ".").last, let type = UTType(filenameExtension: String(ending)) {
            panel.allowedContentTypes = [type]
        }
        return await panel.begin() == .OK ? panel.url : nil
    }
}

/// "File name:" with the name the pattern gives, and "Customize".
struct FileNameLine: View {
    let name: String
    let id: String
    let customize: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text("File name: \(name)").font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                .help(name)
                .uiID("\(id).fileName", text: name)
            Button("Customize", action: customize).controlSize(.small).uiID("\(id).customize")
        }
    }
}

/// The format tabs and each format's options, as both export windows show them.
struct ExportFormatView: View {
    @Binding var options: ExportOptions
    let formats: [ExportOptions.Format]
    /// What the SQL tab lets one choose; a list of tables has its own columns for it.
    enum SQLParts { case all, contentOnly, none }
    var sqlParts = SQLParts.none

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Format", selection: $options.format) {
                ForEach(formats, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .uiID("export.format", text: options.format.rawValue)
            switch options.format {
            case .csv: csvOptions
            case .json:
                Text("One array of objects, one object per row, with the field names as keys.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            case .sql:
                if sqlParts == .all {
                    Toggle("Drop table if exists", isOn: $options.includesDrop).uiID("export.drop", text: options.includesDrop ? "on" : "off")
                    Toggle("Include table structure", isOn: $options.includesStructure).uiID("export.structure", text: options.includesStructure ? "on" : "off")
                    Toggle("Include table content", isOn: $options.includesContent).uiID("export.content", text: options.includesContent ? "on" : "off")
                }
                Toggle("Compress the file using Gzip", isOn: $options.gzip).uiID("export.gzip", text: options.gzip ? "on" : "off")
                Text("One INSERT statement per row. A SQL export does not cover every feature of a database; use Backup for a full copy.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            case .excel:
                Text("An Excel workbook (.xlsx) with the field names in the first row. Each table is a sheet; NULL is an empty cell. Dates and very long numbers are written as text, so that Excel does not change them.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
    }

    private var csvOptions: some View {
        VStack(alignment: .leading, spacing: 8) {
            csvPopups
            Toggle("Convert NULL to EMPTY", isOn: $options.nullAsEmpty).uiID("export.nullAsEmpty")
            Toggle("Convert line break to space", isOn: $options.lineBreakToSpace).uiID("export.lineBreakToSpace")
            Toggle("Put field names in the first row", isOn: $options.header).uiID("export.header")
        }
    }

    private var csvPopups: some View {
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
            GridRow {
                Text("Delimiter")
                HStack {
                    Picker("Delimiter", selection: $options.delimiter) {
                        ForEach(ExportOptions.Delimiter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .labelsHidden()
                    .uiID("export.delimiter", text: options.delimiter.rawValue)
                    if options.delimiter == .custom {
                        TextField("Delimiter", text: $options.customDelimiter)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 50)
                            .uiID("export.customDelimiter")
                    }
                }
            }
            GridRow {
                Text("Quote")
                Picker("Quote", selection: $options.quote) {
                    ForEach(ExportOptions.Quote.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden()
                .uiID("export.quote", text: options.quote.rawValue)
            }
            GridRow {
                Text("Line break")
                Picker("Line break", selection: $options.lineBreak) {
                    ForEach(ExportOptions.LineBreak.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden()
                .uiID("export.lineBreak", text: options.lineBreak.rawValue)
            }
            GridRow {
                Text("Decimal")
                Picker("Decimal", selection: $options.decimal) {
                    ForEach(ExportOptions.Decimal.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden()
                .uiID("export.decimal", text: options.decimal.rawValue)
            }
        }
    }
}
