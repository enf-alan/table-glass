import SwiftUI

/// What the item list shows, for every connection; kept on this Mac.
@MainActor
@Observable
public final class SidebarSettings {
    public static let shared = SidebarSettings()

    @ObservationIgnored private let defaults: UserDefaults

    public var showsFunctions: Bool { didSet { defaults.set(showsFunctions, forKey: "sidebar.showsFunctions") } }
    public var showsSequences: Bool { didSet { defaults.set(showsSequences, forKey: "sidebar.showsSequences") } }
    public var showsTypes: Bool { didSet { defaults.set(showsTypes, forKey: "sidebar.showsTypes") } }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        showsFunctions = defaults.object(forKey: "sidebar.showsFunctions") as? Bool ?? true
        showsSequences = defaults.bool(forKey: "sidebar.showsSequences")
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
            Spacer()
            Menu {
                Menu("Settings") {
                    if !model.newItemGroups.isEmpty {
                        Toggle("Show function section", isOn: $settings.showsFunctions)
                    }
                    if !model.newObjectGroups.isEmpty {
                        Toggle("Show sequence section", isOn: $settings.showsSequences)
                        Toggle("Show user defined type section", isOn: $settings.showsTypes)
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
    }
}
