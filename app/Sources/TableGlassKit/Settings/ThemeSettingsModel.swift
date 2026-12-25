import AppKit
import Observation
import UniformTypeIdentifiers

/// What Preferences > Fonts & Themes shows and asks.
@MainActor
@Observable
public final class ThemeSettingsModel {
    public enum Tab: String, CaseIterable, Sendable {
        case themes = "Themes"
        case editor = "SQL Editor"
        case table = "Data Table"
        case application = "Application"

        var group: ThemeColor.Group? {
            switch self {
            case .themes: nil
            case .editor: .editor
            case .table: .table
            case .application: .application
            }
        }
    }

    /// The Git sheet.
    public struct GitForm: Equatable {
        public var source = ThemeRepository.Source(url: "")
        public var isWorking = false
        public var problem: String?
    }

    public enum RepositoryState: Equatable, Sendable {
        case checking, updating, current, outdated
        case failed(String)
    }

    /// Something that is asked before it is done.
    public enum Question: Equatable {
        case deleteTheme(id: String, name: String, facts: String)
        case deleteRepository(id: String, facts: String)
        case restoreDefaults
    }

    public var tab = Tab.themes { didSet { drafts = [:] } }
    /// The theme whose colours the other tabs change; `nil` is the one in use.
    public var editedID: String? { didSet { drafts = [:] } }
    /// What is typed in a colour's field and not a colour yet.
    public var drafts: [ThemeColor: String] = [:]
    public var git: GitForm?
    public var info: ThemeRepository.Source?
    public private(set) var infoID: String?
    public var question: Question?
    public private(set) var states: [String: RepositoryState] = [:]
    /// A line that says what was done.
    public var note: String?

    @ObservationIgnored public let themes: ThemeStore
    @ObservationIgnored var runner = ThemeGit()
    @ObservationIgnored private var installing: Task<Void, Never>?

    public init(themes: ThemeStore? = nil) {
        self.themes = themes ?? .shared
        #if DEBUG
        // Tried out with a repository on this Mac, so that nothing goes over the network.
        if UserDefaults.standard.string(forKey: "debug.driver") != nil { runner.protocols += ":file" }
        #endif
    }

    // MARK: Colours

    public func text(of key: ThemeColor, in style: AppStyle) -> String { drafts[key] ?? "#" + style.hex(key).hex }

    /// A colour counts as soon as it is whole.
    public func type(_ text: String, for key: ThemeColor, in id: String) {
        drafts[key] = text
        if HexColor(text).isValid { themes.set(key, to: HexColor(text), in: id) }
    }

    public func isWrong(_ key: ThemeColor) -> Bool { drafts[key].map { !HexColor($0).isValid } ?? false }

    public func endTyping(_ key: ThemeColor) {
        if !isWrong(key) { drafts[key] = nil }
    }

    // MARK: Own themes

    public func duplicate(_ id: String) {
        guard let copy = themes.duplicate(id) else { return }
        note = "\"\(copy.name)\" was added under Custom."
        editedID = copy.id
    }

    public func askDelete(_ style: AppStyle) {
        question = .deleteTheme(id: style.id, name: style.name, facts: "\(style.isDark ? "Dark" : "Light") theme. It goes to the Trash.")
    }

    public func askDelete(_ repository: ThemeRepository) {
        question = .deleteRepository(id: repository.id, facts: "\(Self.count(repository.styles.count)) from \(repository.source.url). It goes to the Trash.")
    }

    static func count(_ number: Int) -> String { "\(number) theme\(number == 1 ? "" : "s")" }

    public func confirm(fonts: FontSettings? = nil, appearance: AppearanceStore? = nil) {
        defer { question = nil }
        switch question {
        case .deleteTheme(let id, let name, _):
            themes.delete(id)
            if editedID == id { editedID = nil }
            if themes.problem == nil { note = "\"\(name)\" was deleted." }
        case .deleteRepository(let id, _):
            guard let repository = themes.repositories.first(where: { $0.id == id }) else { return }
            do {
                try runner.delete(repository, trash: themes.trash)
                states[id] = nil
                if editedID?.hasPrefix("git:\(id)/") == true { editedID = nil }
                themes.loadRepositories()
                note = "\"\(id)\" was deleted."
            } catch { themes.problem = "The repository could not be deleted: \(error.localizedDescription)" }
        case .restoreDefaults:
            themes.restoreDefaults()
            drafts = [:]
            (fonts ?? .shared).restoreDefaults()
            if let appearance {
                appearance.lightStyle = .standardLight
                appearance.darkStyle = .standardDark
                appearance.mode = .auto
            }
            note = "Colors, fonts and spacing are back to their defaults."
        case nil: break
        }
    }

    // MARK: Files

    private func pick(_ panel: NSOpenPanel) -> [URL]? {
        #if DEBUG
        if let url = DebugDriver.panelURL() { return [url] }
        #endif
        return panel.runModal() == .OK ? panel.urls : nil
    }

    public func importFiles() {
        tab = .themes
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.json]
        panel.prompt = "Import"
        panel.message = "Choose theme files, or folders with theme files in them."
        guard let urls = pick(panel) else { return }
        let added = themes.importThemes(urls)
        if let first = added.first {
            note = "\(Self.count(added.count)) imported."
        }
    }

    public func export(_ style: AppStyle) {
        var target: URL?
        #if DEBUG
        target = DebugDriver.panelURL()
        #endif
        if target == nil {
            let panel = NSSavePanel()
            panel.nameFieldStringValue = ThemeFile.fileName(style.name) + ".json"
            panel.allowedContentTypes = [.json]
            guard panel.runModal() == .OK else { return }
            target = panel.url
        }
        guard let target else { return }
        do {
            try themes.export(style.id, to: target)
            note = "\"\(style.name)\" was exported to \(target.lastPathComponent)."
        } catch { themes.problem = "The theme could not be exported: \(error.localizedDescription)" }
    }

    public func exportAll() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Export"
        panel.message = "A folder with one file for each theme is made here."
        guard let folder = pick(panel)?.first else { return }
        do {
            let made = try themes.exportAll(into: folder)
            note = "\(Self.count(themes.all.count)) exported to \(made.lastPathComponent)."
        } catch { themes.problem = "The themes could not be exported: \(error.localizedDescription)" }
    }

    // MARK: Git

    public func showGit() {
        tab = .themes
        git = GitForm()
    }

    public func install() {
        guard let form = git, !form.isWorking, let parent = themes.repositoriesFolder else { return }
        git?.isWorking = true
        git?.problem = nil
        installing = Task {
            do {
                let repository = try await runner.install(form.source, in: parent)
                themes.loadRepositories()
                states[repository.id] = .current
                note = "\"\(repository.name)\" was installed with \(Self.count(repository.styles.count))."
                git = nil
            } catch is CancellationError {
                git?.isWorking = false
            } catch {
                git?.isWorking = false
                git?.problem = error.localizedDescription
            }
        }
    }

    /// Stops a clone, or closes the sheet.
    public func cancelGit() {
        if git?.isWorking == true { installing?.cancel() } else { git = nil }
    }

    func waitForInstall() async { await installing?.value }

    public func checkForUpdates() async {
        for repository in themes.repositories where states[repository.id] == nil { await check(repository) }
    }

    public func check(_ repository: ThemeRepository) async {
        states[repository.id] = .checking
        do { states[repository.id] = try await runner.hasUpdate(repository) ? .outdated : .current } catch {
            states[repository.id] = .failed(error.localizedDescription)
        }
    }

    public func update(_ repository: ThemeRepository) async {
        guard states[repository.id] != .updating else { return }
        states[repository.id] = .updating
        do {
            let updated = try await runner.update(repository)
            themes.loadRepositories()
            states[repository.id] = .current
            note = "\"\(updated.name)\" is up to date with \(Self.count(updated.styles.count))."
        } catch { states[repository.id] = .failed(error.localizedDescription) }
    }

    public func showInfo(_ repository: ThemeRepository) {
        infoID = repository.id
        info = repository.source
    }

    /// "Apply & Update" of the information sheet.
    public func applyInfo() async {
        guard let info, let infoID, var repository = themes.repositories.first(where: { $0.id == infoID }) else { return }
        repository.source = info
        repository.source.ref = info.pull == .standard ? "" : info.ref.trimmingCharacters(in: .whitespacesAndNewlines)
        self.info = nil
        await update(repository)
    }
}
