import SwiftUI

/// The themes of a picker, by where they come from. The tags are the ids.
struct ThemeChoices: View {
    let themes: ThemeStore
    let dark: Bool

    var body: some View {
        ForEach(themes.groups(dark: dark), id: \.title) { group in
            Section(group.title) {
                ForEach(group.styles) { style in Text(style.name).tag(style.id) }
            }
        }
    }
}

/// Whether a connection's windows follow the app or are always light or dark.
struct AppearanceChoice: View {
    @Binding var mode: String?
    let id: String

    var body: some View {
        let words = mode == "light" ? "Always light" : mode == "dark" ? "Always dark" : "Same as the app"
        Picker("", selection: $mode) {
            Text("Same as the app").tag(String?.none)
            Text("Always light").tag(String?("light"))
            Text("Always dark").tag(String?("dark"))
        }
        .labelsHidden()
        .frame(width: 170, alignment: .leading)
        .uiID(id, text: words)
    }
}
