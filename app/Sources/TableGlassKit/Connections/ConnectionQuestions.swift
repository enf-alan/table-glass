import AppKit
import CryptoKit
import SwiftUI

/// What opening a connection may have to ask the user.
public protocol ConnectionAsking: Sendable {
    /// A password to type; `nil` when the user cancels. With `offersToKeep` the answer says whether to store it.
    func secret(title: String, message: String, offersToKeep: Bool) async -> (text: String, keep: Bool)?
    func confirm(title: String, message: String, detail: String, button: String) async -> Bool
    /// Says that something is waited for. Ends when the user presses Cancel, or when its task is cancelled.
    func waiting(title: String, message: String) async
}

extension ConnectionAsking {
    public func waiting(title: String, message: String) async { try? await Task.sleep(for: .seconds(86_400)) }
}

/// The keys of the SSH servers this Mac has connected to, by "host:port".
/// The first key a server shows is accepted and kept; another key later is asked about.
public final class KnownSSHHosts: @unchecked Sendable {
    public static let shared = KnownSSHHosts(defaults: .standard)
    private let defaults: UserDefaults
    private static let key = "ssh.knownHosts"

    public init(defaults: UserDefaults) { self.defaults = defaults }

    public func fingerprint(host: String, port: UInt16) -> String? {
        (defaults.dictionary(forKey: Self.key) as? [String: String])?["\(host.lowercased()):\(port)"]
    }

    public func remember(_ fingerprint: String, host: String, port: UInt16) {
        var all = (defaults.dictionary(forKey: Self.key) as? [String: String]) ?? [:]
        all["\(host.lowercased()):\(port)"] = fingerprint
        defaults.set(all, forKey: Self.key)
    }
}

/// The commands of connections that may run on this Mac without asking: the ones typed in the
/// connection form here, or allowed once. A connection that came from a file is asked about first.
public final class AllowedCommands: @unchecked Sendable {
    public static let shared = AllowedCommands(defaults: .standard)
    private let defaults: UserDefaults
    private static let key = "connection.allowedCommands"

    public init(defaults: UserDefaults) { self.defaults = defaults }

    private static func mark(_ command: String, _ connection: UUID) -> String {
        SHA256.hash(data: Data((connection.uuidString + "\n" + command).utf8)).map { String(format: "%02x", $0) }.joined()
    }

    public func allow(_ command: String, for connection: UUID) {
        let mark = Self.mark(command, connection)
        var all = defaults.stringArray(forKey: Self.key) ?? []
        guard !command.isEmpty, !all.contains(mark) else { return }
        all.append(mark)
        defaults.set(all, forKey: Self.key)
    }

    public func isAllowed(_ command: String, for connection: UUID) -> Bool {
        (defaults.stringArray(forKey: Self.key) ?? []).contains(Self.mark(command, connection))
    }
}

/// Which server the saved passwords of a connection were typed for. A connection in a shared folder can be
/// changed by others; its passwords are not sent to another server without asking.
public final class KnownTargets: @unchecked Sendable {
    public static let shared = KnownTargets(defaults: .standard)
    private let defaults: UserDefaults
    private static let key = "connection.targets"

    public init(defaults: UserDefaults) { self.defaults = defaults }

    /// "db.example.com:5432", with the SSH server when there is one.
    static func target(of c: SavedConnection) -> String {
        var place = "\(c.host):\(c.port)"
        if c.driver == .mongodb {
            // Only the servers: not the user, the password or the database.
            let rest = c.url.components(separatedBy: "://").dropFirst().joined(separator: "://")
            place = String((rest.split(separator: "/", omittingEmptySubsequences: false).first ?? "").split(separator: "@").last ?? "")
        }
        return c.ssh.isEnabled && c.driver.supportsSSH ? "\(place) through \(c.ssh.user)@\(c.ssh.host):\(c.ssh.port)" : place
    }

    public func remember(_ connection: SavedConnection) {
        var all = defaults.dictionary(forKey: Self.key) as? [String: String] ?? [:]
        guard all[connection.id.uuidString] != Self.target(of: connection) else { return }
        all[connection.id.uuidString] = Self.target(of: connection)
        defaults.set(all, forKey: Self.key)
    }

    /// The server from before when it is another one now.
    func changed(_ connection: SavedConnection) -> String? {
        let known = (defaults.dictionary(forKey: Self.key) as? [String: String])?[connection.id.uuidString]
        return known == Self.target(of: connection) ? nil : known
    }
}

/// What ~/.ssh/config says about a server, asked of ssh itself so that Host patterns,
/// Match blocks and included files count the way they do in the Terminal.
struct SSHConfigEntry: Equatable {
    var host = ""
    var port: UInt16 = 22
    var user = ""
    var keys: [String] = []

    init(output: String) {
        for line in output.split(separator: "\n") {
            let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { continue }
            switch parts[0].lowercased() {
            case "hostname": host = parts[1]
            case "port": port = UInt16(parts[1]) ?? 22
            case "user": user = parts[1]
            case "identityfile": keys.append(NSString(string: parts[1]).expandingTildeInPath)
            default: break
            }
        }
    }

    static func read(host: String) async throws -> SSHConfigEntry {
        // "ssh -G" would take a leading dash as an option.
        guard !host.isEmpty, !host.hasPrefix("-") else { throw ConnectionFailure("Type the SSH server.") }
        let result = try await LocalCommand.run("/usr/bin/ssh", ["-G", host], timeout: 10)
        guard result.status == 0 else {
            throw ConnectionFailure("~/.ssh/config could not be read: \(result.errors.isEmpty ? "status \(result.status)" : result.errors)")
        }
        return SSHConfigEntry(output: result.output)
    }
}

/// Runs a program of this Mac and waits for its end, for a limited time.
enum LocalCommand {
    struct Result { var status: Int32; var output: String; var errors: String }

    static func run(_ program: String, _ arguments: [String], timeout: TimeInterval) async throws -> Result {
        let work = Task.detached {
            // Output goes to files, not pipes: a script may leave a tunnel running behind it that
            // would keep a pipe open for good.
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tg-run-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let out = folder.appendingPathComponent("out"), err = folder.appendingPathComponent("err")
            defer {
                try? FileManager.default.removeItem(at: out)
                try? FileManager.default.removeItem(at: err)
                try? FileManager.default.removeItem(at: folder)
            }
            FileManager.default.createFile(atPath: out.path, contents: nil)
            FileManager.default.createFile(atPath: err.path, contents: nil)
            let process = Process()
            process.executableURL = URL(fileURLWithPath: program)
            process.arguments = arguments
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = try FileHandle(forWritingTo: out)
            process.standardError = try FileHandle(forWritingTo: err)
            try process.run()
            let end = Date().addingTimeInterval(timeout)
            while process.isRunning {
                if Date() > end {
                    process.terminate()
                    throw ConnectionFailure("It did not end within \(Int(timeout)) seconds and was stopped.")
                }
                do { try await Task.sleep(for: .milliseconds(20)) } catch {
                    process.terminate()
                    throw error
                }
            }
            func text(_ url: URL) -> String {
                String(decoding: (try? Data(contentsOf: url)) ?? Data(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            return Result(status: process.terminationStatus, output: text(out), errors: text(err))
        }
        return try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
    }
}

/// One question on screen.
@MainActor
@Observable
final class ConnectionQuestion {
    let title: String
    let message: String
    /// A command or a key to look at; empty for none.
    let detail: String
    /// Empty while something is waited for: then there is only Cancel.
    let button: String
    let asksForText: Bool
    let offersToKeep: Bool
    var text = ""
    var keep = false
    @ObservationIgnored private var answer: ((Bool) -> Void)?

    init(title: String, message: String, detail: String = "", button: String, asksForText: Bool, offersToKeep: Bool = false, answer: @escaping (Bool) -> Void) {
        self.title = title
        self.message = message
        self.detail = detail
        self.button = button
        self.asksForText = asksForText
        self.offersToKeep = offersToKeep
        self.answer = answer
    }

    /// Room for the lines of the detail, up to fourteen; more scrolls.
    var detailHeight: CGFloat {
        let lines = detail.split(separator: "\n", omittingEmptySubsequences: false).reduce(0) { $0 + max(1, ($1.count + 51) / 52) }
        return CGFloat(min(max(lines, 1), 14)) * 17 + 18
    }

    /// Answers once; closing the window after a button changes nothing.
    func finish(_ accepted: Bool) {
        let give = answer
        answer = nil
        give?(accepted)
    }
}

struct ConnectionQuestionView: View {
    @Bindable var question: ConnectionQuestion
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(question.title)
                .font(.headline)
                .uiID("question.title", text: question.title)
            Text(question.message)
                .fixedSize(horizontal: false, vertical: true)
                .uiID("question.message", text: question.message)
            if !question.detail.isEmpty {
                ScrollView {
                    Text(question.detail)
                        .font(.system(.callout, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                        .uiID("question.detail", text: question.detail)
                }
                // A scroll view has no height of its own in a window that fits its content.
                .frame(height: question.detailHeight)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
            }
            if question.asksForText {
                SecureField("", text: $question.text, prompt: Text(question.title.hasPrefix("Passphrase") ? "Passphrase" : "Password"))
                    .textFieldStyle(.roundedBorder)
                    .focused($focused)
                    .onSubmit { question.finish(true) }
                    .uiID("question.text")
            }
            if question.offersToKeep {
                Toggle("Store in keychain", isOn: $question.keep)
                    .uiID("question.keep")
            }
            HStack {
                if question.button.isEmpty { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { question.finish(false) }
                    .keyboardShortcut(.cancelAction)
                    .uiID("question.cancel")
                if !question.button.isEmpty {
                    Button(question.button) { question.finish(true) }
                        .keyboardShortcut(question.asksForText ? .defaultAction : nil)
                        .uiID("question.accept")
                }
            }
        }
        .padding(20)
        .frame(width: 440)
        .onAppear { focused = question.asksForText }
    }
}

/// Asks in a small window of its own: a connection can be opened from the list, a workspace or the backup window.
public final class ConnectionQuestionWindows: ConnectionAsking {
    public init() {}

    public func secret(title: String, message: String, offersToKeep: Bool) async -> (text: String, keep: Bool)? {
        await Self.ask { ConnectionQuestion(title: title, message: message, button: "Connect", asksForText: true, offersToKeep: offersToKeep, answer: $0) }
            .map { ($0.text, $0.keep) }
    }

    public func confirm(title: String, message: String, detail: String, button: String) async -> Bool {
        let wait = Wait()
        return await withTaskCancellationHandler {
            await Self.ask { answer in
                let question = ConnectionQuestion(title: title, message: message, detail: detail, button: button, asksForText: false, answer: answer)
                wait.question = question
                if wait.isOver { DispatchQueue.main.async { question.finish(false) } }
                return question
            } != nil
        } onCancel: {
            // Who asked is gone: a "yes" would do nothing any more.
            Task { @MainActor in wait.end() }
        }
    }

    /// A question that goes away with its task, which may be over before its window is there.
    @MainActor
    private final class Wait {
        var question: ConnectionQuestion?
        var isOver = false
        nonisolated init() {}
        func end() {
            isOver = true
            question?.finish(false)
        }
    }

    public func waiting(title: String, message: String) async {
        let wait = Wait()
        await withTaskCancellationHandler {
            _ = await Self.ask { answer in
                let question = ConnectionQuestion(title: title, message: message, button: "", asksForText: false, answer: answer)
                wait.question = question
                if wait.isOver { DispatchQueue.main.async { question.finish(false) } }
                return question
            }
        } onCancel: {
            Task { @MainActor in wait.end() }
        }
    }

    @MainActor
    private static func ask(_ make: @escaping @MainActor (@escaping (Bool) -> Void) -> ConnectionQuestion) async -> (text: String, keep: Bool)? {
        await withCheckedContinuation { continuation in
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 200), styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            var question: ConnectionQuestion!
            var observer: NSObjectProtocol?
            question = make { accepted in
                if let observer { NotificationCenter.default.removeObserver(observer) }
                let given = (question.text, question.keep)
                window.close()
                continuation.resume(returning: accepted ? given : nil)
            }
            window.title = "TableGlass"
            window.contentViewController = NSHostingController(rootView: ConnectionQuestionView(question: question))
            window.center()
            #if DEBUG
            if DebugDriver.keepsWindowsHidden { window.level = DebugDriver.hiddenLevel }
            #endif
            let asked = question!
            observer = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { _ in
                MainActor.assumeIsolated { asked.finish(false) }
            }
            window.makeKeyAndOrderFront(nil)
        }
    }
}
