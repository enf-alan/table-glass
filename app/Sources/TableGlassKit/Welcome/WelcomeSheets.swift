import SwiftUI

/// The driver chooser: pick a database type, then "Create".
struct DriverChooserView: View {
    @Bindable var model: DriverChooserModel
    let style: AppStyle
    let close: () -> Void

    private let columns = [GridItem(.adaptive(minimum: 104, maximum: 104), spacing: 12)]

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Search for database type...", text: $model.search)
                    .textFieldStyle(.plain)
                    .onSubmit { model.create() }
                    .uiID("chooser.search")
            }
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .padding(16)

            ScrollView {
                if model.drivers.isEmpty {
                    Text("No database type named \"\(model.search.trimmingCharacters(in: .whitespaces))\"")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 180)
                } else {
                    LazyVGrid(columns: columns, spacing: 12) {
                        ForEach(model.drivers) { driver in
                            tile(driver)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
                }
            }
            .frame(height: 250)

            Divider()
            HStack {
                Menu("Import Connection") {
                    Button("From URL...") { model.onImportURL() }
                    Button("From File...") { model.onImportFile() }
                }
                .fixedSize()
                .uiID("chooser.import")
                Button("New Group") { model.onNewGroup() }
                    .uiID("chooser.newGroup")
                Spacer()
                Button("Cancel", role: .cancel, action: close)
                    .keyboardShortcut(.cancelAction)
                    .uiID("chooser.cancel")
                Button("Create") { model.create() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.chosen == nil)
                    .uiID("chooser.create")
            }
            .padding(16)
        }
        .frame(width: 500)
    }

    private func tile(_ driver: Driver) -> some View {
        let isChosen = model.chosen == driver
        // A button, so that one click selects at once, also in a window that is not in front.
        return Button {
            model.selection = driver
        } label: {
            VStack(spacing: 8) {
                DriverBadge(driver: driver, size: 44)
                Text(driver.displayName)
                    .font(.callout)
            }
            .frame(width: 104, height: 92)
            .background(
                isChosen ? AnyShapeStyle(Color.accentColor.opacity(0.22)) : AnyShapeStyle(.quaternary.opacity(0.5)),
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(isChosen ? Color.accentColor : .clear, lineWidth: 1.5)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .simultaneousGesture(TapGesture(count: 2).onEnded {
            model.selection = driver
            model.create()
        })
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isChosen ? [.isButton, .isSelected] : .isButton)
        .uiID("chooser.driver.\(driver.rawValue)")
    }
}

/// Name and icon of a group.
struct GroupEditorView: View {
    @Bindable var model: GroupEditorModel
    let close: () -> Void

    private let columns = Array(repeating: GridItem(.fixed(34), spacing: 6), count: 10)

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(model.isSource ? "Rename Source" : model.isNew ? "New Group" : "Edit Group")
                .font(.headline)
            TextField(model.isSource ? "Name" : "Group name", text: $model.name)
                .textFieldStyle(.roundedBorder)
                .onSubmit(save)
                .uiID("group.name")
            if !model.isSource { VStack(alignment: .leading, spacing: 6) {
                Text("Choose icon")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                LazyVGrid(columns: columns, alignment: .leading, spacing: 6) {
                    ForEach(GroupEditorModel.icons, id: \.self) { icon in
                        let isChosen = model.icon == icon
                        Button {
                            model.icon = icon
                        } label: {
                            Image(systemName: icon.isEmpty ? "folder" : icon)
                                .frame(width: 34, height: 30)
                                .background(
                                    isChosen ? Color.accentColor.opacity(0.25) : .clear,
                                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                                )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(icon.isEmpty ? "folder" : icon)
                        .uiID("group.icon.\(icon.isEmpty ? "folder" : icon)")
                        .accessibilityAddTraits(isChosen ? .isSelected : [])
                    }
                }
            } }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: close)
                    .keyboardShortcut(.cancelAction)
                    .uiID("group.cancel")
                Button("Save", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.canSave)
                    .uiID("group.save")
            }
        }
        .padding(20)
        .frame(width: 440)
    }

    private func save() {
        if model.save() {
            close()
        }
    }
}

/// Takes a connection URL and opens the form filled in from it.
struct ImportURLView: View {
    @Bindable var model: ImportURLModel
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Import Connection from URL")
                .font(.headline)
            TextField("Connection URL", text: $model.text, prompt: Text("postgresql://user:password@host:5432/database"))
                .textFieldStyle(.roundedBorder)
                .onSubmit(importURL)
                .uiID("import.url")
            if let error = model.error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .uiID("import.error")
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: close)
                    .keyboardShortcut(.cancelAction)
                    .uiID("import.cancel")
                Button("Import", action: importURL)
                    .keyboardShortcut(.defaultAction)
                    .uiID("import.import")
            }
        }
        .padding(20)
        .frame(width: 520)
    }

    private func importURL() {
        // On success the model opens the connection form, which replaces this sheet.
        model.importURL()
    }
}
