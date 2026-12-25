import SwiftUI

/// What the item list shows, for every connection; kept on this Mac.
@MainActor
@Observable
public final class SidebarSettings {
    public static let shared = SidebarSettings()

    @ObservationIgnored private let defaults: UserDefaults

    public var showsFunctions: Bool { didSet { defaults.set(showsFunctions, forKey: "sidebar.showsFunctions") } }
    public var showsSequences: Bool { didSet { defaults.set(showsSequences, forKey: "sidebar.showsSequences") } }
    /// The items opened last, above the others.
    public var showsRecent: Bool { didSet { defaults.set(showsRecent, forKey: "sidebar.showsRecent") } }
    public var showsColumns: Bool { didSet { defaults.set(showsColumns, forKey: "sidebar.showsColumns") } }
    /// Off: the columns are in the order of the table.
    public var sortsColumnsByName: Bool { didSet { defaults.set(sortsColumnsByName, forKey: "sidebar.sortsColumnsByName") } }
    public var loadsSystemSchemas: Bool { didSet { defaults.set(loadsSystemSchemas, forKey: "sidebar.loadsSystemSchemas") } }
    /// Read the items of a schema only when it is chosen.
    public var lazyLoadsSchemas: Bool { didSet { defaults.set(lazyLoadsSchemas, forKey: "sidebar.lazyLoadsSchemas") } }
    public var showsTypes: Bool { didSet { defaults.set(showsTypes, forKey: "sidebar.showsTypes") } }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        showsFunctions = defaults.object(forKey: "sidebar.showsFunctions") as? Bool ?? true
        showsSequences = defaults.bool(forKey: "sidebar.showsSequences")
        showsRecent = defaults.bool(forKey: "sidebar.showsRecent")
        showsColumns = defaults.bool(forKey: "sidebar.showsColumns")
        sortsColumnsByName = defaults.bool(forKey: "sidebar.sortsColumnsByName")
        loadsSystemSchemas = defaults.bool(forKey: "sidebar.loadsSystemSchemas")
        lazyLoadsSchemas = defaults.bool(forKey: "sidebar.lazyLoadsSchemas")
        showsTypes = defaults.bool(forKey: "sidebar.showsTypes")
    }

    /// Whether the list shows this section.
    public func shows(_ title: String) -> Bool {
        switch title {
        case "Functions": showsFunctions
        case SidebarLayout.sequences: showsSequences
        case SidebarLayout.types: showsTypes
        default: true
        }
    }
}

/// The bar under the item list.
struct SidebarFooter: View {
    let model: WorkspaceModel
    let style: AppStyle
    @Bindable private var settings = SidebarSettings.shared

    init(model: WorkspaceModel, style: AppStyle) {
        self.model = model
        self.style = style
    }

    var body: some View {
        HStack {
            if let app = model.settings, !app.showsStrip { StripFoldButton(settings: app) }
            if model.hasSchemas, let shown = model.currentSchema {
                Picker("Schema", selection: Binding(get: { shown }, set: { name in Task { await model.showSchema(name) } })) {
                    ForEach(names(with: shown), id: \.self) { Text($0).tag($0) }
                }
                .labelsHidden()
                .controlSize(.small)
                .help("The schema the list shows. Names without a schema mean this one.")
                .uiID("sidebar.schema", text: shown)
                .frame(maxWidth: 170, alignment: .leading)
            }
            Spacer()
            Menu {
                Menu("Settings") {
                    Toggle("Show table columns", isOn: $settings.showsColumns)
                    Menu("Sort table columns") {
                        Picker("Sort table columns", selection: $settings.sortsColumnsByName) {
                            Text("Sort A-Z").tag(true)
                            Text("Sort by Ordinal Position").tag(false)
                        }
                        .pickerStyle(.inline)
                        .labelsHidden()
                    }
                    Toggle("Show recently section", isOn: $settings.showsRecent)
                    if !model.newItemGroups.isEmpty {
                        Toggle("Show function section", isOn: $settings.showsFunctions)
                    }
                    if !model.newObjectGroups.isEmpty {
                        Toggle("Show sequence section", isOn: $settings.showsSequences)
                        Toggle("Show user defined type section", isOn: $settings.showsTypes)
                    }
                    if model.hasSchemas {
                        Divider()
                        Toggle("Load system schemas", isOn: $settings.loadsSystemSchemas)
                        Toggle("Lazy load item in schema", isOn: $settings.lazyLoadsSchemas)
                    }
                }
                Divider()
                Button("Search in Database...") { NSApp.sendAction(#selector(AppCommands.searchInDatabase(_:)), to: nil, from: nil) }
                    .disabled(!model.searchesDatabase)
            } label: {
                Image(systemName: "gearshape")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Settings of the item list")
            .accessibilityLabel("Settings of the item list")
            .uiID("sidebar.settings")
        }
        .padding(.bottom, 8)
        .onChange(of: settings.loadsSystemSchemas) { Task { await model.loadSchemas() } }
        .onChange(of: settings.lazyLoadsSchemas) { model.loadOtherSchemas() }
    }

    /// The chosen schema stays in the popup also when it is not in the list any more.
    private func names(with shown: String) -> [String] {
        let names = model.schemas.map(\.name)
        return names.contains(shown) ? names : [shown] + names
    }
}
