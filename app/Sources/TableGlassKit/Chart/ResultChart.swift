import AppKit
import Observation
import SwiftUI

/// The chart of one result: what is drawn, and the state of its controls.
@MainActor
@Observable
public final class ResultChart {
    public var spec: ChartSpec { didSet { if spec != oldValue { data = ChartData.make(spec, table); pointed = nil } } }
    public private(set) var data: ChartData
    @ObservationIgnored public private(set) var table: ChartTable
    /// Whether the chart is shown in place of the rows.
    public var isShown = false
    public var showsStyle = false
    var pointed: String?
    public var message: String?
    @ObservationIgnored private let start: ChartSpec

    init(table: ChartTable, spec: ChartSpec) {
        self.table = table
        self.spec = spec
        start = spec
        data = ChartData.make(spec, table)
    }

    /// Other rows of the same query, after a change.
    func use(_ table: ChartTable) {
        self.table = table
        data = ChartData.make(spec, table)
    }

    public func toggle(_ column: String) {
        if let at = spec.ys.firstIndex(of: column) {
            spec.ys.remove(at: at)
        } else if spec.kind == .pie {
            spec.ys = [column]
        } else if spec.ys.count < ChartSpec.mostSeries {
            spec.ys.append(column)
        } else {
            message = "At most \(ChartSpec.mostSeries) columns are drawn: more colours cannot be told apart."
        }
    }

    public func reset() {
        spec = start
        message = nil
    }

    var minimumText: String {
        get { spec.minimum.map(ChartTable.text) ?? "" }
        set {
            let text = newValue.trimmingCharacters(in: .whitespaces)
            if text.isEmpty { spec.minimum = nil } else if let number = Double(text) { spec.minimum = number }
        }
    }

    /// The names of the series that have a colour of their own to choose.
    var colored: [String] { data.series }

    /// The chart as a PNG file, at twice its size.
    static func picture(_ spec: ChartSpec, _ data: ChartData, style: AppStyle, size: CGSize) -> Data? {
        let view = ChartView(spec: spec, data: data, style: style, isStill: true, pointed: .constant(nil))
            .padding(20)
            .frame(width: size.width, height: size.height)
            .background(style.background.color)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        guard let image = renderer.cgImage else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }

    func export(style: AppStyle, size: CGSize) {
        guard data.problem == nil else {
            message = "There is no chart to export yet."
            return
        }
        var url: URL?
        #if DEBUG
        url = DebugDriver.panelURL()
        #endif
        if url == nil {
            let panel = NSSavePanel()
            panel.nameFieldStringValue = "chart.png"
            panel.allowedContentTypes = [.png]
            guard panel.runModal() == .OK else { return }
            url = panel.url
        }
        guard let url else { return }
        do {
            guard let picture = Self.picture(spec, data, style: style, size: size) else { throw ConnectionFailure("the picture could not be made") }
            try picture.write(to: url)
            message = "Saved \(url.lastPathComponent)"
        } catch {
            message = "Not saved: \(error.localizedDescription)"
        }
    }
}

/// The choices of a chart that are not its columns; also used on the Metrics Board.
struct ChartStyleForm: View {
    @Binding var spec: ChartSpec
    let series: [String]
    let style: AppStyle
    @Binding var minimum: String

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
            if spec.kind == .pie {
                GridRow {
                    Text("Labels")
                    VStack(alignment: .leading, spacing: 4) {
                        Toggle("On the slices", isOn: $spec.showsPieLabels).uiID("chart.pieLabels", text: spec.showsPieLabels ? "on" : "off")
                        Toggle("As percentages", isOn: $spec.showsPercent).disabled(!spec.showsPieLabels).uiID("chart.percent", text: spec.showsPercent ? "on" : "off")
                    }
                }
            } else {
                GridRow {
                    Text("Labels")
                    Picker("Labels", selection: $spec.labelCount) {
                        Text("Automatic").tag(0)
                        ForEach([3, 5, 10, 20, 50], id: \.self) { Text("About \($0)").tag($0) }
                    }
                    .labelsHidden()
                    .uiID("chart.labelCount", text: "\(spec.labelCount)")
                }
                GridRow {
                    Text("Rotation")
                    Picker("Rotation", selection: $spec.rotation) {
                        ForEach([0, 45, 90], id: \.self) { Text("\($0)°").tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .uiID("chart.rotation", text: "\(spec.rotation)")
                }
                GridRow {
                    Text("Minimum")
                    TextField("", text: $minimum, prompt: Text("Automatic")).textFieldStyle(.roundedBorder).uiID("chart.minimum")
                }
                GridRow {
                    Text("Grid")
                    Toggle("Grid lines", isOn: $spec.showsGrid).uiID("chart.grid", text: spec.showsGrid ? "on" : "off")
                }
            }
            GridRow {
                Text("Colors")
                HStack(spacing: 6) {
                    ForEach(Array(series.prefix(ChartSpec.mostSeries).enumerated()), id: \.offset) { at, name in
                        ColorPicker("", selection: color(at), supportsOpacity: false).labelsHidden().help(name)
                    }
                    Button("Theme") { spec.colors = [] }
                        .disabled(spec.colors.isEmpty)
                        .help("Use the chart colors of the theme")
                        .uiID("chart.themeColors")
                }
            }
        }
        .font(.callout)
        .controlSize(.small)
    }

    private func color(_ at: Int) -> Binding<Color> {
        Binding {
            let own = spec.colors.indices.contains(at) ? HexColor(spec.colors[at]) : HexColor("")
            return own.isValid ? own.color : style[ThemeColor.charts[at]]
        } set: { new in
            while spec.colors.count <= at { spec.colors.append("") }
            guard let rgb = NSColor(new).usingColorSpace(.sRGB) else { return }
            spec.colors[at] = String(format: "%02X%02X%02X", Int((rgb.redComponent * 255).rounded()), Int((rgb.greenComponent * 255).rounded()), Int((rgb.blueComponent * 255).rounded()))
        }
    }
}

/// The segment "Chart" of a result.
struct ResultChartView: View {
    @Bindable var model: ResultChart
    let style: AppStyle
    /// "Add to Metrics Board": the board, or `nil` for a new one.
    var addToBoard: ((UUID?) -> Void)?

    var body: some View {
        GeometryReader { area in
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Picker("Chart type", selection: $model.spec.kind) {
                        ForEach(ChartSpec.Kind.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    .uiID("chart.kind", text: model.spec.kind.rawValue)
                    .padding(.trailing, 6)
                    Picker(model.spec.kind == .pie ? "Slices" : "X", selection: $model.spec.x) {
                        ForEach(model.table.columns, id: \.self) { Text($0).tag($0) }
                        if model.table.index(of: model.spec.x) == nil { Text(model.spec.x.isEmpty ? "Choose..." : model.spec.x).tag(model.spec.x) }
                    }
                    .fixedSize()
                    .uiID("chart.x", text: model.spec.x)
                    HStack(spacing: 5) {
                        Text(model.spec.kind == .pie ? "Size" : "Y")
                        Menu {
                            ForEach(model.table.columns.indices.filter { model.table.kind(of: $0) == .number }, id: \.self) { index in
                                let name = model.table.columns[index]
                                Toggle(name, isOn: Binding(get: { model.spec.ys.contains(name) }, set: { _ in model.toggle(name) }))
                            }
                        } label: {
                            Text(model.spec.ys.isEmpty ? "Choose..." : model.spec.ys.joined(separator: ", ")).lineLimit(1)
                        }
                        .fixedSize()
                        .help("The columns with numbers to draw")
                        .uiID("chart.y", text: model.spec.ys.joined(separator: ", "))
                    }
                    Spacer(minLength: 0)
                    if let message = model.message {
                        Text(message).font(.caption).foregroundStyle(style.secondary).lineLimit(1).help(message).uiID("chart.message", text: message)
                    }
                    icon("Style", "paintpalette", "chart.style") { model.showsStyle = true }
                        .popover(isPresented: $model.showsStyle, arrowEdge: .bottom) {
                            ChartStyleForm(spec: $model.spec, series: model.colored, style: style, minimum: $model.minimumText)
                                .padding(16)
                                .frame(width: 290)
                        }
                    icon("Reset the chart", "arrow.counterclockwise", "chart.reset") { model.reset() }
                    icon("Copy as a comment that draws this chart when the query runs", "text.quote", "chart.comment") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(model.spec.comment, forType: .string)
                        model.message = "Copied. Paste it above the query."
                    }
                    if let addToBoard, let store = MetricsWindowController.store {
                        Menu {
                            ForEach(store.boards) { board in Button(board.name) { addToBoard(board.id) }.disabled(board.isLocked) }
                            if !store.boards.isEmpty { Divider() }
                            Button("New Board") { addToBoard(nil) }
                        } label: { Image(systemName: "rectangle.badge.plus") }
                            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                            .help("Add to Metrics Board")
                            .accessibilityLabel("Add to Metrics Board")
                            .uiID("chart.addToBoard")
                    }
                    icon("Export the chart as a picture", "square.and.arrow.up", "chart.export") {
                        model.export(style: style, size: CGSize(width: max(area.size.width, 700), height: max(area.size.height, 420)))
                    }
                }
                .controlSize(.small)
                .padding(.horizontal, 10)
                .frame(height: 34)
                ThemeSeparator(style: style)
                ChartView(spec: model.spec, data: model.data, style: style, pointed: $model.pointed)
                    .padding(14)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .uiID("chart")
    }

    private func icon(_ title: String, _ symbol: String, _ id: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) { Image(systemName: symbol) }
            .buttonStyle(.borderless)
            .help(title)
            .accessibilityLabel(title)
            .uiID(id)
    }
}
