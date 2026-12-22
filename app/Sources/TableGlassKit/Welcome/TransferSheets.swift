import AppKit
import SwiftUI

struct ExportView: View {
    @Bindable var model: ExportModel
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(model.title)
                .font(.headline)
            Text(model.summary)
                .font(.callout)
                .foregroundStyle(.secondary)
                .uiID("export.summary")
            Toggle("Include databases password", isOn: $model.includeDatabasePasswords)
                .uiID("export.databasePasswords")
            Toggle("Include servers password", isOn: $model.includeServerPasswords)
                .uiID("export.serverPasswords")
            HStack {
                Text("Password")
                SecureField("Password", text: $model.password, prompt: Text("protects the file, optional"))
                    .textFieldStyle(.roundedBorder)
                    .labelsHidden()
                    .uiID("export.password")
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("SSH and SSL private keys are never put into the file, only the paths to them.")
                if model.includesPasswords, model.password.isEmpty {
                    Label("Without a file password, anyone who has the file can read the passwords in it.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                        .uiID("export.warning")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            if let error = model.error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .uiID("export.error")
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: close)
                    .keyboardShortcut(.cancelAction)
                    .uiID("export.cancel")
                Button("Save...") {
                    Task {
                        if await model.save() { close() }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(model.isSaving)
                .uiID("export.save")
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}

struct ImportFileView: View {
    @Bindable var model: ImportFileModel
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Import Connections")
                .font(.headline)
            Text("\"\(model.fileName)\" is protected with a password.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            SecureField("File password", text: $model.password, prompt: Text("File password"))
                .textFieldStyle(.roundedBorder)
                .onSubmit(importNow)
                .uiID("importFile.password")
            if let error = model.error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
                    .uiID("importFile.error")
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: close)
                    .keyboardShortcut(.cancelAction)
                    .uiID("importFile.cancel")
                Button("Import", action: importNow)
                    .keyboardShortcut(.defaultAction)
                    .uiID("importFile.import")
            }
        }
        .padding(20)
        .frame(width: 420)
    }

    private func importNow() {
        // On success the model closes this sheet and reports what came in.
        model.importNow()
    }
}

struct TagManagerView: View {
    @Bindable var model: TagManagerModel
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Tags")
                .font(.headline)
            List(selection: $model.selection) {
                ForEach(model.tags) { tag in
                    row(tag)
                        .tag(tag.name)
                }
            }
            .listStyle(.bordered)
            .frame(height: 250)
            HStack(spacing: 8) {
                TextField("New tag", text: $model.newName, prompt: Text("New tag name"))
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { model.add() }
                    .uiID("tags.name")
                Button { model.add() } label: {
                    Image(systemName: "plus")
                }
                .help("Add tag")
                .accessibilityLabel("Add tag")
                .uiID("tags.add")
                Button { model.removeSelection() } label: {
                    Image(systemName: "minus")
                }
                .help(removeHelp)
                .accessibilityLabel("Remove tag")
                .disabled(!model.canRemoveSelection)
                .uiID("tags.remove")
            }
            if let error = model.error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
                    .uiID("tags.error")
            }
            HStack {
                Text("The five standard tags cannot be removed.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                // Escape closes. Return is left to the name field, where it adds the tag.
                Button("Done", action: close)
                    .keyboardShortcut(.cancelAction)
                    .uiID("tags.done")
            }
        }
        .padding(20)
        .frame(width: 420)
    }

    private var removeHelp: String {
        guard let name = model.selection, model.canRemoveSelection else { return "Remove tag" }
        let count = model.useCount(name)
        return count == 0 ? "Remove tag" : "Remove tag. \(count) connection\(count == 1 ? "" : "s") will have no tag."
    }

    private func row(_ tag: ConnectionTag) -> some View {
        HStack(spacing: 10) {
            TagPill(name: tag.name, color: HexColor(tag.color))
            Spacer()
            if model.hasOwnColor(tag) {
                Button("Default Color") { model.resetColor(tag.name) }
                    .controlSize(.small)
                    .uiID("tags.reset.\(tag.name)")
            }
            ColorPicker(
                "Color of \(tag.name)",
                selection: Binding(
                    get: { HexColor(tag.color).color },
                    set: { model.setColor(tag.name, HexColor(NSColor($0)).hex) }
                ),
                supportsOpacity: false
            )
            .labelsHidden()
            .help("Color of \(tag.name)")
        }
        .padding(.vertical, 2)
        .uiID("tags.row.\(tag.name)")
    }
}
