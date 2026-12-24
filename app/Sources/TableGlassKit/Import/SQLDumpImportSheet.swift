import SwiftUI

/// The window that runs a SQL file.
struct SQLDumpImportSheet: View {
    @Bindable var model: SQLDumpImportModel
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(model.title)
                .font(.headline)
                .lineLimit(1)
                .truncationMode(.middle)
                .uiID("dump.title", text: model.title)
            HStack(spacing: 10) {
                Text("Encoding")
                Picker("Encoding", selection: $model.encoding) {
                    ForEach(FileImportModel.Encoding.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                .uiID("dump.encoding", text: model.encoding.rawValue)
                Spacer()
                Text(previewCaption).font(.callout).foregroundStyle(.secondary)
            }
            .disabled(model.isRunning || model.result != nil)
            TextEditor(text: .constant(model.preview))
                .font(.system(size: 12, design: .monospaced))
                .scrollContentBackground(.hidden)
                .frame(height: 280)
                .background(RoundedRectangle(cornerRadius: 6).stroke(.quaternary))
                .uiID("dump.preview", text: String(model.preview.prefix(120)))
            Toggle("Ignore errors and continue", isOn: $model.ignoreErrors)
                .disabled(model.isRunning || model.result != nil)
                .uiID("dump.ignoreErrors", text: model.ignoreErrors ? "on" : "off")
            if let problem = model.problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .uiID("dump.problem", text: problem)
            }
            if let result = model.result {
                Label(result, systemImage: model.finishedWithErrors ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .font(.callout)
                    .foregroundStyle(model.finishedWithErrors ? .orange : .green)
                    .fixedSize(horizontal: false, vertical: true)
                    .uiID("dump.result", text: result)
            }
            if !model.errors.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(model.errors.enumerated()), id: \.offset) { _, line in
                        Text(line).font(.caption).foregroundStyle(.secondary).lineLimit(2).textSelection(.enabled)
                    }
                    if model.errorCount > model.errors.count {
                        Text("and \((model.errorCount - model.errors.count).formatted()) more").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .uiID("dump.errors", text: model.errors.joined(separator: " | "))
            }
            HStack {
                if model.isRunning {
                    ProgressView().controlSize(.small)
                    Text("\(model.done.formatted()) of \(model.total.formatted()) statements")
                        .font(.callout).monospacedDigit().foregroundStyle(.secondary)
                    Button("Stop") { model.cancel() }.uiID("dump.stop")
                }
                Spacer()
                if model.result != nil {
                    Button("Done", action: close).keyboardShortcut(.defaultAction).uiID("dump.done")
                } else {
                    Button("Cancel") {
                        model.cancel()
                        close()
                    }
                    .keyboardShortcut(.cancelAction)
                    .uiID("dump.cancel")
                    Button("Import") { Task { await model.run() } }
                        .keyboardShortcut(.defaultAction)
                        .disabled(model.isRunning)
                        .uiID("dump.import")
                }
            }
        }
        .padding(18)
        .frame(width: 720)
    }

    private var previewCaption: String {
        if model.preview.isEmpty { return "" }
        return model.previewIsWhole ? "The whole file" : "The first \(SQLDumpImportModel.previewLimit.formatted()) characters"
    }
}
