import Charts
import SwiftUI

/// A chart in the colours of the style, with a legend for more than one series and the values under the pointer.
struct ChartView: View {
    let spec: ChartSpec
    let data: ChartData
    let style: AppStyle
    /// A picture has no pointer.
    var isStill = false
    @Binding var pointed: String?

    var body: some View {
        if let problem = data.problem {
            Text(problem)
                .font(.callout)
                .foregroundStyle(style.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .chartID("chart.problem", problem, isStill)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                if data.series.count > 1 || spec.kind == .pie { legend }
                switch (spec.kind, data.axis) {
                case (.pie, _): pie
                case (_, .dates): plot { PlottableValue.value(spec.x, $0.date ?? .distantPast) }
                case (_, .numbers): plot { PlottableValue.value(spec.x, $0.number ?? 0) }
                default: words
                }
                if let note = data.note {
                    Text(note).font(.caption).foregroundStyle(style.secondary).chartID("chart.note", note, isStill)
                }
            }
        }
    }

    /// The colour goes with the place of the series, never with its size.
    private func color(_ series: String) -> Color {
        let at = data.series.firstIndex(of: series) ?? 0
        if spec.colors.indices.contains(at), HexColor(spec.colors[at]).isValid { return HexColor(spec.colors[at]).color }
        return style[ThemeColor.charts[at % ThemeColor.charts.count]]
    }

    private var legend: some View {
        HStack(spacing: 14) {
            ForEach(data.series, id: \.self) { name in
                HStack(spacing: 5) {
                    RoundedRectangle(cornerRadius: 2).fill(color(name)).frame(width: 10, height: 10)
                    Text(name).font(.caption).foregroundStyle(style.foreground.color).lineLimit(1)
                    if spec.kind == .pie, spec.showsPieLabels, let point = data.points.first(where: { $0.series == name }) {
                        Text(size(point)).font(.caption.monospacedDigit()).foregroundStyle(style.secondary)
                    }
                }
            }
        }
        .chartID("chart.legend", data.series.joined(separator: ", "), isStill)
    }

    // MARK: Lines and bars

    private var words: some View {
        GeometryReader { area in
            plot(labels: data.shownLabels(spec.labelCount, room: max(Int(area.size.width / (spec.rotation == 0 ? 90 : 34)), 2))) { PlottableValue.value(spec.x, $0.label) }
        }
    }

    private func plot<X: Plottable>(labels: [String]? = nil, _ x: @escaping (ChartData.Point) -> PlottableValue<X>) -> some View {
        Chart {
            ForEach(data.points) { point in
                if spec.kind == .bar {
                    BarMark(x: x(point), y: .value(point.series, point.value), width: data.points.count <= 8 * max(data.series.count, 1) ? .fixed(data.series.count > 1 ? 24 : 44) : .ratio(0.7))
                        .position(by: .value("Series", point.series), span: .ratio(0.72))
                        .foregroundStyle(color(point.series))
                        .cornerRadius(3)
                } else {
                    LineMark(x: x(point), y: .value(point.series, point.value), series: .value("Series", point.series))
                        .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                        .foregroundStyle(color(point.series))
                    // A single value has no line to be seen by.
                    if data.points.count <= 60 {
                        PointMark(x: x(point), y: .value(point.series, point.value)).symbolSize(26).foregroundStyle(color(point.series))
                    }
                }
            }
            if let pointed, let at = data.points.first(where: { $0.label == pointed }), !isStill {
                RuleMark(x: x(at))
                    .lineStyle(StrokeStyle(lineWidth: 1))
                    .foregroundStyle(style.secondary.opacity(0.6))
                    .annotation(position: .top, overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) { tooltip(pointed) }
            }
        }
        .chartLegend(.hidden)
        .chartYScale(domain: range)
        .chartXAxis {
            if let labels {
                AxisMarks(values: labels) { mark(mark: $0) }
            } else {
                AxisMarks(values: .automatic(desiredCount: spec.labelCount > 0 ? spec.labelCount : 6)) { mark(mark: $0) }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading) { mark in
                if spec.showsGrid { AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(style.secondary.opacity(0.35)) }
                AxisValueLabel {
                    if let number = mark.as(Double.self) {
                        // 6M, not 6.0E6.
                        Text(abs(number) >= 10_000 ? number.formatted(.number.notation(.compactName).precision(.significantDigits(1...4))) : number.formatted())
                            .font(.caption).foregroundStyle(style.secondary)
                    }
                }
            }
        }
        .chartOverlay { proxy in
            if !isStill {
                GeometryReader { area in
                    Rectangle().fill(.clear).contentShape(Rectangle())
                        .pointing { place in
                            pointed = place.flatMap { place in proxy.plotFrame.flatMap { nearest(place.x - area[$0].origin.x, proxy) } }
                        }
                }
            }
        }
    }

    private func mark(mark value: AxisValue) -> some AxisMark {
        // One kind of mark; the label is turned as asked.
        AxisValueLabel(anchor: spec.rotation == 0 ? .top : .topTrailing) {
            Group {
                if let word = value.as(String.self) {
                    Text(word.count > 24 ? word.prefix(23) + "…" : word)
                } else if let date = value.as(Date.self) {
                    Text(dateText(date))
                } else if let number = value.as(Double.self) {
                    Text(number.formatted())
                }
            }
            .font(.caption)
            .foregroundStyle(style.secondary)
            .fixedSize()
            .modifier(Turned(degrees: spec.rotation))
        }
    }

    private func dateText(_ date: Date) -> String {
        let dates = data.points.compactMap(\.date)
        let span = (dates.last ?? date).timeIntervalSince(dates.first ?? date)
        var form = Date.FormatStyle(timeZone: DateText.calendar.timeZone)
        form = span < 86400 * 2 ? form.hour().minute() : span < 86400 * 320 ? form.day().month(.abbreviated) : form.month(.abbreviated).year()
        return date.formatted(form)
    }

    /// From zero, unless the values go lower or another start is asked for.
    private var range: ClosedRange<Double> {
        let values = data.points.map(\.value)
        let high = values.max() ?? 1, low = values.min() ?? 0
        var start = spec.minimum ?? min(low, 0)
        // A line far above zero would be flat; a bar must start at zero to be read by its length.
        if spec.kind == .line, spec.minimum == nil, low > 0, high - low < low * 0.5 { start = low - (high - low) * 0.15 }
        let end = spec.minimum == nil ? max(high, 0) : high
        guard end > start else { return start...(start + 1) }
        return start...(end + (end - start) * 0.06)
    }

    private func nearest(_ x: CGFloat, _ proxy: ChartProxy) -> String? {
        switch data.axis {
        case .words: return proxy.value(atX: x, as: String.self)
        case .numbers:
            guard let value = proxy.value(atX: x, as: Double.self) else { return nil }
            return data.points.min { abs(($0.number ?? 0) - value) < abs(($1.number ?? 0) - value) }?.label
        case .dates:
            guard let value = proxy.value(atX: x, as: Date.self) else { return nil }
            return data.points.min { abs(($0.date ?? value).timeIntervalSince(value)) < abs(($1.date ?? value).timeIntervalSince(value)) }?.label
        }
    }

    private func tooltip(_ label: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.caption.weight(.semibold)).lineLimit(2)
            ForEach(data.points.filter { $0.label == label }) { point in
                HStack(spacing: 5) {
                    RoundedRectangle(cornerRadius: 2).fill(color(point.series)).frame(width: 8, height: 8)
                    if spec.kind != .pie { Text(point.series).font(.caption) }
                    Text(point.value.formatted()).font(.caption.monospacedDigit().weight(.medium))
                    if spec.kind == .pie { Text(percent(point)).font(.caption.monospacedDigit()) }
                }
            }
        }
        .foregroundStyle(style.foreground.color)
        .padding(7)
        .background(style.background.color, in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(style.secondary.opacity(0.35)))
        .fixedSize()
        .uiID("chart.tooltip", text: label)
    }

    // MARK: Pie

    private var total: Double { data.points.map(\.value).reduce(0, +) }

    private func percent(_ point: ChartData.Point) -> String {
        (total == 0 ? 0 : point.value / total).formatted(.percent.precision(.fractionLength(0...1)))
    }

    private func size(_ point: ChartData.Point) -> String { spec.showsPercent ? percent(point) : point.value.formatted() }

    private var pie: some View {
        // On a small pie the names would cover the slices; the legend has them, with the sizes.
        GeometryReader { area in ring(labeled: spec.showsPieLabels && min(area.size.width, area.size.height) >= 260) }
    }

    private func ring(labeled: Bool) -> some View {
        Chart(data.points) { point in
            SectorMark(angle: .value(point.series, point.value), innerRadius: .ratio(0.5), angularInset: 1)
                .cornerRadius(3)
                .foregroundStyle(color(point.series))
                .opacity(pointed == nil || pointed == point.label || isStill ? 1 : 0.45)
                .annotation(position: .overlay) {
                    // A narrow slice has no room for words; its name is in the legend.
                    if labeled, total > 0, point.value / total > 0.06 {
                        VStack(spacing: 0) {
                            Text(point.label).font(.caption.weight(.semibold)).lineLimit(1)
                            Text(size(point)).font(.caption.monospacedDigit())
                        }
                        .foregroundStyle(style.foreground.color)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(style.background.color.opacity(0.86), in: RoundedRectangle(cornerRadius: 4))
                    }
                }
        }
        .chartLegend(.hidden)
        .chartOverlay { proxy in
            if !isStill {
                GeometryReader { area in
                    Rectangle().fill(.clear).contentShape(Rectangle())
                        .pointing { place in
                            guard let place, let frame = proxy.plotFrame else { return pointed = nil }
                            let box = area[frame]
                            pointed = slice(at: CGPoint(x: place.x - box.midX, y: place.y - box.midY), radius: min(box.width, box.height) / 2)
                        }
                }
            }
        }
        .overlay { if let pointed, !isStill { tooltip(pointed).allowsHitTesting(false) } }
    }

    private func slice(at place: CGPoint, radius: CGFloat) -> String? {
        guard hypot(place.x, place.y) <= radius, total > 0 else { return nil }
        var turn = atan2(place.x, -place.y) / (2 * .pi)
        if turn < 0 { turn += 1 }
        var passed = 0.0
        for point in data.points {
            passed += point.value / total
            if turn <= passed { return point.label }
        }
        return data.points.last?.label
    }
}

/// Text turned upwards, with the room it then takes, so that nothing cuts it.
private struct Turned: ViewModifier {
    let degrees: Int

    func body(content: Content) -> some View {
        if degrees == 0 { content } else { TurnedBox(angle: Double(degrees) * .pi / 180) { content.rotationEffect(.degrees(-Double(degrees))) } }
    }
}

private struct TurnedBox: Layout {
    let angle: Double

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let size = subviews.first?.sizeThatFits(.unspecified) else { return .zero }
        return CGSize(width: size.width * cos(angle) + size.height * sin(angle), height: size.width * sin(angle) + size.height * cos(angle))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: CGPoint(x: bounds.midX, y: bounds.midY), anchor: .center, proposal: .unspecified)
    }
}

private extension View {
    /// Told where the pointer is, and where a click or a drag goes; `nil` when the pointer has left.
    func pointing(_ tell: @escaping (CGPoint?) -> Void) -> some View {
        onContinuousHover { phase in
            if case .active(let place) = phase { tell(place) } else { tell(nil) }
        }
        .gesture(DragGesture(minimumDistance: 0).onChanged { tell($0.location) })
    }

    /// A picture cannot hold the view that carries the name.
    @MainActor @ViewBuilder func chartID(_ id: String, _ text: String, _ isStill: Bool) -> some View {
        if isStill { self } else { uiID(id, text: text) }
    }
}
