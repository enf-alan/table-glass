import Foundation
import Observation

/// What is pulled from a repository.
public enum ThemePull: String, CaseIterable, Codable, Sendable {
    case standard = "Default branch"
    case branch = "Branch"
    case tag = "Tag"
    case revision = "Pinned revision"
}

/// A Git repository with themes in it, cloned into a folder of its own.
public struct ThemeRepository: Identifiable, Equatable, Sendable {
    /// Kept beside the clone, as `<folder>.json`.
    public struct Source: Codable, Equatable, Sendable {
        public var url: String
        public var pull: ThemePull
        public var ref: String
        public var author: String?

        public init(url: String, pull: ThemePull = .standard, ref: String = "", author: String? = nil) {
            self.url = url
            self.pull = pull
            self.ref = ref
            self.author = author
        }
    }

    public let folder: URL
    public var source: Source
    public var styles: [AppStyle]
    public var id: String { folder.lastPathComponent }
    public var name: String { folder.lastPathComponent }

    static func read(in parent: URL) -> [ThemeRepository] {
        let found = (try? FileManager.default.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil)) ?? []
        return found.filter { $0.pathExtension == "json" }.compactMap { file in
            let folder = file.deletingPathExtension()
            guard FileManager.default.fileExists(atPath: folder.path), let data = try? Data(contentsOf: file),
                  let source = try? JSONDecoder().decode(Source.self, from: data)
            else { return nil }
            return ThemeRepository(folder: folder, source: source, styles: styles(in: folder))
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// The theme files anywhere in the repository; other JSON files are passed over.
    static func styles(in folder: URL) -> [AppStyle] {
        ThemeStore.themeFiles(in: folder).compactMap { url in
            let place = url.standardizedFileURL.path.dropFirst(folder.standardizedFileURL.path.count + 1)
            return (try? ThemeFile.read(url)).flatMap { $0.colors == nil ? nil : $0.style(id: "git:\(folder.lastPathComponent)/\(place)") }
        }
    }

    /// The page of the repository, when its address is one a browser can open.
    public var page: URL? {
        var text = source.url
        if let match = text.wholeMatch(of: /(?:ssh:\/\/)?git@([^:\/]+)[:\/](.+)/) { text = "https://\(match.1)/\(match.2)" }
        if text.hasSuffix(".git") { text.removeLast(4) }
        guard let url = URL(string: text), url.scheme == "https" || url.scheme == "http" else { return nil }
        return url
    }
}

/// Runs git for the themes. Nothing it does asks for a password or runs code of the repository.
public struct ThemeGit: Sendable {
    public struct Problem: LocalizedError, Equatable {
        public let message: String
        public var errorDescription: String? { message }
    }

    public var timeout: TimeInterval = 60
    /// Only tests also allow folders of this Mac.
    public var protocols = "https:http:ssh:git"

    public init() {}

    /// Where git is. `/usr/bin/git` is only a stand-in, which asks to install Apple's tools, until these are there.
    static func program() -> URL? {
        let files = FileManager.default
        for path in ["/opt/homebrew/bin/git", "/usr/local/bin/git", "/Library/Developer/CommandLineTools/usr/bin/git",
                     "/Applications/Xcode.app/Contents/Developer/usr/bin/git"] where files.isExecutableFile(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        return nil
    }

    private final class Box: @unchecked Sendable {
        let lock = NSLock()
        var data = Data()
        var isOver = false
    }

    @discardableResult
    func run(_ arguments: [String], in folder: URL? = nil) async throws -> String {
        guard let program = Self.program() else {
            throw Problem(message: "Git is not installed on this Mac. Install Apple's Command Line Tools or Git, then try again.")
        }
        let process = Process()
        process.executableURL = program
        process.arguments = ["-c", "core.symlinks=false", "-c", "core.hooksPath=/dev/null", "-c", "core.fsmonitor=false"] + arguments
        process.currentDirectoryURL = folder
        var environment = ProcessInfo.processInfo.environment
        environment["GIT_TERMINAL_PROMPT"] = "0"
        environment["GIT_ASKPASS"] = "/usr/bin/false"
        environment["SSH_ASKPASS"] = "/usr/bin/false"
        environment["GIT_SSH_COMMAND"] = "ssh -oBatchMode=yes"
        environment["GIT_ALLOW_PROTOCOL"] = protocols
        environment["LC_ALL"] = "C"
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        let output = Pipe(), errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        let said = Box(), wrong = Box()
        for (pipe, box) in [(output, said), (errors, wrong)] {
            pipe.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                box.lock.withLock { box.data.append(data) }
                if data.isEmpty { handle.readabilityHandler = nil }
            }
        }
        let late = Box()
        let clock = DispatchWorkItem {
            late.lock.withLock { late.isOver = true }
            process.terminate()
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
                process.terminationHandler = { _ in done.resume() }
                do {
                    try process.run()
                    DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: clock)
                } catch {
                    process.terminationHandler = nil
                    done.resume(throwing: error)
                }
            }
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
        clock.cancel()
        try Task.checkCancellation()
        // What is left in the pipes.
        output.fileHandleForReading.readabilityHandler = nil
        errors.fileHandleForReading.readabilityHandler = nil
        let rest = (try? output.fileHandleForReading.readToEnd()) ?? nil, restOfErrors = (try? errors.fileHandleForReading.readToEnd()) ?? nil
        let text = String(decoding: said.lock.withLock { said.data } + (rest ?? Data()), as: UTF8.self)
        let error = String(decoding: wrong.lock.withLock { wrong.data } + (restOfErrors ?? Data()), as: UTF8.self)
        if late.lock.withLock({ late.isOver }) {
            throw Problem(message: "The repository did not answer within \(Int(timeout)) seconds. Check the address and the connection, then try again.")
        }
        guard process.terminationStatus == 0 else { throw Problem(message: Self.explain(error)) }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Git's words, in plainer ones.
    static func explain(_ error: String) -> String {
        let low = error.lowercased()
        let last = error.split(separator: "\n").map(String.init).last { !$0.isEmpty } ?? "Git failed without saying why."
        if low.contains("remote branch"), low.contains("not found") { return "This branch or tag is not in the repository." }
        if low.contains("couldn't find remote ref") { return "This branch or tag is not in the repository." }
        if low.contains("could not resolve host") || low.contains("unable to access") && !low.contains("returned error") { return "The server of this address cannot be reached. Check the address and the internet connection." }
        if low.contains("not found") || low.contains("does not exist") || low.contains("does not appear to be a git repository") {
            return "There is no repository at this address."
        }
        if low.contains("authentication failed") || low.contains("could not read username") || low.contains("permission denied") || low.contains("terminal prompts disabled") {
            return "The repository is not there, or it is private and this Mac has no access to it."
        }
        if low.contains("not allowed") { return "This kind of address is not supported. Use https:// or git@…" }
        if low.contains("pathspec") || low.contains("unadvertised object") || low.contains("reference is not a tree") || low.contains("not our ref") {
            return "This revision is not in the repository."
        }
        return last.replacing(#/^(fatal|error): /#, with: "")
    }

    /// The folder name for an address: the last part of its path.
    static func name(of url: String) -> String {
        var last = url.split(whereSeparator: { "/:".contains($0) }).last.map(String.init) ?? ""
        if last.hasSuffix(".git") { last.removeLast(4) }
        return ThemeFile.fileName(last)
    }

    private static func check(_ source: ThemeRepository.Source) throws {
        guard !source.url.isEmpty else { throw Problem(message: "Enter the address of the repository.") }
        guard !source.url.hasPrefix("-"), !source.url.contains(where: \.isWhitespace) else { throw Problem(message: "This is not the address of a repository.") }
        guard source.pull != .standard else { return }
        guard !source.ref.isEmpty else { throw Problem(message: "Enter the name of the \(source.pull == .revision ? "revision" : source.pull.rawValue.lowercased()).") }
        guard !source.ref.hasPrefix("-"), !source.ref.contains(where: \.isWhitespace) else { throw Problem(message: "This is not the name of a branch, tag or revision.") }
        // A name here could mean an old copy of a branch, so only the id of a commit counts.
        if source.pull == .revision, !(4...40).contains(source.ref.count) || !source.ref.allSatisfy(\.isHexDigit) {
            throw Problem(message: "A revision is given by the id of its commit, like 1a2b3c4.")
        }
    }

    /// Clones into `parent`; nothing is left behind when it fails or is cancelled.
    public func install(_ given: ThemeRepository.Source, in parent: URL) async throws -> ThemeRepository {
        var source = given
        source.url = source.url.trimmingCharacters(in: .whitespacesAndNewlines)
        source.ref = source.ref.trimmingCharacters(in: .whitespacesAndNewlines)
        try Self.check(source)
        let files = FileManager.default
        try files.createDirectory(at: parent, withIntermediateDirectories: true)
        let folder = parent.appendingPathComponent(Self.name(of: source.url), isDirectory: true)
        guard !files.fileExists(atPath: folder.path) else {
            throw Problem(message: "\"\(folder.lastPathComponent)\" is installed already. Update it, or delete it first.")
        }
        let work = parent.appendingPathComponent(".clone-\(UUID().uuidString)", isDirectory: true)
        defer { try? files.removeItem(at: work) }
        var arguments = ["clone", "--quiet", "--no-recurse-submodules"]
        switch source.pull {
        case .standard: arguments += ["--depth", "1"]
        case .branch, .tag: arguments += ["--depth", "1", "--branch", source.ref]
        case .revision: arguments += ["--no-checkout"]
        }
        try await run(arguments + ["--", source.url, work.path])
        if source.pull == .revision { try await run(["checkout", "--quiet", "--detach", source.ref], in: work) }
        guard !ThemeRepository.styles(in: work).isEmpty else {
            throw Problem(message: "There are no theme files in this repository. A theme is a JSON file with a name and colors.")
        }
        source.author = try await author(of: work)
        try JSONEncoder().encode(source).write(to: folder.appendingPathExtension("json"), options: .atomic)
        do { try files.moveItem(at: work, to: folder) } catch {
            try? files.removeItem(at: folder.appendingPathExtension("json"))
            throw error
        }
        return ThemeRepository(folder: folder, source: source, styles: ThemeRepository.styles(in: folder))
    }

    /// The author the themes name, else who made the last change.
    private func author(of folder: URL) async throws -> String? {
        if let named = ThemeStore.themeFiles(in: folder).lazy.compactMap({ (try? ThemeFile.read($0))?.author }).first(where: { !$0.isEmpty }) { return named }
        return try? await run(["log", "-1", "--format=%an"], in: folder)
    }

    private func fetch(_ repository: ThemeRepository) async throws -> String {
        let source = repository.source
        try Self.check(source)
        guard try await run(["remote"], in: repository.folder).split(separator: "\n").contains("origin") else {
            throw Problem(message: "The copy of \"\(repository.name)\" no longer knows where it came from. Delete it and install it again.")
        }
        try await run(["remote", "set-url", "origin", source.url], in: repository.folder)
        switch source.pull {
        case .standard: try await run(["fetch", "--quiet", "--depth", "1", "origin", "HEAD"], in: repository.folder)
        case .branch: try await run(["fetch", "--quiet", "--depth", "1", "origin", "refs/heads/" + source.ref], in: repository.folder)
        case .tag: try await run(["fetch", "--quiet", "--depth", "1", "origin", "refs/tags/" + source.ref], in: repository.folder)
        case .revision:
            // Not every server hands out a single revision, so all of them are fetched.
            let shallow = try await run(["rev-parse", "--is-shallow-repository"], in: repository.folder) == "true"
            try await run(["fetch", "--quiet", "--tags"] + (shallow ? ["--unshallow"] : []) + ["origin"], in: repository.folder)
            do { return try await run(["rev-parse", "--verify", source.ref + "^{commit}"], in: repository.folder) } catch is Problem {
                throw Problem(message: "This revision is not in the repository.")
            }
        }
        return try await run(["rev-parse", "FETCH_HEAD^{commit}"], in: repository.folder)
    }

    /// Whether the repository has something newer than the copy on this Mac.
    public func hasUpdate(_ repository: ThemeRepository) async throws -> Bool {
        if repository.source.pull == .revision { return false }
        let here = try await run(["rev-parse", "HEAD"], in: repository.folder)
        return try await fetch(repository) != here
    }

    public func update(_ repository: ThemeRepository) async throws -> ThemeRepository {
        guard try await run(["status", "--porcelain"], in: repository.folder).isEmpty else {
            throw Problem(message: "The files of \"\(repository.name)\" were changed on this Mac. Delete the repository and install it again to update it.")
        }
        let new = try await fetch(repository)
        try await run(["checkout", "--quiet", "--detach", new], in: repository.folder)
        var updated = repository
        updated.source.author = try await author(of: repository.folder)
        updated.styles = ThemeRepository.styles(in: repository.folder)
        try JSONEncoder().encode(updated.source).write(to: repository.folder.appendingPathExtension("json"), options: .atomic)
        return updated
    }

    /// The clone goes to the Trash with all its themes.
    public func delete(_ repository: ThemeRepository, trash: (URL) throws -> Void) throws {
        try trash(repository.folder)
        try? FileManager.default.removeItem(at: repository.folder.appendingPathExtension("json"))
    }
}
