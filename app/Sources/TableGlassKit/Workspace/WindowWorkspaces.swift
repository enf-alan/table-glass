import AppKit
import SwiftUI

/// The workspaces of one window, and which of them is in front. Each open database is a workspace.
@MainActor
@Observable
public final class WindowWorkspaces {
    public private(set) var all: [WorkspaceModel]
    public private(set) var current: WorkspaceModel
    /// ⇧⌘\: the overview of every open workspace is on screen.
    public var showsOverview = false
    public var overviewPick: ObjectIdentifier?
    /// The workspaces of all windows, in the order of the windows.
    @ObservationIgnored public var everywhere: () -> [WorkspaceModel] = { [] }
    /// Brings a workspace to the front, in whichever window it is.
    @ObservationIgnored public var show: (WorkspaceModel) -> Void = { _ in }
    /// The workspace whose icon is being dragged out of or within this strip.
    var dragged: WorkspaceModel?
    /// Where an icon from another window would come in.
    var dropIndex: Int?
    /// The middle of each icon in the strip, from the top of the window's content.
    @ObservationIgnored var centres: [ObjectIdentifier: CGFloat] = [:]

    public init(_ first: WorkspaceModel) {
        all = [first]
        current = first
    }

    /// Puts a workspace behind the one in front, and shows it.
    public func add(_ model: WorkspaceModel) {
        guard !contains(model) else { return select(model) }
        let index = all.firstIndex { $0 === current } ?? all.count - 1
        all.insert(model, at: index + 1)
        current = model
    }

    /// Puts a workspace that comes from another window at a place in the strip, and shows it.
    public func add(_ model: WorkspaceModel, at index: Int) {
        guard !contains(model) else { return select(model) }
        all.insert(model, at: min(max(index, 0), all.count))
        showsOverview = false
        current = model
    }

    /// Changes the order. The place counts the other workspaces before it.
    public func move(_ model: WorkspaceModel, to index: Int) {
        guard let from = all.firstIndex(where: { $0 === model }) else { return }
        let to = min(max(index, 0), all.count - 1)
        guard from != to else { return }
        all.insert(all.remove(at: from), at: to)
    }

    /// The place in the strip for a height: behind every icon, but the moved one, whose middle is above it.
    func index(at height: CGFloat, leaving moved: WorkspaceModel?) -> Int {
        all.count { $0 !== moved && (centres[$0.stripID] ?? .infinity) < height }
    }

    public func contains(_ model: WorkspaceModel) -> Bool { all.contains { $0 === model } }

    public func select(_ model: WorkspaceModel) {
        showsOverview = false
        if model !== current, contains(model) { current = model }
    }

    /// Takes a workspace out of the window, which keeps at least one. Its neighbour comes to the front.
    @discardableResult
    public func remove(_ model: WorkspaceModel) -> Bool {
        guard all.count > 1, let index = all.firstIndex(where: { $0 === model }) else { return false }
        all.remove(at: index)
        centres[model.stripID] = nil
        if model === current { current = all[min(index, all.count - 1)] }
        return true
    }

    /// What would be lost with these workspaces, one line each, with the workspace's name when there are several.
    public static func unsaved(in models: [WorkspaceModel]) -> [String] {
        let waiting = models.filter { !$0.unsavedNames.isEmpty }
        return waiting.flatMap { model in
            model.unsavedNames.map { waiting.count == 1 ? $0 : "\(model.shortName), \($0)" }
        }
    }

    // MARK: The overview

    public func openOverview() {
        showsOverview.toggle()
        overviewPick = ObjectIdentifier(current)
    }

    public var overviewPicked: WorkspaceModel? { everywhere().first { ObjectIdentifier($0) == overviewPick } ?? everywhere().first }

    public func moveOverviewPick(by step: Int) {
        let models = everywhere()
        guard let index = models.firstIndex(where: { $0 === overviewPicked }) else { return }
        overviewPick = ObjectIdentifier(models[min(max(index + step, 0), models.count - 1)])
    }

    public func openOverviewPick() {
        guard let model = overviewPicked else { return }
        showsOverview = false
        show(model)
    }
}

extension WorkspaceModel {
    /// The connection and the database, as the questions and the strip name a workspace.
    public var shortName: String {
        statusDatabase.isEmpty || connection.driver == .sqlite ? connection.title : "\(connection.title) · \(statusDatabase)"
    }
}

/// The content of the window: the strip at the left edge, and the workspace in front.
struct WorkspaceShell: View {
    let window: WindowWorkspaces
    let appearance: AppearanceStore
    let settings: AppSettings
    let actions: StripActions
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let model = window.current
        let style = appearance.style(for: model.connection.look, dark: colorScheme == .dark)
        HStack(spacing: 0) {
            if settings.showsStrip {
                WorkspaceStrip(window: window, settings: settings, style: style, actions: actions)
                Rectangle().fill(style[.sectionSeparator]).frame(width: 1)
            }
            WorkspaceView(model: model, appearance: appearance)
                // A workspace of its own: nothing of the one before stays on screen.
                .id(ObjectIdentifier(model))
        }
        .overlay {
            if window.showsOverview {
                WorkspaceOverview(window: window, style: style, actions: actions)
            }
        }
    }
}

/// What can be done with an entry of the strip; the window does it.
struct StripActions {
    var close: @MainActor (WorkspaceModel) -> Void = { _ in }
    var closeOthers: @MainActor (WorkspaceModel) -> Void = { _ in }
    var moveOut: @MainActor (WorkspaceModel) -> Void = { _ in }
    /// The strip's + button.
    var open: @MainActor () -> Void = {}
    /// The icon was dragged from one place to another, in the coordinates of the window's content.
    var drag: @MainActor (WorkspaceModel, CGPoint, CGPoint) -> Void = { _, _, _ in }
    var drop: @MainActor () -> Void = {}
}

/// Folds the strip away; the same button at the foot of the item list, in the same corner, brings it back.
struct StripFoldButton: View {
    let settings: AppSettings

    var body: some View {
        let label = settings.showsStrip ? "Hide the connection strip" : "Show the connection strip"
        Button { settings.showsStrip.toggle() } label: {
            Image(systemName: settings.showsStrip ? "chevron.left.2" : "chevron.right.2")
                .frame(width: 24, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help(label)
        .accessibilityLabel(label)
        .uiID("strip.fold", text: settings.showsStrip ? "shown" : "hidden")
    }
}

/// One icon per open workspace of the window.
struct WorkspaceStrip: View {
    static let width: CGFloat = 64

    let window: WindowWorkspaces
    @Bindable var settings: AppSettings
    let style: AppStyle
    let actions: StripActions

    var body: some View {
        ScrollView(.vertical) {
            VStack(spacing: 8) {
                ForEach(Array(window.all.enumerated()), id: \.element.stripID) { index, model in
                    if window.dropIndex == index { room }
                    entry(model, index)
                }
                if window.dropIndex == window.all.count { room }
                StripAddButton(style: style, open: actions.open)
            }
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.never)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            StripFoldButton(settings: settings)
                .frame(maxWidth: .infinity)
                .padding(.bottom, 8)
        }
        .frame(width: Self.width)
        .frame(maxHeight: .infinity)
        .background(style.accent.color.opacity(window.dropIndex == nil ? 0 : 0.14))
        .background(style[.sidebarBackground])
        .contentShape(Rectangle())
        .contextMenu { names }
        .uiID("strip")
    }

    /// The place that opens between the icons for one that is dragged in.
    private var room: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(style.accent.color, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
            .frame(width: Self.width - 10, height: 54)
            .uiID("strip.room")
    }

    @ViewBuilder private var names: some View {
        Toggle("Show database name", isOn: $settings.stripShowsDatabase)
        Toggle("Show connection name", isOn: $settings.stripShowsConnection)
        Divider()
        Button("Hide Connection Strip") { settings.showsStrip = false }
    }

    private func entry(_ model: WorkspaceModel, _ index: Int) -> some View {
        let isFront = model === window.current
        let database = model.statusDatabase
        return Button { window.select(model) } label: {
            VStack(spacing: 3) {
                DriverBadge(driver: model.connection.driver, statusColor: model.connection.statusColor, size: 32)
                    .opacity(model.link == .connected ? 1 : 0.45)
                if settings.stripShowsDatabase, !database.isEmpty { label(database, isFront) }
                if settings.stripShowsConnection { label(model.connection.title, isFront) }
            }
            .padding(.vertical, 5)
            .frame(width: Self.width - 8)
            .background(isFront ? style.accent.color.opacity(0.26) : .clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(alignment: .topTrailing) {
                if !model.unsavedNames.isEmpty {
                    Circle().fill(style.accent.color).frame(width: 7, height: 7).padding(5)
                        .accessibilityLabel("Has changes that are not saved")
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(window.dragged === model ? 0.35 : 1)
        .onGeometryChange(for: CGFloat.self, of: { $0.frame(in: .global).midY }, action: { window.centres[model.stripID] = $0 })
        .highPriorityGesture(
            DragGesture(minimumDistance: 4, coordinateSpace: .global)
                .onChanged { actions.drag(model, $0.startLocation, $0.location) }
                .onEnded { _ in actions.drop() }
        )
        .help(model.windowTitle + (model.link == .connected ? "" : "\nNot connected"))
        .accessibilityLabel(model.shortName)
        .accessibilityAddTraits(isFront ? .isSelected : [])
        .contextMenu {
            Button("Close connection") { actions.close(model) }
            Button("Close other connections") { actions.closeOthers(model) }
                .disabled(window.all.count < 2)
            Button("Move Tab to New Window") { actions.moveOut(model) }
                .disabled(window.all.count < 2)
            Divider()
            names
        }
        .uiID("strip.\(index)", text: (isFront ? "front " : "") + model.shortName)
    }

    private func label(_ text: String, _ isFront: Bool) -> some View {
        Text(text)
            .font(.system(size: 10, weight: isFront ? .semibold : .regular))
            .foregroundStyle(isFront ? style.foreground.color : style.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
    }
}

/// Opens another connection in this window, as the + behind the tabs of a browser.
private struct StripAddButton: View {
    let style: AppStyle
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            Image(systemName: "plus")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(style.secondary)
                .frame(width: 32, height: 32)
                .background(style.foreground.color.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Open a connection in this window")
        .accessibilityLabel("Open a connection in this window")
        .uiID("strip.add")
    }
}

extension WorkspaceModel {
    var stripID: ObjectIdentifier { ObjectIdentifier(self) }
}

/// ⇧⌘\: a card for every open workspace of every window.
struct WorkspaceOverview: View {
    let window: WindowWorkspaces
    let style: AppStyle
    let actions: StripActions
    @FocusState private var focused: Bool

    var body: some View {
        let models = window.everywhere()
        GeometryReader { room in
            let across = max(1, Int((room.size.width - 40) / 236))
            ZStack {
                Rectangle().fill(.regularMaterial)
                    .onTapGesture { window.showsOverview = false }
                VStack(spacing: 14) {
                    Text(models.count == 1 ? "1 open workspace" : "\(models.count) open workspaces")
                        .font(.headline)
                    ScrollView {
                        LazyVGrid(columns: Array(repeating: GridItem(.fixed(220), spacing: 16), count: min(across, max(models.count, 1))), spacing: 16) {
                            ForEach(Array(models.enumerated()), id: \.element.stripID) { index, model in card(model, index) }
                        }
                        .padding(4)
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    Text("↩ open   ← → choose   esc close")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(24)
            }
            .focusable()
            .focusEffectDisabled()
            .focused($focused)
            .onKeyPress(.leftArrow) { window.moveOverviewPick(by: -1); return .handled }
            .onKeyPress(.rightArrow) { window.moveOverviewPick(by: 1); return .handled }
            .onKeyPress(.upArrow) { window.moveOverviewPick(by: -across); return .handled }
            .onKeyPress(.downArrow) { window.moveOverviewPick(by: across); return .handled }
            .onKeyPress(.return) { window.openOverviewPick(); return .handled }
            .onKeyPress(.escape) { window.showsOverview = false; return .handled }
            .onAppear { focused = true }
        }
    }

    private func card(_ model: WorkspaceModel, _ index: Int) -> some View {
        let isPicked = model === window.overviewPicked
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return Button {
            window.showsOverview = false
            window.show(model)
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    DriverBadge(driver: model.connection.driver, statusColor: model.connection.statusColor, size: 28)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(model.connection.title).fontWeight(.semibold).lineLimit(1)
                        Text(model.link == .connected ? model.statusDatabase : "Not connected")
                            .font(.caption).foregroundStyle(style.secondary).lineLimit(1).truncationMode(.middle)
                    }
                    Spacer(minLength: 0)
                }
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(model.tabs.prefix(4)) { tab in
                        Text((tab.hasPendingChanges ? "● " : "") + tab.title).font(.caption).lineLimit(1)
                    }
                    if model.tabs.count > 4 { Text("and \(model.tabs.count - 4) more").font(.caption).foregroundStyle(style.secondary) }
                    if model.tabs.isEmpty { Text("No tabs").font(.caption).foregroundStyle(style.secondary) }
                }
                Spacer(minLength: 0)
            }
            .foregroundStyle(style.foreground.color)
            .padding(12)
            .frame(width: 220, height: 140, alignment: .topLeading)
            .background(style.background.color.opacity(0.85), in: shape)
            .overlay(shape.strokeBorder(isPicked ? style.accent.color : style[.controlBorder], lineWidth: isPicked ? 2 : 1))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(model.shortName)
        .contextMenu {
            Button("Close connection") { actions.close(model) }
        }
        .uiID("overview.\(index)", text: (isPicked ? "> " : "") + model.shortName)
    }
}
