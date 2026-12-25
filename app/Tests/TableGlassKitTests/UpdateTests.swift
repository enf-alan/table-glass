import Foundation
import Testing
@testable import TableGlassKit

@Suite("Check for Updates")
@MainActor
struct UpdateTests {
    @Test("Versions are compared by their numbers")
    func versions() throws {
        let order = ["0.1.0", "v0.1.1", "0.2", "0.10.0", "1.0", "1.0.0.1"].map { AppVersion($0) }
        #expect(!order.contains(nil))
        let known = order.compactMap(\.self)
        #expect(known == known.sorted())
        #expect(AppVersion("1.0") == AppVersion("v1.0.0"))
        for text in ["", "v", "1.x", "1..2", "nightly", "1.2.3-beta", "-1", "1.2.3.4.5", "99999999999999999999"] { #expect(AppVersion(text) == nil, "\(text)") }
    }

    /// A folder with a "running" app in it, and a server that has a release of it.
    private final class Stage: @unchecked Sendable {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("updates-\(UUID().uuidString)")
        let defaults: UserDefaults
        let suite = "updates-\(UUID().uuidString)"
        let port: UInt16
        var answer = HTTPResponse(status: 404)
        var zip = Data()
        var server: HTTPServer?
        var app: URL { folder.appendingPathComponent("Applications/TableGlass.app") }
        var base: String { "http://127.0.0.1:\(port)/" }

        init(port: UInt16) throws {
            self.port = port
            defaults = UserDefaults(suiteName: testSuite(suite))!
            try Self.makeApp(app, version: "0.1.0")
        }

        deinit {
            server?.stop()
            defaults.removePersistentDomain(forName: testSuite(suite))
            try? FileManager.default.removeItem(at: folder)
        }

        static func run(_ tool: String, _ arguments: String...) throws {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: tool)
            process.arguments = arguments
            process.standardError = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            try #require(process.terminationStatus == 0, "\(tool)")
        }

        static func makeApp(_ app: URL, version: String, identifier: String = "test.tableglass", system: String = "26.0") throws {
            let programs = app.appendingPathComponent("Contents/MacOS")
            try FileManager.default.createDirectory(at: programs, withIntermediateDirectories: true)
            try FileManager.default.copyItem(atPath: "/usr/bin/true", toPath: programs.appendingPathComponent("TableGlass").path)
            let info: NSDictionary = [
                "CFBundleIdentifier": identifier, "CFBundleShortVersionString": version, "CFBundleExecutable": "TableGlass",
                "CFBundlePackageType": "APPL", "LSMinimumSystemVersion": system,
            ]
            try info.write(to: app.appendingPathComponent("Contents/Info.plist"))
            try run("/usr/bin/codesign", "--force", "--sign", "-", app.path)
        }

        /// Puts a release on the server; returns the zip file.
        @discardableResult
        func release(_ version: String, holding inside: String? = nil, identifier: String = "test.tableglass", system: String = "26.0", spoil: (URL) throws -> Void = { _ in }) throws -> URL {
            let made = folder.appendingPathComponent("made-\(UUID().uuidString)/TableGlass.app")
            try Self.makeApp(made, version: inside ?? version, identifier: identifier, system: system)
            try spoil(made)
            let file = folder.appendingPathComponent("TableGlass-\(version).zip")
            try? FileManager.default.removeItem(at: file)
            try Self.run("/usr/bin/ditto", "-c", "-k", "--keepParent", made.path, file.path)
            zip = try Data(contentsOf: file)
            answer = .text(200, try json(version, digest: "sha256:" + UpdatePackage.sha256(of: file)))
            return file
        }

        func json(_ version: String, digest: String?, url: String? = nil) throws -> String {
            var asset: [String: Any] = ["name": "TableGlass-\(version).zip", "browser_download_url": url ?? "\(base)TableGlass-\(version).zip", "size": zip.count]
            if let digest { asset["digest"] = digest }
            let release: [String: Any] = [
                "tag_name": "v\(version)", "body": "## New\r\n- One", "html_url": "\(base)tag", "published_at": "2026-12-25T10:00:00Z", "assets": [asset],
            ]
            return String(decoding: try JSONSerialization.data(withJSONObject: release), as: UTF8.self)
        }

        func start() async throws {
            let server = HTTPServer { [weak self] request in
                guard let self else { return HTTPResponse(status: 500) }
                return request.path == "/latest" ? answer : HTTPResponse(status: 200, body: zip)
            }
            try await server.start(port: port, identity: nil)
            self.server = server
        }

        var feed: UpdateFeed { UpdateFeed(latest: URL(string: base + "latest")!, downloads: base, page: URL(string: base)!, allowsHTTP: true) }
    }

    private func model(_ stage: Stage, now: @escaping () -> Date = Date.init, quit: @escaping @MainActor () -> Void = {}) -> UpdateModel {
        UpdateModel(UpdateEnvironment(
            feed: stage.feed, current: AppVersion("0.1.0")!, app: stage.app, defaults: stage.defaults, fetch: UpdateEnvironment.fetch, quit: quit, now: now
        ))
    }

    private func version(of app: URL) -> String? {
        NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))?["CFBundleShortVersionString"] as? String
    }

    @Test("Found, downloaded, checked, and put in place when the app quits")
    func installs() async throws {
        let stage = try Stage(port: 47651)
        try stage.release("0.2.0")
        try await stage.start()
        var quits = 0
        let model = model(stage, quit: { quits += 1 })
        await model.checkNow()
        let release = try #require(model.release)
        #expect(model.phase == .available(release) && release.version.description == "0.2.0" && release.published != nil)
        #expect(model.obstacle(release) == nil)
        await model.startDownload()
        #expect(model.phase == .ready(release))
        #expect(version(of: stage.app) == "0.1.0")
        model.install()
        #expect(quits == 1)
        #expect(model.appQuits())
        #expect(version(of: stage.app) == "0.2.0")
        try Stage.run("/usr/bin/codesign", "--verify", "--strict", stage.app.path)
    }

    @Test("Quitting without \"Install and Relaunch\" leaves the app as it is")
    func quitsWithoutInstalling() async throws {
        let stage = try Stage(port: 47652)
        try stage.release("0.2.0")
        try await stage.start()
        let model = model(stage)
        await model.checkNow()
        await model.startDownload()
        // Pressed, but the question about unsaved changes was cancelled and the window closed.
        model.install()
        model.leave()
        #expect(!model.appQuits() && version(of: stage.app) == "0.1.0")
    }

    @Test("A download that is not what was released is refused")
    func refuses() async throws {
        let stage = try Stage(port: 47653)
        try await stage.start()
        let model = model(stage)
        func outcome() async -> String? {
            await model.checkNow()
            await model.startDownload()
            defer { model.leave() }
            if case .failed(let problem) = model.phase { return problem }
            return nil
        }
        try stage.release("0.2.0")
        stage.zip.append(0)
        #expect(await outcome()?.contains("damaged") == true)
        try stage.release("0.2.0", holding: "0.1.5")
        #expect(await outcome()?.contains("another version") == true)
        try stage.release("0.2.0", identifier: "test.other")
        #expect(await outcome()?.contains("does not hold TableGlass") == true)
        try stage.release("0.2.0", system: "99.0")
        #expect(await outcome()?.contains("needs macOS 99.0") == true)
        try stage.release("0.2.0") { try Data("x".utf8).write(to: $0.appendingPathComponent("Contents/MacOS/TableGlass")) }
        #expect(await outcome()?.contains("signature") == true)
        #expect(version(of: stage.app) == "0.1.0")
    }

    @Test("Only a download of the project, with its checksum, is installed")
    func archives() throws {
        let stage = try Stage(port: 47654)
        let digest = "sha256:" + String(repeating: "a", count: 64)
        func archive(_ digest: String?, _ url: String? = nil) throws -> AppRelease.Archive? {
            try AppRelease(json: Data(stage.json("0.2.0", digest: digest, url: url).utf8), feed: stage.feed).archive
        }
        #expect(try archive(digest) != nil)
        #expect(try archive(nil) == nil)
        #expect(try archive("sha256:abc") == nil)
        #expect(try archive(digest, "https://example.com/TableGlass-0.2.0.zip") == nil)
        #expect(throws: ConnectionFailure.self) { try AppRelease(json: Data("{}".utf8), feed: stage.feed) }
    }

    @Test("What the server answers is told in words")
    func answers() async throws {
        let stage = try Stage(port: 47655)
        let model = model(stage)
        await model.checkNow()
        guard case .failed = model.phase else { Issue.record("no server"); return }
        try await stage.start()
        await model.checkNow()
        #expect(model.phase == .noRelease)
        try stage.release("0.1.0")
        await model.checkNow()
        #expect(model.phase == .upToDate)
        stage.answer = HTTPResponse(status: 403)
        await model.checkNow()
        guard case .failed(let problem) = model.phase else { Issue.record("403"); return }
        #expect(problem.contains("in an hour"))
    }

    @Test("By itself: once a day, silent unless there is something new, and not for a skipped version")
    func byItself() async throws {
        let stage = try Stage(port: 47656)
        var now = Date(timeIntervalSince1970: 1_800_000_000), shown: [Bool] = []
        let model = model(stage, now: { now })
        model.show = { shown.append($0) }
        // No server, and then no release: not a word.
        await model.checkByItself()
        #expect(model.phase == .idle && model.lastCheck == nil)
        try await stage.start()
        await model.checkByItself()
        #expect(model.phase == .idle && model.lastCheck == now && shown.isEmpty)
        try stage.release("0.2.0")
        now += 3600
        await model.checkByItself()
        #expect(shown.isEmpty)
        now += 24 * 3600
        await model.checkByItself()
        #expect(shown == [false] && model.release?.version.description == "0.2.0")
        model.skip()
        now += 25 * 3600
        await model.checkByItself()
        #expect(shown == [false] && model.phase == .idle)
        // Asked for, a skipped version shows.
        await model.checkNow()
        #expect(shown == [false, true] && model.release != nil)
        model.leave()
        try stage.release("0.3.0")
        now += 25 * 3600
        await model.checkByItself()
        #expect(model.release?.version.description == "0.3.0")
    }

    @Test("An app that cannot replace itself offers the page")
    func obstacles() throws {
        let stage = try Stage(port: 47657)
        let model = model(stage)
        let archive = AppRelease.Archive(url: stage.feed.latest, size: 1, sha256: "")
        func release(_ archive: AppRelease.Archive?) -> AppRelease {
            AppRelease(version: AppVersion("0.2.0")!, notes: "", page: stage.feed.page, published: nil, archive: archive)
        }
        #expect(model.obstacle(release(archive)) == nil)
        #expect(model.obstacle(release(nil))?.contains("no download") == true)
        let parent = stage.app.deletingLastPathComponent().path
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: parent)
        #expect(model.obstacle(release(archive))?.contains("may not change the folder") == true)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: parent)
    }
}
