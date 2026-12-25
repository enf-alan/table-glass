import Foundation
import TableGlassCore

/// A statement that went to the server, as the console log lists it.
public struct SentLine: Equatable, Sendable {
    public var text: String
    public var time: Date
    public var elapsedMs: Double
    public var failed: Bool
}

/// Hears of every statement of one connection, also those the app sends on its own.
public final class StatementLog: StatementWatcher, @unchecked Sendable {
    /// Set while a statement runs that the app lists itself, with its outcome: one typed by the user, or a commit.
    @TaskLocal static var isTyped = false

    private let lock = NSLock()
    private var told: (@Sendable (SentLine) -> Void)?

    public init() {}

    public func onSent(_ told: (@Sendable (SentLine) -> Void)?) { lock.withLock { self.told = told } }

    public func sent(statement: SentStatement) {
        tell(SentLine(
            text: statement.sql, time: Date(timeIntervalSince1970: statement.sentAtMs / 1000), elapsedMs: statement.elapsedMs, failed: statement.failed
        ))
    }

    private func tell(_ line: SentLine) { lock.withLock { told }?(line) }

    /// Runs work the core does not tell of (Redis and MongoDB) and lists it as `text`.
    func timing<T>(_ text: @autoclosure () -> String, _ work: () async throws -> T) async throws -> T {
        guard !Self.isTyped else { return try await work() }
        let text = text(), began = Date()
        func end(failed: Bool) { tell(SentLine(text: text, time: began, elapsedMs: Date().timeIntervalSince(began) * 1000, failed: failed)) }
        do {
            let answer = try await work()
            end(failed: false)
            return answer
        } catch {
            end(failed: true)
            throw error
        }
    }
}

/// "Network stats": what the statements of this connection took.
public struct NetworkStats: Equatable, Sendable {
    public private(set) var count = 0
    public private(set) var failures = 0
    public private(set) var lastMs: Double?
    public private(set) var slowestMs: Double = 0
    private var totalMs: Double = 0
    /// A sign of life there and back, without any work for the server.
    public var roundTripMs: Double?

    public init() {}

    public var averageMs: Double? { count == 0 ? nil : totalMs / Double(count) }

    public mutating func add(_ ms: Double, failed: Bool = false) {
        count += 1
        if failed { failures += 1 }
        lastMs = ms
        totalMs += ms
        slowestMs = max(slowestMs, ms)
    }

    /// "0.4 ms", "12 ms", "1.20 s".
    public static func text(_ ms: Double?) -> String {
        guard let ms else { return "–" }
        return ms < 10 ? String(format: "%.1f ms", ms) : ms < 1000 ? "\(Int(ms.rounded())) ms" : String(format: "%.2f s", ms / 1000)
    }
}
