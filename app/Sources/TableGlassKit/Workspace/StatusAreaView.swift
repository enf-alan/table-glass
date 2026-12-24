import Foundation
import SwiftUI

/// The middle of the toolbar: which connection this window is on, in the
/// connection's status colour, with its tag. A click opens the connection info.
struct StatusAreaView: View {
    @Bindable var model: WorkspaceModel
    let appearance: AppearanceStore
    let tagColor: (String) -> HexColor?
    let showInfo: () -> Void
    let reconnect: () -> Void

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
        Button(action: isOff ? reconnect : showInfo) {
            HStack(spacing: 8) {
                if model.isWorking, progress == .spinner {
                    ProgressView().controlSize(.mini).frame(width: 8, height: 8)
                } else {
                    Circle()
                        .fill(dotColor)
                        .frame(width: 8, height: 8)
                        .accessibilityLabel(stateLabel)
                }
                Text(text)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundStyle(style.foreground.color)
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity)
            .frame(height: 26)
            .background(statusColor.opacity(0.22), in: Capsule())
            .overlay(alignment: .bottom) {
                if model.isWorking, progress == .line {
                    ProgressView()
                        .progressViewStyle(.linear)
                        .controlSize(.mini)
                        .tint(statusColor)
                        .padding(.horizontal, 14)
                        .offset(y: 3)
                        .uiID("status.progress")
                }
            }
            .overlay(Capsule().strokeBorder(statusColor.opacity(0.55), lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(isOff ? "\(stateLabel). Click to connect again." : "\(stateLabel). Click for the connection info.")
        .uiID("status", text: text)
    }

    private var progress: ProgressStyle { model.settings?.progressStyle ?? .line }

    /// Without a connection a click connects again.
    private var isOff: Bool {
        switch model.link {
        case .failed, .notConnected: model.canConnect
        default: false
        }
    }

    /// The state of the link is the dot in front, and the tooltip.
    private var text: String { model.statusText }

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

/// What the status area and the window's title say, worded as in the reference app.
public enum StatusWords {
    /// The server as it is named there: "PostgreSQL 18.7", "Mongo 8.3.18".
    static func server(_ version: String) -> String {
        version.hasPrefix("MongoDB ") ? "Mongo " + version.dropFirst(8) : version
    }

    /// "LOCAL | PostgreSQL 18.7 : name : database", without the parts there are none of.
    /// `item` is the table in the front tab ("public.customers"), when there is one.
    public static func status(tag: String, server: String, name: String, database: String, item: String = "") -> String {
        let parts = [Self.server(server), name, database, item].filter { !$0.isEmpty }.joined(separator: " : ")
        return tag.isEmpty ? parts : tag.uppercased() + " | " + parts
    }

    /// "name : database - PostgreSQL 18.7".
    public static func title(server: String, name: String, database: String) -> String {
        let front = [name, database].filter { !$0.isEmpty }.joined(separator: " : ")
        return server.isEmpty ? front : front + " - " + Self.server(server)
    }
}

extension WorkspaceModel {
    /// The database the workspace is on, as the status area names it: none on Redis and Valkey (the reference
    /// app shows none there), the file's name on SQLite.
    var statusDatabase: String {
        let connection = activeConnection
        switch connection.driver {
        case .redis, .valkey: return ""
        case .sqlite: return (connection.filePath as NSString).lastPathComponent
        case .mongodb where connection.database.isEmpty:
            return URL(string: connection.url).map { $0.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")) } ?? ""
        default: return connection.database
        }
    }

    /// The item in the front tab as the status area names it: with its schema on PostgreSQL, the bare name elsewhere.
    var statusItem: String {
        guard case .item(let name)? = selectedTab?.kind else { return "" }
        guard activeConnection.driver == .postgres, let schema = selectedTabID.flatMap({ tabItems[$0] })?.schema, !schema.isEmpty else { return name }
        return schema + "." + name
    }

    public var statusText: String {
        StatusWords.status(tag: connection.tag, server: serverVersion, name: connection.title, database: statusDatabase, item: statusItem)
    }

    public var windowTitle: String {
        StatusWords.title(server: serverVersion, name: connection.title, database: statusDatabase)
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
                row("DB", model.statusDatabase.isEmpty ? model.activeConnection.database : model.statusDatabase)
                row("User", connection.user)
                row("Driver", connection.driver.displayName)
                row("Cipher", model.cipher.isEmpty && model.link == .connected ? "not encrypted" : model.cipher)
                    .uiID("info.cipher", text: model.cipher)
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
                // Any other colour.
                ColorPicker("", selection: Binding(
                    get: { HexColor(connection.statusColor).isValid ? HexColor(connection.statusColor).color : .accentColor },
                    set: { if let hex = NSColor($0).hexText { model.setStatusColor(hex) } }
                ), supportsOpacity: false)
                .labelsHidden()
                .help("Another color")
                .accessibilityLabel("Another status color")
                .uiID("info.color.other")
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
                if let settings = model.settings {
                    GridRow {
                        Text("Progress bar").foregroundStyle(.secondary)
                        Picker("", selection: Bindable(settings).progressStyle) {
                            ForEach(ProgressStyle.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }
                        .labelsHidden()
                        .frame(width: 170)
                        .uiID("info.progressStyle", text: settings.progressStyle.rawValue)
                    }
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

extension NSColor {
    /// "FF9500", without the number sign, as the connection keeps it.
    var hexText: String? {
        guard let color = usingColorSpace(.sRGB) else { return nil }
        func part(_ value: CGFloat) -> Int { Int((min(max(value, 0), 1) * 255).rounded()) }
        return String(format: "%02X%02X%02X", part(color.redComponent), part(color.greenComponent), part(color.blueComponent))
    }
}
