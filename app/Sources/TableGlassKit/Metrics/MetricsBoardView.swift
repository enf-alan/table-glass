import SwiftUI
import UniformTypeIdentifiers

/// The content of the Metrics Board window: the boards, the canvas, the settings of the chosen object.
struct MetricsBoardView: View {
    @Bindable var model: MetricsBoardModel
    let look: () -> AppStyle

    var body: some View {
        let style = look()
        HStack(spacing: 0) {
            BoardList(model: model, style: style).frame(width: 190)
            Rectangle().fill(style[.sectionSeparator]).frame(width: 1)
            VStack(spacing: 0) {
                BoardBar(model: model, style: style)
                ThemeSeparator(style: style)
                if let board = model.board {
                    BoardCanvas(model: model, board: board, style: style)
                } else {
                    Placeholder(symbol: "chart.bar", title: "No metrics board", text: "Make a board, then add charts, tables and fields to it.", style: style)
                        .overlay(alignment: .center) { Button("New Board") { model.newBoard() }.uiID("board.first").offset(y: 78) }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if model.draft != nil {
                Rectangle().fill(style[.sectionSeparator]).frame(width: 1)
                BoardSettings(model: model, style: style).frame(width: 300)
            }
            if model.showsAssistant, ChatSettings.shared.isOn, let board = model.board {
                Rectangle().fill(style[.sectionSeparator]).frame(width: 1)
                ChatView(model: model.assistant(board.id), style: style).id(board.id).frame(width: 320)
            }
        }
        .foregroundStyle(style.foreground.color)
        .tint(style.accent.color)
        .background {
            ForEach(model.sources.sorted { $0.key < $1.key }, id: \.key) { _, workspace in
                Color.clear.modifier(SourceSheets(model: workspace)).modifier(TransferSheets(model: workspace))
            }
        }
        .alert("Delete the object “\(model.deleting.flatMap { model.board?[$0]?.title } ?? "")”?", isPresented: Binding(get: { model.deleting != nil }, set: { if !$0 { model.deleting = nil } })) {
            Button("Delete", role: .destructive) { if let id = model.deleting { model.delete(id) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(model.deleting.flatMap { model.board?[$0]?.facts } ?? "")
        }
    }
}

/// The questions of a board's own link to a database.
private struct SourceSheets: ViewModifier {
    @Bindable var model: WorkspaceModel

    func body(content: Content) -> some View {
        content.sheet(isPresented: Binding(get: { model.safePrompt != nil }, set: { if !$0 { model.answerSafePrompt(send: false) } })) {
            if let prompt = model.safePrompt { SafePromptView(model: model, prompt: prompt).interactiveDismissDisabled() }
        }
    }
}

/// The boards, on the left.
private struct BoardList: View {
    @Bindable var model: MetricsBoardModel
    let style: AppStyle

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Boards").font(.headline)
                Spacer()
                BoardIcon("New board", "plus", "board.new") { model.newBoard() }
            }
            .padding(.horizontal, 12)
            .frame(height: 44)
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(model.store.boards) { board in
                        HStack(spacing: 7) {
                            Image(systemName: "chart.bar.xaxis").font(.callout)
                            Text(board.name).lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: 0)
                            if board.isLocked { Image(systemName: "lock.fill").font(.caption).foregroundStyle(style.secondary).help("Locked") }
                        }
                        .padding(.horizontal, 9)
                        .frame(height: 28)
                        .background(board.id == model.selectedBoardID ? style.selection.color : .clear, in: RoundedRectangle(cornerRadius: 7))
                        .contentShape(Rectangle())
                        .onTapGesture { model.show(board.id) }
                        .contextMenu { menu(board) }
                        .uiID("board.row.\(board.name)", text: board.id == model.selectedBoardID ? "selected" : "")
                    }
                }
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity)
            }
            .contentShape(Rectangle())
            .contextMenu { menu(nil) }
            if let problem = model.store.problem {
                Text(problem).font(.caption).foregroundStyle(.red).padding(8).onTapGesture { model.store.problem = nil }
                    .help("Click to hide").uiID("board.problem", text: problem)
            }
        }
        .alert("Rename board", isPresented: Binding(get: { model.renaming != nil }, set: { if !$0 { model.finishRename(false) } })) {
            TextField("Name", text: $model.newName)
            Button("Rename") { model.finishRename(true) }
            Button("Cancel", role: .cancel) { model.finishRename(false) }
        }
        .alert("Delete the board “\(model.store[model.deletingBoard]?.name ?? "")”?", isPresented: Binding(get: { model.deletingBoard != nil }, set: { if !$0 { model.deletingBoard = nil } })) {
            Button("Delete", role: .destructive) { if let id = model.deletingBoard { model.deleteBoard(id) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text((model.deletingBoard.map(model.facts) ?? "") + "\nThis cannot be undone.")
        }
    }

    @ViewBuilder private func menu(_ board: MetricsBoard?) -> some View {
        Button("New...") { model.newBoard() }
        if let board {
            Button("Rename...") { model.askRename(board.id) }
            Button("Duplicate") { model.duplicateBoard(board.id) }
            Button("Delete...") { model.deletingBoard = board.id }
        }
        Divider()
        Button("Import Metrics Board...") { Task { if let file = await ImportPanel.choose(types: [MetricsStore.fileExtension, "json"], message: "Choose a metrics board") { model.importBoard(file) } } }
        if let board {
            Button("Export Metrics Board...") {
                Task { if let file = await MetricsBoardModel.fileToWrite("\(board.name).\(MetricsStore.fileExtension)") { model.store.export(board.id, to: file) } }
            }
        }
    }
}

private struct BoardIcon: View {
    let title: String, symbol: String, id: String
    var isOn = false
    let run: () -> Void

    init(_ title: String, _ symbol: String, _ id: String, isOn: Bool = false, _ run: @escaping () -> Void) {
        (self.title, self.symbol, self.id, self.isOn, self.run) = (title, symbol, id, isOn, run)
    }

    var body: some View {
        Button(action: run) { Image(systemName: symbol).frame(width: 18, height: 18) }
            .buttonStyle(.borderless)
            .foregroundStyle(isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
            .help(title)
            .accessibilityLabel(title)
            .uiID(id, text: title)
    }
}

/// Status, Add, Lock, Grid and Database.
private struct BoardBar: View {
    let model: MetricsBoardModel
    let style: AppStyle

    var body: some View {
        HStack(spacing: 14) {
            Text(model.board?.name ?? "Metrics Board").font(.headline).lineLimit(1).uiID("board.name", text: model.board?.name ?? "")
            Text(model.originTitle).font(.callout).foregroundStyle(style.secondary).lineLimit(1).help("Objects without a connection of their own use this one")
            Spacer(minLength: 8)
            if let board = model.board {
                BoardIcon(
                    model.isRunning ? "The board refreshes. Click to stop" : "The board is stopped. Click to refresh it again",
                    model.isRunning ? "pause.fill" : "play.fill", "board.status"
                ) { model.toggleRunning() }
                Menu { AddMenu(model: model, point: nil) } label: { Image(systemName: "plus") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .disabled(board.isLocked).help("Add an object").accessibilityLabel("Add an object").uiID("board.add")
                BoardIcon(
                    board.isLocked ? "The board is locked. Click to unlock it" : "Lock the board, so nothing is moved or changed by accident",
                    board.isLocked ? "lock.fill" : "lock.open", "board.lock", isOn: board.isLocked
                ) { model.toggleLock() }
                Menu {
                    Toggle("Show Grid", isOn: Binding(get: { board.showsGrid }, set: { on in model.set { $0.showsGrid = on } }))
                    Toggle("Show Connections", isOn: Binding(get: { board.showsLinks }, set: { on in model.set { $0.showsLinks = on } }))
                    Divider()
                    Button("Arrange Left to Right") { model.arrange(.leftToRight) }.disabled(board.isLocked || board.objects.isEmpty)
                    Button("Arrange Top to Bottom") { model.arrange(.topToBottom) }.disabled(board.isLocked || board.objects.isEmpty)
                } label: { Image(systemName: "grid") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .help("Grid, connections and arranging").accessibilityLabel("Grid").uiID("board.grid")
            }
            if ChatSettings.shared.isOn, model.board != nil {
                BoardIcon(model.showsAssistant ? "Hide the Assistant" : "Ask the Assistant", "sparkles", "board.assistant", isOn: model.showsAssistant) { model.showsAssistant.toggle() }
            }
            BoardIcon("Go back to the workspace", "cylinder.split.1x2", "board.database") { if let origin = model.origin { model.environment.show(origin) } }
        }
        .padding(.horizontal, 14)
        .frame(height: 44)
    }
}

private struct AddMenu: View {
    let model: MetricsBoardModel
    let point: CGPoint?

    var body: some View {
        ForEach(BoardObject.Kind.allCases, id: \.self) { kind in
            Button { model.add(kind, at: point) } label: { Label(kind.title, systemImage: kind.symbol) }
            if kind == .pie || kind == .importer { Divider() }
        }
    }
}

/// The canvas with its objects and arrows.
private struct BoardCanvas: View {
    let model: MetricsBoardModel
    let board: MetricsBoard
    let style: AppStyle

    var body: some View {
        GeometryReader { area in
            let frames = board.objects.map(model.frame)
            let width = max(area.size.width, (frames.map(\.maxX).max() ?? 0) + 200)
            let height = max(area.size.height, (frames.map(\.maxY).max() ?? 0) + 200)
            ScrollViewReader { scroll in
            ScrollView([.horizontal, .vertical]) {
                ZStack(alignment: .topLeading) {
                    Color.clear.frame(width: 1, height: 1).allowsHitTesting(false).id("start")
                    ground
                        .frame(width: width, height: height)
                        .contentShape(Rectangle())
                        .onTapGesture { model.select(nil) }
                        .onContinuousHover(coordinateSpace: .named("board")) { if case .active(let at) = $0 { model.pointer = at } }
                        .contextMenu {
                            Menu("Add") { AddMenu(model: model, point: model.pointer) }.disabled(board.isLocked)
                        }
                    if board.objects.isEmpty {
                        Placeholder(symbol: "plus.rectangle.on.rectangle", title: "An empty board", text: "Add the first object with + above, or right-click here.", style: style)
                            .frame(width: area.size.width, height: area.size.height)
                            .allowsHitTesting(false)
                            .uiID("board.empty")
                    }
                    // Under the objects, so that no arrow crosses what they show.
                    if board.showsLinks { arrows.frame(width: width, height: height).allowsHitTesting(false) }
                    ForEach(board.objects) { object in
                        BoardCard(model: model, object: object, isLocked: board.isLocked, style: style)
                    }
                    if model.linking != nil { newArrow.frame(width: width, height: height).allowsHitTesting(false) }
                    if !board.isLocked { points }
                    if let chosen = model.selected.flatMap({ board[$0] }) {
                        Color.clear.frame(width: chosen.frame.width + 20, height: chosen.frame.height + 20).allowsHitTesting(false).id("chosen")
                            .padding(.leading, chosen.frame.minX).padding(.top, chosen.frame.minY)
                    }
                }
                .frame(width: width, height: height, alignment: .topLeading)
                .coordinateSpace(.named("board"))
            }
            .defaultScrollAnchor(.topLeading)
            .onChange(of: model.rearranged) { scroll.scrollTo("start", anchor: .topLeading) }
            .onChange(of: model.revealed) {
                // Once the settings have taken their part of the window.
                Task { try? await Task.sleep(for: .milliseconds(150)); scroll.scrollTo("chosen", anchor: .bottomTrailing) }
            }
            }
            .onChange(of: area.size.width, initial: true) { _, width in model.canvasWidth = model.draft == nil ? width - 301 : width }
        }
        .uiID("board.canvas", text: "\(board.objects.count)")
    }

    private var ground: some View {
        Canvas { context, size in
            guard board.showsGrid else { return }
            var dots = Path()
            for x in stride(from: MetricsBoard.step, to: size.width, by: MetricsBoard.step) {
                for y in stride(from: MetricsBoard.step, to: size.height, by: MetricsBoard.step) { dots.addRect(CGRect(x: x - 0.75, y: y - 0.75, width: 1.5, height: 1.5)) }
            }
            context.fill(dots, with: .color(style.foreground.color.opacity(0.16)))
        }
    }

    private var arrows: some View {
        Canvas { context, _ in
            for link in board.links {
                guard let from = board[link.from], let to = board[link.to] else { continue }
                let end = Self.end(model.frame(from), model.frame(to))
                draw(context, Self.start(model.frame(from), end.1), end, .color(style.accent.color.opacity(0.8)))
            }
        }
    }

    /// The arrow that is being drawn, over everything.
    private var newArrow: some View {
        Canvas { context, _ in
            if let linking = model.linking, let from = board[linking.from] {
                draw(context, Self.start(from.frame, .leading), (linking.to, .leading), .color(model.linkTarget == nil ? style.secondary : style.accent.color))
            }
        }
    }

    /// Where an arrow leaves: across from the side it arrives at.
    static func start(_ frame: CGRect, _ arrives: Edge) -> CGPoint {
        switch arrives {
        case .leading: CGPoint(x: frame.maxX, y: frame.midY)
        case .trailing: CGPoint(x: frame.minX, y: frame.midY)
        case .top: CGPoint(x: frame.midX, y: frame.maxY)
        case .bottom: CGPoint(x: frame.midX, y: frame.minY)
        }
    }

    /// Where an arrow arrives: at the left side of what is on the right, else at the side that is nearer.
    static func end(_ from: CGRect, _ to: CGRect) -> (CGPoint, Edge) {
        if to.minX >= from.maxX + 10 { return (CGPoint(x: to.minX, y: to.midY), .leading) }
        if to.minY >= from.midY { return (CGPoint(x: to.midX, y: to.minY), .top) }
        if to.maxY <= from.midY { return (CGPoint(x: to.midX, y: to.maxY), .bottom) }
        return (CGPoint(x: to.maxX, y: to.midY), .trailing)
    }

    private func draw(_ context: GraphicsContext, _ from: CGPoint, _ end: (at: CGPoint, side: Edge), _ color: GraphicsContext.Shading) {
        let to = end.at
        // Outwards from the side it arrives at.
        let out: CGVector = switch end.side { case .leading: CGVector(dx: -1, dy: 0); case .trailing: CGVector(dx: 1, dy: 0); case .top: CGVector(dx: 0, dy: -1); case .bottom: CGVector(dx: 0, dy: 1) }
        let reach = min(120, max(40, hypot(to.x - from.x, to.y - from.y) / 2))
        var path = Path()
        path.move(to: from)
        path.addCurve(
            to: CGPoint(x: to.x + out.dx * 7, y: to.y + out.dy * 7), control1: CGPoint(x: from.x - out.dx * reach, y: from.y - out.dy * reach),
            control2: CGPoint(x: to.x + out.dx * reach, y: to.y + out.dy * reach)
        )
        context.stroke(path, with: color, style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
        var head = Path()
        head.move(to: to)
        head.addLine(to: CGPoint(x: to.x + out.dx * 9 - out.dy * 5, y: to.y + out.dy * 9 + out.dx * 5))
        head.addLine(to: CGPoint(x: to.x + out.dx * 9 + out.dy * 5, y: to.y + out.dy * 9 - out.dx * 5))
        head.closeSubpath()
        context.fill(head, with: color)
    }

    /// The connection points, over everything so an arrow can always be started.
    private var points: some View {
        ForEach(board.objects.filter(\.kind.sends)) { object in
            let at = Self.start(model.frame(object), .leading)
            Circle()
                .fill(style.background.color)
                .overlay(Circle().strokeBorder(style.accent.color, lineWidth: 2))
                .frame(width: 13, height: 13)
                .padding(5)
                .contentShape(Circle())
                .help("Drag to an object to connect it")
                .uiID("object.point.\(object.title)")
                .offset(x: at.x - 11.5, y: at.y - 11.5)
                .gesture(
                    DragGesture(minimumDistance: 2, coordinateSpace: .named("board"))
                        .onChanged { model.dragLink(from: object.id, to: $0.location) }
                        .onEnded { _ in model.endLink() }
                )
        }
    }
}

/// One object on the canvas.
private struct BoardCard: View {
    let model: MetricsBoardModel
    let object: BoardObject
    let isLocked: Bool
    let style: AppStyle

    var body: some View {
        let frame = model.frame(object)
        let isSelected = model.selected == object.id
        let state = model.state(object.id)
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            header(state)
            BoardObjectBody(model: model, object: object, state: state, style: style)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: frame.width, height: frame.height)
        .background(style.background.color, in: shape)
        .clipShape(shape)
        .overlay(shape.strokeBorder(isSelected || model.linkTarget == object.id ? style.accent.color : style.foreground.color.opacity(0.2), lineWidth: isSelected || model.linkTarget == object.id ? 2 : 1))
        .shadow(color: .black.opacity(0.14), radius: 4, y: 2)
        .contentShape(shape)
        .onTapGesture { model.select(object.id) }
        .gesture(
            DragGesture(minimumDistance: 3, coordinateSpace: .named("board"))
                .onChanged { model.move(object.id, by: $0.translation) }
                .onEnded { _ in model.endMove() },
            isEnabled: !isLocked
        )
        .overlay { if !isLocked { edges } }
        .contextMenu {
            if object.hasQuery, object.kind != .exporter { Button("Refresh") { Task { await model.load(object.id, asked: true) } } }
            Button("Settings...") { model.select(object.id) }.disabled(isLocked)
            Button("Duplicate") { model.duplicate(object.id) }.disabled(isLocked)
            Divider()
            Button("Delete...") { model.deleting = object.id }.disabled(isLocked)
        }
        .uiID("object.\(object.title)", text: "\(Int(frame.minX)),\(Int(frame.minY)) \(Int(frame.width))x\(Int(frame.height))")
        .offset(x: frame.minX, y: frame.minY)
    }

    private func header(_ state: BoardObjectState) -> some View {
        HStack(spacing: 6) {
            Image(systemName: object.kind.symbol).font(.caption).foregroundStyle(style.secondary)
            Text(object.title).font(.callout.weight(.semibold)).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 2)
            if state.isLoading { ProgressView().controlSize(.mini).uiID("object.loading.\(object.title)") }
            if object.hasQuery, object.kind != .exporter {
                Button { Task { await model.load(object.id, asked: true) } } label: { Image(systemName: "arrow.clockwise").font(.caption) }
                    .buttonStyle(.borderless)
                    .help("Refresh" + (state.lastRun.map { ". Last read at \($0.formatted(date: .omitted, time: .standard))" } ?? ""))
                    .accessibilityLabel("Refresh")
                    .uiID("object.refresh.\(object.title)")
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 28)
    }

    /// The four edges and the lower right corner change the size.
    private var edges: some View {
        ZStack {
            edge(.leading).frame(width: 6).frame(maxWidth: .infinity, alignment: .leading)
            edge(.trailing).frame(width: 6).frame(maxWidth: .infinity, alignment: .trailing)
            edge(.top).frame(height: 5).frame(maxHeight: .infinity, alignment: .top)
            edge(.bottom).frame(height: 6).frame(maxHeight: .infinity, alignment: .bottom)
            edge([.trailing, .bottom]).frame(width: 14, height: 14).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        }
    }

    private func edge(_ edges: Edge.Set) -> some View {
        Color.clear
            .contentShape(Rectangle())
            .pointerStyle(.frameResize(position: edges == .leading ? .leading : edges == .trailing ? .trailing : edges == .top ? .top : edges == .bottom ? .bottom : .bottomTrailing))
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .named("board"))
                    .onChanged { model.move(object.id, by: $0.translation, edges: edges) }
                    .onEnded { _ in model.endMove() }
            )
    }
}

/// What an object shows under its label.
private struct BoardObjectBody: View {
    let model: MetricsBoardModel
    let object: BoardObject
    @Bindable var state: BoardObjectState
    let style: AppStyle
    @FocusState private var isTyping: Bool

    var body: some View {
        VStack(spacing: 0) {
            content
            if let problem = state.problem { line(problem, .red, "object.problem") } else if let note = state.note { line(note, style.secondary, "object.note") }
        }
    }

    private func line(_ text: String, _ color: Color, _ id: String) -> some View {
        Text(text).font(.caption).foregroundStyle(color).lineLimit(3).help(text)
            .textSelection(.disabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .layoutPriority(1)
            .uiID("\(id).\(object.title)", text: text)
    }

    @ViewBuilder private var content: some View {
        switch object.kind {
        case .table:
            if let grid = state.grid {
                TableGridView(
                    model: grid, style: style, revision: grid.revision, editRevision: grid.editRevision, columnRequestRevision: grid.columnRequestRevision, sorts: grid.sorts,
                    run: { action in Task { await action(grid) } },
                    copy: { text in
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                    }
                )
                .overlay {
                    if grid.rows.isEmpty, !grid.isLoading { Text("The query returned no rows").font(.callout).foregroundStyle(style.secondary).allowsHitTesting(false) }
                }
                .uiID("object.rows.\(object.title)", text: "\(grid.rows.count)")
            } else { Spacer(minLength: 0) }
        case .score:
            let texts = model.score(object)
            VStack(spacing: 3) {
                Text(texts?.score ?? "–").font(.system(size: 40, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.3)
                    .uiID("object.score.\(object.title)", text: texts?.score ?? "")
                if let detail = texts?.detail, !detail.isEmpty {
                    Text(detail).font(.callout).foregroundStyle(style.secondary).lineLimit(1).uiID("object.detail.\(object.title)", text: detail)
                }
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .bar, .line, .pie:
            if let data = state.data, let table = state.table, let kind = object.kind.chart {
                ChartView(spec: MetricsBoardModel.spec(object, kind, table), data: data, style: style, pointed: $state.pointed)
                    .padding(.horizontal, 10).padding(.bottom, 10)
            } else { Spacer(minLength: 0) }
        case .input:
            TextField("", text: $state.value, prompt: Text(object.variable))
                .textFieldStyle(.roundedBorder)
                .focused($isTyping)
                .onSubmit { if object.submit != .onEvent { submit() } }
                .onChange(of: isTyping) { _, on in if !on, object.submit == .endEditing, state.value != state.sent { submit() } }
                .padding(.horizontal, 10)
                .uiID("object.field.\(object.title)")
        case .dropdown:
            Picker("", selection: Binding(get: { state.value }, set: { state.value = $0; if object.submit == .valueChange { submit() } })) {
                ForEach(state.options, id: \.self) { Text($0).tag($0) }
            }
            .labelsHidden()
            .disabled(state.options.isEmpty)
            .uiID("object.choice.\(object.title)", text: state.value)
            .padding(.horizontal, 10)
        case .button:
            wide(object.title, "object.press") { submit() }
        case .exporter:
            wide("Export \(object.format.rawValue)...", "object.export") { Task { await model.export(object.id) } }.disabled(state.isLoading)
        case .importer:
            wide(object.table.isEmpty ? "Import \(object.importKind.rawValue)..." : "Import \(object.importKind.rawValue) into \(object.table)...", "object.import") { Task { await model.startImport(object.id) } }
        case .connection:
            let isKnown = model.environment.connections().contains { $0.id == object.connectionID }
            VStack(alignment: .leading, spacing: 2) {
                Text(object.connectionName.isEmpty ? "No connection chosen" : object.connectionName).font(.callout).lineLimit(1)
                Text(object.connectionID != nil && !isKnown ? "Not on this Mac" : object.database.isEmpty ? "Its own database" : object.database)
                    .font(.caption).foregroundStyle(object.connectionID != nil && !isKnown ? .red : style.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
        }
    }

    private func submit() { Task { await model.send(object.id) } }

    private func wide(_ title: String, _ id: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) { Text(title).lineLimit(1).frame(maxWidth: .infinity) }
            .controlSize(.regular)
            .padding(.horizontal, 10)
            .uiID("\(id).\(object.title)")
    }
}
