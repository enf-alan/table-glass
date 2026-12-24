import AppKit
import SwiftUI

/// Reads how a view, function or procedure is defined.
public protocol DefinitionReading: Sendable {
    /// Whether this database writes out a definition for this kind of item.
    func hasDefinition(_ item: SidebarItem) -> Bool
    /// The definition, as a statement that could be run again.
    func definition(of item: SidebarItem) async throws -> String
}

/// The definition of a function or procedure, as its tab shows it.
@MainActor
@Observable
public final class DefinitionModel {
    public let item: SidebarItem
    public private(set) var text = ""
    public private(set) var error: String?
    public private(set) var isLoading = false
    public private(set) var isFirstLoad = true
    @ObservationIgnored private let reader: DefinitionReading
    @ObservationIgnored private var attempt = 0

    public init(item: SidebarItem, reader: DefinitionReading) {
        self.item = item
        self.reader = reader
    }

    public func load() async {
        attempt += 1
        let mine = attempt
        isLoading = true
        defer { if mine == attempt { isLoading = false } }
        do {
            let read = try await reader.definition(of: item)
            guard mine == attempt else { return }
            text = read
            error = nil
        } catch {
            guard mine == attempt else { return }
            self.error = error.localizedDescription
        }
        isFirstLoad = false
    }
}

extension WorkspaceModel {
    var definitionReader: DefinitionReading? { backend as? DefinitionReading }

    /// Whether "Copy Script As > Creation" has something to copy for this item.
    public func hasDefinition(_ item: SidebarItem) -> Bool {
        definitionReader?.hasDefinition(item) == true
    }

    /// The definition of the tab in front, when that tab shows a function or procedure.
    public var currentDefinition: DefinitionModel? {
        selectedTabID.flatMap { definitions[$0] }
    }

    /// Puts the item's CREATE statement on the clipboard.
    public func copyCreation(of item: SidebarItem) async {
        guard let reader = definitionReader else { return }
        do {
            let text = try await reader.definition(of: item)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            copiedScript = text
        } catch {
            itemProblem = error.localizedDescription
        }
    }

    /// Opens the definition in a SQL editor, where it can be changed and run.
    public func editDefinition(_ definition: DefinitionModel) {
        guard !definition.text.isEmpty else { return }
        _ = openQuery(text: definition.text)
    }
}

/// The tab of a function or procedure: its name and its definition, to read and copy.
struct DefinitionView: View {
    let model: DefinitionModel
    let workspace: WorkspaceModel
    let style: AppStyle

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text("Name")
                    .foregroundStyle(style.secondary)
                Text(model.item.name)
                    .fontWeight(.medium)
                    .textSelection(.enabled)
                    .uiID("definition.name", text: model.item.name)
                Text(model.item.group == "Procedures" ? "Procedure" : "Function")
                    .font(.caption)
                    .foregroundStyle(style.secondary)
                Spacer()
                if model.isLoading, !model.isFirstLoad {
                    ProgressView().controlSize(.small)
                }
                Button("Open in SQL Editor") { workspace.editDefinition(model) }
                    .disabled(model.text.isEmpty)
                    .help("Open the definition in an editor, to change it and run it")
                    .uiID("definition.edit")
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(model.text, forType: .string)
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                .disabled(model.text.isEmpty)
                .help("Copy")
                .accessibilityLabel("Copy")
                .uiID("definition.copy")
                Button { Task { await model.load() } } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .help("Refresh")
                .accessibilityLabel("Refresh")
                .uiID("definition.reload")
            }
            .controlSize(.small)
            .padding(.horizontal, 10)
            .frame(height: 34)
            Divider()
            content
        }
        .task(id: ObjectIdentifier(model)) {
            if model.isFirstLoad { await model.load() }
        }
    }

    @ViewBuilder private var content: some View {
        if model.isFirstLoad {
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let error = model.error {
            VStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 30, weight: .light))
                    .foregroundStyle(.red)
                Text("The definition of \(model.item.name) could not be read")
                    .font(.headline)
                Text(error)
                    .font(.callout)
                    .foregroundStyle(style.secondary)
                    .multilineTextAlignment(.center)
                    .textSelection(.enabled)
                    .frame(maxWidth: 520)
                    .uiID("definition.failure", text: error)
                Button("Try again") { Task { await model.load() } }
                    .uiID("definition.retry")
            }
            .padding(30)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView([.vertical, .horizontal]) {
                Text(model.text)
                    .font(.system(size: EditorSettings.shared.fontSize, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .uiID("definition.text", text: model.text)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}
