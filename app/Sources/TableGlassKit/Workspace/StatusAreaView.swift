import SwiftUI

/// The middle of the toolbar: which connection this window is on, in the
/// connection's status colour, with its tag. A click opens the connection info.
struct StatusAreaView: View {
    @Bindable var model: WorkspaceModel
    let appearance: AppearanceStore
    let tagColor: (String) -> HexColor?
    let showInfo: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    private var style: AppStyle {
        appearance.style(for: model.connection.look, dark: colorScheme == .dark)
    }

    /// The status colour of the connection, or the style's accent when it has none.
    private var statusColor: Color {
        let own = HexColor(model.connection.statusColor)
        return own.isValid ? own.color : style.accent.color
    }

    var body: some View {
        Button(action: showInfo) {
            HStack(spacing: 8) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 8, height: 8)
                    .accessibilityLabel(stateLabel)
                Text(text)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(style.foreground.color)
                if !model.connection.tag.isEmpty {
                    TagPill(name: model.connection.tag, color: tagColor(model.connection.tag) ?? HexColor("8E8E93"))
                }
            }
            .padding(.horizontal, 12)
            .frame(width: 340, height: 26)
            .background(statusColor.opacity(0.22), in: Capsule())
            .overlay(Capsule().strokeBorder(statusColor.opacity(0.55), lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help("\(stateLabel). Click for the connection info.")
        .uiID("status")
    }

    /// "Name : host : database", without the parts the connection does not have.
    /// The state of the link is the dot in front, and the tooltip.
    private var text: String {
        let connection = model.activeConnection
        var parts = [connection.title]
        if connection.subtitle != connection.title, !connection.subtitle.isEmpty {
            parts.append(connection.subtitle)
        }
        return parts.joined(separator: " : ")
    }

    private var dotColor: Color {
        switch model.link {
        case .connected: Color(red: 0.2, green: 0.78, blue: 0.35)
        case .connecting: Color(red: 1, green: 0.8, blue: 0)
        case .failed: Color(red: 1, green: 0.23, blue: 0.19)
        case .notConnected: style.secondary
        }
    }

    private var stateLabel: String {
        switch model.link {
        case .connected: "Connected"
        case .connecting: "Connecting"
        case .failed: "Connection failed"
        case .notConnected: "Not connected"
        }
    }
}

/// The popover under the status area: what this window is connected to, and the
/// colour and styles kept with the connection.
struct ConnectionInfoView: View {
    @Bindable var model: WorkspaceModel
    let appearance: AppearanceStore
    let edit: () -> Void
    let reconnect: () -> Void
    let disconnect: () -> Void

    private static let presets = ["FF3B30", "FF9500", "FFCC00", "34C759", "007AFF"]

    var body: some View {
        let connection = model.connection
        VStack(alignment: .leading, spacing: 12) {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                row("Host", connection.driver == .sqlite ? connection.filePath : connection.host)
                row("Server", model.serverVersion.isEmpty ? "not connected" : model.serverVersion)
                row("DB", connection.database)
                row("User", connection.user)
                row("Driver", connection.driver.displayName)
                row("Cipher", "")
            }

            HStack(spacing: 8) {
                ForEach(Self.presets, id: \.self) { hex in
                    Button {
                        model.setStatusColor(connection.statusColor == hex ? "" : hex)
                    } label: {
                        Circle()
                            .fill(HexColor(hex).color)
                            .frame(width: 18, height: 18)
                            .overlay(Circle().strokeBorder(.primary.opacity(connection.statusColor == hex ? 0.9 : 0), lineWidth: 2).padding(-3))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Status color \(hex)")
                    .uiID("info.color.\(hex)")
                }
            }

            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                GridRow {
                    Text("Light style").foregroundStyle(.secondary)
                    stylePicker(AppStyle.light, chosen: appearance.style(for: connection.look, dark: false))
                        .uiID("info.lightStyle")
                }
                GridRow {
                    Text("Dark style").foregroundStyle(.secondary)
                    stylePicker(AppStyle.dark, chosen: appearance.style(for: connection.look, dark: true))
                        .uiID("info.darkStyle")
                }
            }

            HStack {
                Button("Edit", action: edit)
                    .uiID("info.edit")
                Spacer()
                Button("Reconnect", action: reconnect)
                    .disabled(!model.canConnect)
                    .uiID("info.reconnect")
                Button("Disconnect", action: disconnect)
                    .disabled(model.link == .notConnected)
                    .uiID("info.disconnect")
            }
        }
        .padding(16)
        .frame(width: 330)
    }

    private func row(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label)
                .foregroundStyle(.secondary)
            Text(value.isEmpty ? "–" : value)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
        }
    }

    private func stylePicker(_ styles: [AppStyle], chosen: AppStyle) -> some View {
        Picker("", selection: Binding(
            get: { chosen.id },
            set: { id in
                if let style = AppStyle.named(id) {
                    model.setStyle(style)
                }
            }
        )) {
            ForEach(styles, id: \.id) { style in
                Text(style.name).tag(style.id)
            }
        }
        .labelsHidden()
        .frame(width: 170)
    }
}
