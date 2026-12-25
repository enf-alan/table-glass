import CryptoKit
import Foundation
import Security

/// A version as releases carry it: "0.2.0", "v1.4".
struct AppVersion: Comparable, Sendable, CustomStringConvertible {
    let parts: [Int]

    init?(_ text: String) {
        let bare = text.hasPrefix("v") ? String(text.dropFirst()) : text
        let numbers = bare.split(separator: ".", omittingEmptySubsequences: false).map { part in
            part.allSatisfy { $0.isASCII && $0.isNumber } ? Int(part) : nil
        }
        guard (1...4).contains(numbers.count), !numbers.contains(nil) else { return nil }
        parts = numbers.compactMap(\.self)
    }

    var description: String { parts.map(String.init).joined(separator: ".") }

    private var trimmed: [Int] { Array(parts.reversed().drop { $0 == 0 }.reversed()) }
    static func == (a: AppVersion, b: AppVersion) -> Bool { a.trimmed == b.trimmed }
    static func < (a: AppVersion, b: AppVersion) -> Bool { a.trimmed.lexicographicallyPrecedes(b.trimmed) }
}

/// Where releases are looked for.
struct UpdateFeed: Sendable {
    let latest: URL
    /// What the address of a download has to start with.
    let downloads: String
    /// The page for people.
    let page: URL
    var allowsHTTP = false

    static let github = UpdateFeed(
        latest: URL(string: "https://api.github.com/repos/enf-alan/table-glass/releases/latest")!,
        downloads: "https://github.com/enf-alan/table-glass/releases/download/",
        page: URL(string: "https://github.com/enf-alan/table-glass/releases")!
    )
}

/// The newest release, as GitHub describes it.
struct AppRelease: Equatable, Sendable {
    struct Archive: Equatable, Sendable {
        let url: URL
        let size: Int64
        /// Of the zip file, in hexadecimal digits.
        let sha256: String
    }

    let version: AppVersion
    let notes: String
    let page: URL
    let published: Date?
    /// The app as a zip file; without one there is only the page to go to.
    let archive: Archive?

    init(version: AppVersion, notes: String, page: URL, published: Date?, archive: Archive?) {
        self.version = version
        self.notes = notes
        self.page = page
        self.published = published
        self.archive = archive
    }

    init(json: Data, feed: UpdateFeed) throws {
        struct Answer: Decodable {
            struct Asset: Decodable { let name: String, browser_download_url: String, size: Int64, digest: String? }
            let tag_name: String, body: String?, html_url: String, published_at: String?, assets: [Asset]
        }
        guard let answer = try? JSONDecoder().decode(Answer.self, from: json), let version = AppVersion(answer.tag_name) else {
            throw ConnectionFailure("The answer about the newest release cannot be read.")
        }
        let asset = answer.assets.first { $0.name == "TableGlass-\(version).zip" }
        var archive: Archive?
        if let asset, let url = URL(string: asset.browser_download_url), asset.browser_download_url.hasPrefix(feed.downloads),
           let digest = asset.digest?.lowercased(), digest.hasPrefix("sha256:"), digest.count == 71 {
            archive = Archive(url: url, size: asset.size, sha256: String(digest.dropFirst(7)))
        }
        // Only a page of the project itself is ever opened.
        let page = answer.html_url.hasPrefix(feed.page.absoluteString) ? URL(string: answer.html_url) : nil
        self.init(
            version: version, notes: answer.body ?? "", page: page ?? feed.page,
            published: answer.published_at.flatMap { try? Date($0, strategy: .iso8601) }, archive: archive
        )
    }
}

/// Turns a downloaded zip file into an app that may take the place of the running one.
enum UpdatePackage {
    /// Checks the file, unpacks it next to the running app, and checks the app in it.
    static func prepare(_ file: URL, _ release: AppRelease, replacing app: URL) throws -> URL {
        guard let archive = release.archive, try sha256(of: file) == archive.sha256 else {
            throw ConnectionFailure("The download is damaged: it is not the file that was released. Try again.")
        }
        // On the same disk, so that putting it in place is one step.
        let folder = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: app, create: true)
        do {
            try unpack(file, into: folder)
            let new = folder.appendingPathComponent("TableGlass.app")
            try check(new, release, replacing: app)
            return new
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    static func sha256(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = SHA256()
        while let part = try handle.read(upToCount: 1 << 20), !part.isEmpty { hash.update(data: part) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func unpack(_ file: URL, into folder: URL) throws {
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-x", "-k", file.path, folder.path]
        ditto.standardOutput = FileHandle.nullDevice
        ditto.standardError = FileHandle.nullDevice
        try ditto.run()
        ditto.waitUntilExit()
        guard ditto.terminationStatus == 0 else { throw ConnectionFailure("The download cannot be unpacked.") }
    }

    private static func check(_ new: URL, _ release: AppRelease, replacing app: URL) throws {
        let info = NSDictionary(contentsOf: new.appendingPathComponent("Contents/Info.plist")) as? [String: Any] ?? [:]
        let own = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")) as? [String: Any] ?? [:]
        guard let name = info["CFBundleIdentifier"] as? String, name == own["CFBundleIdentifier"] as? String else {
            throw ConnectionFailure("The download does not hold TableGlass.")
        }
        guard let version = (info["CFBundleShortVersionString"] as? String).flatMap(AppVersion.init), version == release.version else {
            throw ConnectionFailure("The download holds another version than \(release.version).")
        }
        if let least = (info["LSMinimumSystemVersion"] as? String).flatMap(AppVersion.init) {
            let system = ProcessInfo.processInfo.operatingSystemVersion
            guard let mine = AppVersion("\(system.majorVersion).\(system.minorVersion).\(system.patchVersion)"), mine >= least else {
                throw ConnectionFailure("TableGlass \(release.version) needs macOS \(least) or later.")
            }
        }
        guard let team = try signature(of: new) else { throw ConnectionFailure("The app in the download is damaged: its signature does not fit.") }
        // An app signed by a developer is only replaced by one of the same developer.
        if let mine = try? signature(of: app), !mine.isEmpty, mine != team { throw ConnectionFailure("The app in the download is signed by somebody else.") }
    }

    /// The team that signed the app, "" for one without a team; nil when the signature is broken.
    private static func signature(of app: URL) throws -> String? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else { return nil }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
        guard SecStaticCodeCheckValidity(code, flags, nil) == errSecSuccess else { return nil }
        var details: CFDictionary?
        SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &details)
        return (details as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String ?? ""
    }
}

/// One download, with how far it is.
final class UpdateDownload: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let allowsHTTP: Bool
    private let lock = NSLock()
    private var task: URLSessionDownloadTask?
    private var isCancelled = false

    init(allowsHTTP: Bool) { self.allowsHTTP = allowsHTTP }

    var received: Int64 { lock.withLock { task?.countOfBytesReceived ?? 0 } }

    func cancel() {
        lock.withLock {
            isCancelled = true
            task?.cancel()
        }
    }

    /// The file is the caller's to delete.
    func run(_ url: URL) async throws -> URL {
        let session = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        return try await withCheckedThrowingContinuation { answer in
            let task = session.downloadTask(with: url) { file, response, error in
                do {
                    if let error { throw error }
                    guard let file, let status = (response as? HTTPURLResponse)?.statusCode, status == 200 else {
                        throw ConnectionFailure("The download was refused (HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)).")
                    }
                    let kept = FileManager.default.temporaryDirectory.appendingPathComponent("TableGlass-\(UUID().uuidString).zip")
                    try FileManager.default.moveItem(at: file, to: kept)
                    answer.resume(returning: kept)
                } catch {
                    answer.resume(throwing: error)
                }
            }
            lock.withLock {
                self.task = task
                // Resumed also when it is cancelled already: then it ends with an error, which is the answer.
                task.resume()
                if isCancelled { task.cancel() }
            }
        }
    }

    // GitHub sends a download on to its file server; never to an address without https.
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(request.url?.scheme == "https" || allowsHTTP ? request : nil)
    }
}
