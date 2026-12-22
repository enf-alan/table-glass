import AppKit
import SwiftUI

/// The Preferences window.
@MainActor
final class SettingsWindowController: NSWindowController {
    init(appearanceStore: AppearanceStore) {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 360),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Preferences"
        window.isReleasedWhenClosed = false
        let host = NSHostingController(rootView: SettingsView(appearance: appearanceStore))
        host.sizingOptions = [.preferredContentSize]
        window.contentViewController = host
        window.center()
        window.setFrameAutosaveName("SettingsWindow")
        super.init(window: window)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("SettingsWindowController is created in code")
    }
}

/// Fonts & Themes: the look of windows that have no look of their own.
struct SettingsView: View {
    @Bindable var appearance: AppearanceStore

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Fonts & Themes")
                .font(.title3.weight(.semibold))

            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 12) {
                GridRow {
                    Text("Light style")
                    stylePicker($appearance.lightStyle, styles: AppStyle.light)
                        .uiID("settings.lightStyle")
                }
                GridRow {
                    Text("Dark style")
                    stylePicker($appearance.darkStyle, styles: AppStyle.dark)
                        .uiID("settings.darkStyle")
                }
                GridRow {
                    Text("Opacity")
                    slider(
                        value: Binding(
                            get: { appearance.appearance.opacity * 100 },
                            set: { appearance.appearance = WindowAppearance(opacity: $0 / 100, blur: appearance.appearance.blur) }
                        ),
                        range: WindowAppearance.opacityRange.lowerBound * 100...WindowAppearance.opacityRange.upperBound * 100,
                        text: "\(Int((appearance.appearance.opacity * 100).rounded()))%", id: "settings.opacity"
                    )
                }
                GridRow {
                    Text("Blur")
                    slider(
                        value: Binding(
                            get: { appearance.appearance.blur },
                            set: { appearance.appearance = WindowAppearance(opacity: appearance.appearance.opacity, blur: $0) }
                        ),
                        range: WindowAppearance.blurRange,
                        text: "\(Int(appearance.appearance.blur.rounded()))", id: "settings.blur"
                    )
                }
            }

            Text("A connection can have its own styles, opacity and blur: set them in its connection form. "
                + "With \"Reduce transparency\" on in macOS, windows are solid.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Spacer()
                Button("Reset to standard") { appearance.resetToStandard() }
                    .uiID("settings.reset")
            }
        }
        .padding(24)
        .frame(width: 520)
    }

    private func stylePicker(_ selection: Binding<AppStyle>, styles: [AppStyle]) -> some View {
        Picker("", selection: Binding(
            get: { selection.wrappedValue.id },
            set: { id in
                if let style = AppStyle.named(id) {
                    selection.wrappedValue = style
                }
            }
        )) {
            ForEach(styles, id: \.id) { style in
                Text(style.name).tag(style.id)
            }
        }
        .labelsHidden()
        .frame(width: 200)
    }

    private func slider(value: Binding<Double>, range: ClosedRange<Double>, text: String, id: String) -> some View {
        HStack(spacing: 10) {
            Slider(value: value, in: range)
                .frame(width: 260)
                .uiID(id)
            Text(text)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 44, alignment: .trailing)
                .uiID("\(id).value")
        }
    }
}
