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

    /// A connection that is off or failed shows in the theme's colours for that.
    private var fill: Color {
        switch model.link {
        case .failed: style[.statusError]
        case .connecting: style[.statusReconnecting]
        case .notConnected: style[.statusDisconnected]
        case .connected: HexColor(model.connection.statusColor).isValid ? statusColor.opacity(0.22) : style[.statusBackground]
        }
    }

    private var edge: Color {
        guard model.link == .connected else { return style[.statusBorder] }
        return HexColor(model.connection.statusColor).isValid ? statusColor.opacity(0.55) : style[.statusBorder]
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
            .padding(.leading, 12)
            .padding(.trailing, model.networkStats.lastMs == nil ? 12 : 58)
            .frame(maxWidth: .infinity)
            .frame(height: 26)
            .background(fill, in: Capsule())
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
            .overlay(Capsule().strokeBorder(edge, lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(isOff ? "\(stateLabel). Click to connect again." : "\(stateLabel). Click for the connection info.")
        .uiID("status", text: text)
        .overlay(alignment: .trailing) {
            if model.link == .connected, model.networkStats.lastMs != nil { NetworkStatsButton(model: model, style: style) }
        }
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
        case .connected: style[.success]
        case .connecting: Color(red: 1, green: 0.8, blue: 0)
        case .failed: style[.failure]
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

/// The time of the last statement, and under a click what all of them took.
private struct NetworkStatsButton: View {
    @Bindable var model: WorkspaceModel
    let style: AppStyle

    var body: some View {
        let stats = model.networkStats
        Button { model.showsNetworkStats.toggle() } label: {
            Text(NetworkStats.text(stats.lastMs))
                .font(.caption.monospacedDigit())
                .foregroundStyle(style.secondary)
                .padding(.horizontal, 10)
                .frame(height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Network stats")
        .accessibilityLabel("Network stats")
        .uiID("status.network", text: NetworkStats.text(stats.lastMs))
        .popover(isPresented: $model.showsNetworkStats, arrowEdge: .bottom) { NetworkStatsView(model: model) }
    }
}

private struct NetworkStatsView: View {
    let model: WorkspaceModel

    var body: some View {
        let stats = model.networkStats
        VStack(alignment: .leading, spacing: 10) {
            Text("Network stats").font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 6) {
                row("Round trip", NetworkStats.text(stats.roundTripMs), "network.roundTrip")
                row("Last statement", NetworkStats.text(stats.lastMs), "network.last")
                row("Average", NetworkStats.text(stats.averageMs), "network.average")
                row("Slowest", NetworkStats.text(stats.count == 0 ? nil : stats.slowestMs), "network.slowest")
                row("Statements", stats.count.formatted(), "network.count")
                row("Failed", stats.failures.formatted(), "network.failures")
            }
            Text("Since this connection was opened. The times include the network.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(width: 250, alignment: .leading)
        .task {
            // Measured again while the window is open.
            while !Task.isCancelled {
                await model.measureRoundTrip()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func row(_ title: String, _ value: String, _ id: String) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary)
            Text(value).monospacedDigit().gridColumnAlignment(.trailing).uiID(id, text: value)
        }
        .font(.callout)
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

/// The status area of the workspace in front.
struct WindowStatusArea: View {
    let window: WindowWorkspaces
    let appearance: AppearanceStore
    let tagColor: (String) -> HexColor?
    let showInfo: () -> Void
    let reconnect: () -> Void

    var body: some View {
        StatusAreaView(model: window.current, appearance: appearance, tagColor: tagColor, showInfo: showInfo, reconnect: reconnect)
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

    @Environment(\.colorScheme) private var colorScheme
    /// The five of the theme.
    private var presets: [String] {
        let style = appearance.style(for: model.connection.look, dark: colorScheme == .dark)
        return ThemeColor.connections.map { style.hex($0).hex }
    }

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
                ForEach(presets, id: \.self) { hex in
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
                    Text("Appearance").foregroundStyle(.secondary)
                    AppearanceChoice(mode: Binding(get: { connection.look.mode }, set: { model.setAppearance($0) }), id: "info.appearance")
                }
                GridRow {
                    Text("Light style").foregroundStyle(.secondary)
                    stylePicker(dark: false, chosen: appearance.style(for: connection.look, dark: false))
                        .uiID("info.lightStyle")
                }
                GridRow {
                    Text("Dark style").foregroundStyle(.secondary)
                    stylePicker(dark: true, chosen: appearance.style(for: connection.look, dark: true))
                        .uiID("info.darkStyle")
                }
                if let settings = model.settings {
                    GridRow {
                        Text("Progress bar").foregroundStyle(.secondary)
                        Picker("", selection: Bindable(settings).progressStyle) {
                            ForEach(ProgressStyle.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }
                        .labelsHidden()
                        .frame(width: 170, alignment: .leading)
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

    private func stylePicker(dark: Bool, chosen: AppStyle) -> some View {
        Picker("", selection: Binding(
            get: { chosen.id },
            set: { id in
                if let style = appearance.themes.style(id) {
                    model.setStyle(style)
                }
            }
        )) {
            ThemeChoices(themes: appearance.themes, dark: dark)
        }
        .labelsHidden()
        .frame(width: 170, alignment: .leading)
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
