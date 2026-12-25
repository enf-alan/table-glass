import AppKit
import Foundation
import Testing
@testable import TableGlassKit

@MainActor
struct ThemeTests {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("themes-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func defaults() -> UserDefaults { UserDefaults(suiteName: testSuite("themes-\(UUID().uuidString)"))! }

    // MARK: Colours

    @Test func colorsWithEightDigitsAreSeeThrough() {
        #expect(HexColor("#11223380").isValid)
        #expect(abs(HexColor("11223380").alpha - 0.5) < 0.01)
        #expect(HexColor("112233").alpha == 1)
        #expect(!HexColor("1122334").isValid)
        #expect(!HexColor("+12233").isValid)
        #expect(HexColor(HexColor("112233").alpha(0.5).nsColor).hex == "11223380")
    }

    @Test func everyColorHasALabelAndAPlace() {
        #expect(Set(ThemeColor.allCases.map(\.label)).count == ThemeColor.allCases.count)
        #expect(ThemeColor.Group.allCases.reduce(0) { $0 + ThemeColor.all(in: $1).count } == ThemeColor.allCases.count)
        for style in AppStyle.all + AppStyle.system {
            for key in ThemeColor.allCases { #expect(style.hex(key).isValid, "\(style.name) \(key.rawValue)") }
        }
    }

    @Test func aColorOfTheThemeReplacesWhatFollowsFromIt() {
        let style = AppStyle.dracula.applying([.accent: HexColor("FF0000"), .comment: HexColor("00FF00"), .keyword: HexColor("nonsense")])
        #expect(style.hex(.cellBorder).hex == "FF0000")
        #expect(style.hex(.comment).hex == "00FF00")
        #expect(style.hex(.keyword) == AppStyle.dracula.keyword)
        #expect(AppStyle.dracula.applying([.windowBackground: HexColor("01020380")]).background.hex == "010203")
    }

    // MARK: Files

    @Test func themesAreKeptAsFiles() throws {
        let folder = try folder()
        let store = ThemeStore(folder: folder)
        let copy = try #require(store.duplicate("dracula"))
        #expect(copy.name == "Dracula copy")
        #expect(copy.isDark)
        store.set(.comment, to: HexColor("123456"), in: copy.id)
        store.rename(copy.id, to: "Night / Shift")
        #expect(store.duplicate("dracula")?.name == "Dracula copy")

        let again = ThemeStore(folder: folder)
        #expect(again.custom.map(\.name) == ["Dracula copy", "Night / Shift"])
        let kept = try #require(again.style(copy.id))
        #expect(kept.hex(.comment).hex == "123456")
        #expect(kept.background == AppStyle.dracula.background)
        #expect(again.isChanged(.comment, in: copy.id))
        again.set(.comment, to: nil, in: copy.id)
        #expect(again.style(copy.id)?.hex(.comment) == AppStyle.dracula.muted)
    }

    @Test func colorsOfBuiltInThemesGoBack() throws {
        let folder = try folder()
        let store = ThemeStore(folder: folder)
        store.set(.accent, to: HexColor("ABCDEF"), in: "nord")
        let own = try #require(store.duplicate("nord"))
        #expect(ThemeStore(folder: folder).style("nord")?.accent.hex == "ABCDEF")
        store.restoreDefaults()
        #expect(ThemeStore(folder: folder).style("nord") == AppStyle.nord)
        // Custom themes keep theirs.
        #expect(ThemeStore(folder: folder).style(own.id)?.accent.hex == "ABCDEF")
    }

    @Test func anExportedThemeComesBackTheSame() throws {
        let store = ThemeStore(folder: try folder())
        store.set(.oddRow, to: HexColor("11111140"), in: "github-light")
        let out = try folder()
        let made = try store.exportAll(into: out)
        #expect(ThemeStore.themeFiles(in: made).count == 12)
        #expect(try store.exportAll(into: out).lastPathComponent == "themes 2")

        let other = ThemeStore(folder: try folder())
        let added = other.importThemes([made])
        #expect(added.count == 12)
        #expect(other.problem == nil)
        // Names that are taken get a number.
        let names = Set(other.all.map { $0.name.lowercased() }).count
        let builtIn = Set(AppStyle.all.map { $0.name.lowercased() }).count
        #expect(names == builtIn + 14)
        let source = try #require(store.style("github-light"))
        let back = try #require(added.first { $0.name.hasPrefix(source.name) && !$0.isDark })
        for key in ThemeColor.allCases { #expect(back.hex(key) == source.hex(key), "\(key.rawValue)") }
    }

    @Test func filesThatAreNoThemesAreRefused() throws {
        let folder = try folder()
        let store = ThemeStore(folder: try self.folder())
        for (name, text, words) in [
            ("a", "[1]", "is not a theme"), ("b", #"{"name": "  "}"#, "has no name"), ("c", #"{"name": "x", "base": "sepia"}"#, "builds on"),
            ("d", #"{"name": "x", "colors": {"app.accent": "blue"}}"#, "is not a color"),
        ] {
            let url = folder.appendingPathComponent(name + ".json")
            try Data(text.utf8).write(to: url)
            #expect(store.importThemes([url]).isEmpty)
            #expect(store.problem?.contains(words) == true, "\(store.problem ?? "nothing")")
        }
        #expect(store.importThemes([try self.folder()]).isEmpty)
        #expect(store.problem?.contains("holds no theme files") == true)
        // Colours of a later version are passed over.
        let url = folder.appendingPathComponent("e.json")
        try Data(##"{"name": "Later", "base": "light", "colors": {"new.thing": "?", "app.accent": "#010203"}}"##.utf8).write(to: url)
        #expect(store.importThemes([url]).first?.accent.hex == "010203")
    }

    @Test func aThemeThatIsGoneFallsBack() throws {
        let store = ThemeStore(folder: try folder())
        let appearance = AppearanceStore(defaults: defaults(), themes: store)
        store.trash = { try FileManager.default.removeItem(at: $0) }
        let copy = try #require(store.duplicate("nord"))
        appearance.darkStyle = copy
        #expect(appearance.style(for: nil, dark: true).id == copy.id)
        #expect(appearance.style(for: ConnectionLook(darkStyle: "custom:gone"), dark: true).id == copy.id)
        // A light theme is not used for dark windows.
        #expect(appearance.style(for: ConnectionLook(darkStyle: "github-light"), dark: true).id == copy.id)
        store.delete(copy.id)
        #expect(appearance.darkStyle.id == AppStyle.standardDark.id)
    }

    @Test func aConnectionCanBeAlwaysDark() throws {
        var look = ConnectionLook(darkStyle: "nord")
        #expect(AppearanceStore.mode(of: look) == nil)
        look.mode = "dark"
        #expect(AppearanceStore.isDark(look))
        look.mode = "light"
        #expect(!AppearanceStore.isDark(look))
        let kept = try JSONDecoder().decode(ConnectionLook.self, from: JSONEncoder().encode(look))
        #expect(kept == look)
        look.mode = "something newer"
        #expect(AppearanceStore.mode(of: look) == nil)
    }

    // MARK: Git

    private func git(_ arguments: String..., in folder: URL) async throws {
        var runner = ThemeGit()
        runner.protocols = "file"
        try await runner.run(["-c", "user.name=Test Author", "-c", "user.email=test@example.com", "-c", "commit.gpgsign=false", "-c", "tag.gpgsign=false"] + arguments, in: folder)
    }

    private func write(_ name: String, accent: String, in repository: URL) throws {
        try Data(#"{"name": "\#(name)", "base": "dark", "colors": {"app.accent": "\#(accent)"}}"#.utf8).write(to: repository.appendingPathComponent(name + ".json"))
    }

    private func repository() async throws -> URL {
        let origin = try folder().appendingPathComponent("my-themes")
        try FileManager.default.createDirectory(at: origin, withIntermediateDirectories: true)
        try await git("init", "--quiet", "--initial-branch=main", in: origin)
        try write("Sea", accent: "#0000FF", in: origin)
        try Data("{}".utf8).write(to: origin.appendingPathComponent("package.json"))
        try await git("add", ".", in: origin)
        try await git("commit", "--quiet", "-m", "one", in: origin)
        try await git("tag", "v1", in: origin)
        return origin
    }

    @Test(.enabled(if: ThemeGit.program() != nil)) func aRepositoryIsInstalledUpdatedAndDeleted() async throws {
        let origin = try await repository()
        let store = ThemeStore(folder: try folder())
        store.trash = { try FileManager.default.removeItem(at: $0) }
        let model = ThemeSettingsModel(themes: store)
        model.runner.protocols = "file"
        model.showGit()
        model.git?.source.url = "file://" + origin.path
        model.install()
        await model.waitForInstall()
        #expect(model.git == nil, "\(model.git?.problem ?? "")")
        let installed = try #require(store.repositories.first)
        #expect(installed.name == "my-themes")
        #expect(installed.styles.map(\.name) == ["Sea"])
        #expect(installed.source.author == "Test Author")
        #expect(store.style("git:my-themes/Sea.json")?.accent.hex == "0000FF")

        // Installing it again says so.
        model.showGit()
        model.git?.source.url = "file://" + origin.path + "/"
        model.install()
        await model.waitForInstall()
        #expect(model.git?.problem?.contains("installed already") == true)
        model.git = nil

        await model.check(installed)
        #expect(model.states["my-themes"] == .current)
        try write("Sea", accent: "#00FF00", in: origin)
        try write("Sun", accent: "#FFFF00", in: origin)
        try await git("add", ".", in: origin)
        try await git("commit", "--quiet", "-m", "two", in: origin)
        await model.check(installed)
        #expect(model.states["my-themes"] == .outdated)
        await model.update(installed)
        #expect(model.states["my-themes"] == .current)
        #expect(store.repositories.first?.styles.map(\.name) == ["Sea", "Sun"])
        #expect(store.style("git:my-themes/Sea.json")?.accent.hex == "00FF00")

        // Back to the tag, and to the pinned second change.
        model.showInfo(try #require(store.repositories.first))
        model.info?.pull = .tag
        model.info?.ref = "v1"
        await model.applyInfo()
        #expect(store.repositories.first?.styles.map(\.name) == ["Sea"])
        model.showInfo(try #require(store.repositories.first))
        model.info?.pull = .revision
        model.info?.ref = "main~0"
        await model.applyInfo()
        #expect(model.states["my-themes"] == .failed("A revision is given by the id of its commit, like 1a2b3c4."))
        model.showInfo(try #require(store.repositories.first))
        model.info?.pull = .revision
        model.info?.ref = "0123456789abcdef"
        await model.applyInfo()
        #expect(model.states["my-themes"] == .failed("This revision is not in the repository."))
        let newest = try await model.runner.run(["rev-parse", "HEAD"], in: origin)
        model.showInfo(try #require(store.repositories.first))
        model.info?.pull = .revision
        model.info?.ref = String(newest.prefix(10))
        await model.applyInfo()
        #expect(model.states["my-themes"] == .current)
        #expect(store.repositories.first?.styles.map(\.name) == ["Sea", "Sun"])
        model.showInfo(try #require(store.repositories.first))
        model.info?.pull = .branch
        model.info?.ref = "main"
        await model.applyInfo()
        #expect(store.repositories.first?.source.pull == .branch)

        // Files changed on this Mac are not thrown away.
        try write("Sea", accent: "#111111", in: installed.folder)
        await model.update(try #require(store.repositories.first))
        guard case .failed(let words) = model.states["my-themes"] else { return #expect(Bool(false)) }
        #expect(words.contains("were changed on this Mac"))

        model.askDelete(try #require(store.repositories.first))
        model.confirm()
        #expect(store.repositories.isEmpty)
        #expect(store.problem == nil)
        #expect(!FileManager.default.fileExists(atPath: installed.folder.path))
    }

    @Test(.enabled(if: ThemeGit.program() != nil)) func aBadRepositorySaysWhy() async throws {
        let origin = try await repository()
        let parent = try folder()
        var runner = ThemeGit()
        runner.protocols = "file"
        func problem(_ source: ThemeRepository.Source) async -> String {
            do { _ = try await runner.install(source, in: parent); return "" } catch { return error.localizedDescription }
        }
        #expect(await problem(.init(url: "file:///nowhere/at-all")).contains("no repository"))
        #expect(await problem(.init(url: "file://" + origin.path, pull: .branch, ref: "nope")).contains("branch or tag is not in"))
        #expect(await problem(.init(url: "file://" + origin.path, pull: .tag)).contains("Enter the name"))
        #expect(await problem(.init(url: "--upload-pack=evil")).contains("not the address"))
        #expect(await problem(.init(url: "ext::sh -c x")).contains("not the address"))
        #expect(await problem(.init(url: "https://example.com/x.git")).contains("not supported"))
        // Nothing is left behind.
        #expect(try FileManager.default.contentsOfDirectory(atPath: parent.path).isEmpty)
    }

    @Test func theAddressOfARepositoryLeadsToItsPage() {
        func page(_ url: String) -> String? { ThemeRepository(folder: URL(fileURLWithPath: "/x"), source: .init(url: url), styles: []).page?.absoluteString }
        #expect(page("https://github.com/a/b.git") == "https://github.com/a/b")
        #expect(page("git@github.com:a/b.git") == "https://github.com/a/b")
        #expect(page("file:///tmp/x") == nil)
    }

    // MARK: Editor

    @Test func bracketsFindTheirPartner() {
        let text = "f(a, (b)) [x" as NSString
        #expect(EditorColors.bracketPair(at: 2, in: text) == [1, 8])
        #expect(EditorColors.bracketPair(at: 9, in: text) == [1, 8])
        #expect(EditorColors.bracketPair(at: 5, in: text) == [5, 7])
        #expect(EditorColors.bracketPair(at: 11, in: text) == [])
        #expect(EditorColors.bracketPair(at: 0, in: "") == [])
    }

    @Test func wordsAreToldApart() {
        let text = "select now() from t" as NSString
        #expect(EditorColors.word(NSRange(location: 0, length: 6), in: text, sql: true) == .keyword)
        #expect(EditorColors.word(NSRange(location: 7, length: 3), in: text, sql: true) == .function)
        #expect(EditorColors.word(NSRange(location: 18, length: 1), in: text, sql: true) == .identifier)
        #expect(EditorColors.isKey(endingAt: 3, in: "{ab : 1}"))
        #expect(!EditorColors.isKey(endingAt: 3, in: "{ab, 1}"))
    }

    @Test func fontsAreKeptAndGoBack() {
        let defaults = defaults()
        let fonts = FontSettings(defaults: defaults)
        #expect(fonts.rowHeight == 22)
        fonts.tableSize = 20
        fonts.tablePadding = 6
        fonts.editorFont = "Menlo"
        let again = FontSettings(defaults: defaults)
        #expect(again.tableSize == 20 && again.editorFont == "Menlo")
        #expect(again.rowHeight > 30)
        #expect(FontSettings.font("No Such Font", size: 12, monospaced: true).isFixedPitch)
        defaults.set(900.0, forKey: "fonts.table.size")
        #expect(FontSettings(defaults: defaults).tableSize == 24)
        again.restoreDefaults()
        #expect(FontSettings(defaults: defaults).rowHeight == 22)
    }
}
