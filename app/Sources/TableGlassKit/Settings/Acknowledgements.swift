import SwiftUI

/// The libraries that are built into the app; `scripts/acknowledgements.py` writes the list at each build.
struct Acknowledgements: Decodable, Sendable {
    struct Library: Decodable, Identifiable, Sendable {
        let name: String
        let version: String
        let licence: String
        let url: String
        let text: Int
        var id: String { "\(name) \(version)" }
    }

    let libraries: [Library]
    let texts: [String]

    static let bundled: Acknowledgements? = Bundle.main.url(forResource: "Acknowledgements", withExtension: "json")
        .flatMap { try? JSONDecoder().decode(Acknowledgements.self, from: Data(contentsOf: $0)) }

    func text(of library: Library) -> String {
        let text = texts.indices.contains(library.text) ? texts[library.text] : ""
        return text.isEmpty ? "\(library.name) is under the licence \(library.licence). Its package holds no text of it; see its web site." : text
    }
}

struct AcknowledgementsView: View {
    @Bindable var model: SettingsModel
    let list: Acknowledgements
    let close: () -> Void

    var body: some View {
        let shown = list.libraries.filter { model.librarySearch.isEmpty || $0.name.localizedCaseInsensitiveContains(model.librarySearch) }
        VStack(alignment: .leading, spacing: 10) {
            Text("Acknowledgements").font(.title3.weight(.semibold))
            Text("TableGlass is built with these \(list.libraries.count) open source libraries.").foregroundStyle(.secondary)
            HStack(alignment: .top, spacing: 12) {
                VStack(spacing: 6) {
                    TextField("Search", text: $model.librarySearch).textFieldStyle(.roundedBorder).uiID("libraries.search")
                    List(selection: $model.library) {
                        ForEach(shown) { library in
                            VStack(alignment: .leading, spacing: 1) {
                                Text(library.id)
                                Text(library.licence).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            .tag(library.id)
                            .uiID("libraries.\(library.name)")
                        }
                    }
                    .listStyle(.bordered)
                    .overlay { if shown.isEmpty { Text("No library with this name").foregroundStyle(.secondary) } }
                }
                .frame(width: 250)
                let picked = list.libraries.first { $0.id == model.library } ?? list.libraries.first
                VStack(alignment: .leading, spacing: 6) {
                    if let picked {
                        if let url = URL(string: picked.url), url.scheme == "https" { Link(picked.url, destination: url).lineLimit(1) }
                        ScrollView {
                            Text(list.text(of: picked)).font(.callout.monospaced()).textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .uiID("libraries.text", text: String(list.text(of: picked).prefix(80)))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            HStack { Spacer(); Button("Done", action: close).keyboardShortcut(.defaultAction).uiID("libraries.done") }
        }
        .padding(18)
        .frame(width: 740, height: 480)
    }
}
