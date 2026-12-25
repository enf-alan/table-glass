import AppKit
import SwiftUI

/// ⇧⌘K in a workspace: the saved connections in a sheet, to open another one beside it.
@MainActor
@Observable
public final class ConnectionPickerModel: Identifiable {
    /// Where the connection opens.
    public enum Place: Sendable {
        /// In this window, or the workspace it already has.
        case here
        /// In this window, also when another window has it open. The strip's + button.
        case thisWindow
        /// A new workspace of this window, also when the connection is open already.
        case newTab
        case newWindow
    }

    let store: ConnectionStore
    public var search = "" {
        didSet {
            problem = nil
            if !connections.contains(where: { $0 == selection }) { selection = connections.first }
        }
    }
    public var selection: UUID?
    public private(set) var connectingID: UUID?
    public private(set) var problem: String?
    /// Where Open, ↩ and a double-click open it.
    let opens: Place
    /// Opens the connection and returns why it could not; an empty text when the user cancelled a question.
    private let connect: @MainActor (SavedConnection, Place) async -> String?
    @ObservationIgnored public var onDone: () -> Void = {}

    public init(store: ConnectionStore, opens: Place = .here, connect: @escaping @MainActor (SavedConnection, Place) async -> String?) {
        self.store = store
        self.opens = opens
        self.connect = connect
        selection = connections.first
    }

    public var rows: [ConnectionStore.Row] { store.rows(search: search) }

    /// The connections among the lines on screen.
    private var connections: [UUID] {
        rows.compactMap { if case .connection(let connection) = $0.item { connection.id } else { nil } }
    }

    public var canOpen: Bool { connectingID == nil && connections.contains { $0 == selection } }

    public func moveSelection(by step: Int) {
        let shown = connections
        guard !shown.isEmpty else { return }
        let index = shown.firstIndex { $0 == selection } ?? (step > 0 ? -1 : shown.count)
        selection = shown[min(max(index + step, 0), shown.count - 1)]
    }

    func toggle(_ group: ConnectionGroup) {
        do { try store.setExpanded(group.id, !group.isExpanded) } catch { problem = error.localizedDescription }
    }

    public func open(_ id: UUID? = nil, in place: Place? = nil) async {
        guard connectingID == nil, let connection = (id ?? selection).flatMap(store.connection) else { return }
        selection = connection.id
        problem = nil
        connectingID = connection.id
        let reason = await connect(connection, place ?? opens)
        connectingID = nil
        if let reason {
            problem = reason.isEmpty ? nil : reason
        } else {
            onDone()
        }
    }
}

struct ConnectionPickerView: View {
    @Bindable var model: ConnectionPickerModel
    let style: AppStyle
    let cancel: () -> Void
    @FocusState private var searchFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(model.opens == .thisWindow ? "Open a connection in this window" : "Open a connection")
                .font(.headline)
            TextField("Search for connection...", text: $model.search)
                .textFieldStyle(.roundedBorder)
                .focused($searchFocused)
                .onSubmit { Task { await model.open() } }
                .onKeyPress(.downArrow) { model.moveSelection(by: 1); return .handled }
                .onKeyPress(.upArrow) { model.moveSelection(by: -1); return .handled }
                .onAppear { searchFocused = true }
                .uiID("connections.search")
            list
            if let problem = model.problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .uiID("connections.problem", text: problem)
            }
            HStack {
                if model.connectingID != nil {
                    ProgressView().controlSize(.small)
                    Text("Connecting...").foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel", action: cancel)
                    .keyboardShortcut(.cancelAction)
                    .uiID("connections.cancel")
                Button("Open") { Task { await model.open() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.canOpen)
                    .uiID("connections.open")
            }
        }
        .padding(16)
        .frame(width: 480, height: 460)
    }

    private var list: some View {
        let rows = model.rows
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 1) {
                    ForEach(rows) { row in line(row) }
                }
                .padding(4)
            }
            .onChange(of: model.selection) { _, id in
                if let id { proxy.scrollTo(id) }
            }
        }
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
        .overlay {
            if rows.isEmpty {
                let text = model.search.isEmpty ? "No connections yet" : "No connection has \"\(model.search)\" in its name"
                Text(text)
                    .foregroundStyle(.secondary)
                    .uiID("connections.empty", text: text)
            }
        }
    }

    @ViewBuilder private func line(_ row: ConnectionStore.Row) -> some View {
        let isPicked = row.id == model.selection
        let content = ConnectionRowView(
            row: row, style: style, sourceState: row.isSource ? model.store.source(row.id)?.state : nil, tagColor: tagColor(row), isSearching: !model.search.isEmpty,
            toggle: { if case .group(let group) = row.item { model.toggle(group) } }
        )
        .padding(.horizontal, 8)
        .padding(.vertical, 2)
        .background(isPicked ? Color.accentColor.opacity(0.26) : .clear, in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
        .id(row.id)
        if case .connection(let connection) = row.item {
            content
                .onTapGesture(count: 2) { Task { await model.open(connection.id) } }
                .simultaneousGesture(TapGesture().onEnded { model.selection = connection.id })
                .contextMenu {
                    Button("Open in new Tab") { Task { await model.open(connection.id, in: .newTab) } }
                    Button("Open in new Window") { Task { await model.open(connection.id, in: .newWindow) } }
                }
                .uiID("connection.\(connection.title)", text: isPicked ? "picked" : "")
        } else {
            content.uiID("connection.\(row.item.name)")
        }
    }

    private func tagColor(_ row: ConnectionStore.Row) -> HexColor? {
        guard case .connection(let connection) = row.item, !connection.tag.isEmpty else { return nil }
        return model.store.tagColor(connection.tag).map(HexColor.init)
    }
}
