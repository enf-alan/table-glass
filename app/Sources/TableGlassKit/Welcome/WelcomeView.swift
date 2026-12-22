import SwiftUI

/// The launch window's content.
///
/// For now it shows that the app, the Rust core and the see-through window work
/// together. The connection list replaces it in the app-shell phase.
struct WelcomeView: View {
    // Model objects, not `@State`: SwiftUI's `@State` needs a compiler plugin that
    // only Xcode ships, and this project also builds with the Command Line Tools.
    let model: WelcomeModel
    @Bindable var store: AppearanceStore

    var body: some View {
        HStack(spacing: 0) {
            identity
                .frame(width: 280)
                .frame(maxHeight: .infinity)

            VStack(alignment: .leading, spacing: 20) {
                engineList
                Divider()
                transparency
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .padding([.vertical, .trailing], 16)
        }
        .frame(minWidth: 760, minHeight: 460)
        .ignoresSafeArea()
        .task { await model.load() }
    }

    private var identity: some View {
        VStack(spacing: 10) {
            Image(systemName: "tablecells")
                .font(.system(size: 64, weight: .light))
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            Text("TableGlass")
                .font(.largeTitle.weight(.semibold))
            VStack(spacing: 2) {
                Text("Version \(TableGlassApp.version) · core \(model.coreVersion)")
                Text("SQLite \(model.sqliteVersion.text)")
                    .accessibilityIdentifier("welcome.sqliteVersion")
            }
            .font(.callout)
            .foregroundStyle(.secondary)
        }
    }

    private var engineList: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Databases")
                .font(.headline)
            ForEach(model.engines, id: \.name) { info in
                HStack {
                    Text(info.name)
                    Spacer()
                    // `String(port)`, because a number put straight into `Text` gets a thousands separator.
                    Text(info.defaultPort.map { "port " + String($0) } ?? "file")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
        }
    }

    private var transparency: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Window")
                    .font(.headline)
                Spacer()
                Button("Reset") { store.resetToStandard() }
                    .disabled(store.appearance == .standard)
            }
            sliderRow(
                title: "Opacity",
                value: Binding(
                    get: { store.appearance.opacity * 100 },
                    set: { store.appearance = WindowAppearance(opacity: $0 / 100, blur: store.appearance.blur) }
                ),
                range: WindowAppearance.opacityRange.lowerBound * 100...WindowAppearance.opacityRange.upperBound * 100,
                step: 5,
                unit: "%"
            )
            sliderRow(
                title: "Blur",
                value: Binding(
                    get: { store.appearance.blur },
                    set: { store.appearance = WindowAppearance(opacity: store.appearance.opacity, blur: $0) }
                ),
                range: WindowAppearance.blurRange,
                step: 1,
                unit: ""
            )
        }
    }

    private func sliderRow(
        title: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double,
        unit: String
    ) -> some View {
        HStack(spacing: 12) {
            Text(title)
                .frame(width: 60, alignment: .leading)
            Slider(value: value, in: range, step: step)
                .accessibilityLabel(title)
            Text("\(Int(value.wrappedValue.rounded()))\(unit)")
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 44, alignment: .trailing)
        }
    }
}
