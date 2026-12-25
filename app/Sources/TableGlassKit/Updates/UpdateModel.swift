import AppKit
import Observation

/// What the update check needs from outside; tests give their own.
struct UpdateEnvironment {
    var feed = UpdateFeed.github
    var current: AppVersion
    /// The app that is replaced.
    var app: URL
    var defaults = UserDefaults.standard
    /// The body and the HTTP status of the answer.
    var fetch: @Sendable (URL) async throws -> (Data, Int)
    var quit: @MainActor () -> Void
    var now: () -> Date = Date.init

    static func fetch(_ url: URL) async throws -> (Data, Int) {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("TableGlass", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }
}

/// "Check for Updates...": asks for the newest release, downloads it and puts it in place of the running app.
@MainActor
@Observable
final class UpdateModel {
    enum Phase: Equatable {
        case idle, checking, upToDate, noRelease
        case available(AppRelease)
        case downloading(AppRelease), preparing(AppRelease)
        case ready(AppRelease)
        case failed(String)
    }

    private(set) var phase = Phase.idle
    private(set) var received: Int64 = 0
    /// When a check last got an answer.
    private(set) var lastCheck: Date?

    @ObservationIgnored let environment: UpdateEnvironment
    /// Shows the window; `false`: quietly, without taking the keyboard.
    @ObservationIgnored var show: (_ takesKeyboard: Bool) -> Void = { _ in }
    @ObservationIgnored private var download: UpdateDownload?
    @ObservationIgnored private var prepared: URL?
    @ObservationIgnored private var run = 0
    /// "Install and Relaunch" was pressed, and its window is still open.
    @ObservationIgnored private var installs = false

    init(_ environment: UpdateEnvironment) {
        self.environment = environment
        lastCheck = environment.defaults.object(forKey: "updates.lastCheck") as? Date
    }

    var current: AppVersion { environment.current }

    var release: AppRelease? {
        switch phase {
        case .available(let release), .downloading(let release), .preparing(let release), .ready(let release): release
        default: nil
        }
    }

    // MARK: Checking

    /// The menu command. A download that is under way or waiting is shown as it is.
    func checkNow() async {
        show(true)
        switch phase {
        case .checking, .downloading, .preparing, .ready: return
        default: await check(asked: true)
        }
    }

    /// Once a day, without a word unless there is something new.
    func checkByItself() async {
        guard phase == .idle, lastCheck.map({ environment.now().timeIntervalSince($0) >= 24 * 3600 || $0 > environment.now() }) ?? true else { return }
        await check(asked: false)
    }

    private func check(asked: Bool) async {
        run += 1
        let mine = run
        if asked { phase = .checking }
        let result: Phase
        do {
            let (data, status) = try await environment.fetch(environment.feed.latest)
            switch status {
            case 200:
                let release = try AppRelease(json: data, feed: environment.feed)
                result = release.version > current ? .available(release) : .upToDate
            case 404: result = .noRelease
            case 403, 429: throw ConnectionFailure("GitHub takes no more questions from this network for now. Try again in an hour.")
            default: throw ConnectionFailure("GitHub answered with an error (HTTP \(status)).")
            }
            lastCheck = environment.now()
            environment.defaults.set(lastCheck, forKey: "updates.lastCheck")
        } catch {
            result = .failed(error.localizedDescription)
        }
        // Cancelled, or asked again meanwhile.
        guard mine == run else { return }
        if asked { phase = result; return }
        guard case .available(let release) = result, release.version.description != environment.defaults.string(forKey: "updates.skipped") else { return }
        phase = result
        show(false)
    }

    // MARK: The buttons

    /// Why the app cannot replace itself; then only the release's page is offered.
    func obstacle(_ release: AppRelease) -> String? {
        if release.archive == nil { return "This release has no download the app can install by itself." }
        if environment.app.pathExtension != "app" || environment.app.path.contains("/AppTranslocation/") {
            return "Move TableGlass to the Applications folder first, then it can install updates by itself."
        }
        let files = FileManager.default
        if !files.isWritableFile(atPath: environment.app.deletingLastPathComponent().path) || !files.isWritableFile(atPath: environment.app.path) {
            return "You may not change the folder TableGlass is in, so it cannot install the update by itself."
        }
        return nil
    }

    /// This version is not offered again by itself; the menu command still shows it.
    func skip() {
        if let release { environment.defaults.set(release.version.description, forKey: "updates.skipped") }
        phase = .idle
    }

    func startDownload() async {
        guard case .available(let release) = phase, let archive = release.archive, obstacle(release) == nil else { return }
        run += 1
        let mine = run
        let download = UpdateDownload(allowsHTTP: environment.feed.allowsHTTP)
        self.download = download
        received = 0
        phase = .downloading(release)
        let watch = Task { [weak self] in
            while !Task.isCancelled {
                self?.received = download.received
                try await Task.sleep(for: .milliseconds(150))
            }
        }
        defer { watch.cancel() }
        do {
            let file = try await download.run(archive.url)
            defer { try? FileManager.default.removeItem(at: file) }
            guard mine == run else { return }
            phase = .preparing(release)
            let app = environment.app
            let new = try await Task.detached { try UpdatePackage.prepare(file, release, replacing: app) }.value
            guard mine == run else { return Self.discard(new) }
            prepared = new
            phase = .ready(release)
        } catch {
            if mine == run { phase = .failed(error.localizedDescription) }
        }
    }

    /// Cancel, "Remind Me Later" and closing the window. An update that is ready stays ready for this run of the app.
    func leave() {
        installs = false
        if case .ready = phase { return }
        run += 1
        download?.cancel()
        download = nil
        phase = .idle
    }

    /// Quits, which may ask about unsaved changes first; `appQuits` then puts the update in place.
    func install() {
        guard case .ready = phase, prepared != nil else { return }
        installs = true
        environment.quit()
    }

    // MARK: Putting it in place

    /// The app is about to end, with everything saved. Returns whether it has to be opened again.
    func appQuits() -> Bool {
        guard let new = prepared else { return false }
        prepared = nil
        defer { Self.discard(new) }
        guard installs else { return false }
        do {
            _ = try FileManager.default.replaceItemAt(environment.app, withItemAt: new, options: .usingNewMetadataOnly)
        } catch {
            environment.defaults.set("The update could not be installed: \(error.localizedDescription)", forKey: "updates.problem")
        }
        return true
    }

    /// Tells what went wrong while the app was ending.
    func reportProblem() {
        guard let problem = environment.defaults.string(forKey: "updates.problem") else { return }
        environment.defaults.removeObject(forKey: "updates.problem")
        phase = .failed(problem)
        show(true)
    }

    private nonisolated static func discard(_ app: URL) {
        try? FileManager.default.removeItem(at: app.deletingLastPathComponent())
    }

    /// Opens the app as soon as this process is gone.
    static func openAgain(_ app: URL) {
        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/sh")
        // A new process of this very file, also when another copy of TableGlass is open.
        var arguments = ["-n", app.path]
        #if DEBUG
        // An app that is being driven comes back driven, and out of sight.
        if DebugDriver.keepsWindowsHidden { arguments = ["-n", "-g", app.path, "--args"] + ProcessInfo.processInfo.arguments.dropFirst() }
        #endif
        shell.arguments = ["-c", "while /bin/kill -0 \"$1\" 2>/dev/null; do /bin/sleep 0.2; done; shift; exec /usr/bin/open \"$@\"", "open-again", String(ProcessInfo.processInfo.processIdentifier)] + arguments
        shell.standardOutput = FileHandle.nullDevice
        shell.standardError = FileHandle.nullDevice
        try? shell.run()
    }
}
