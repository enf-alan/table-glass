import Foundation

/// A date, a time, or both as a database writes them, taken apart so that a calendar can change it
/// and the rest (the zone, the way it is written) stays.
public struct DateText: Equatable, Sendable {
    public enum Parts: Equatable, Sendable { case date, time, both }

    public var date: Date
    public let parts: Parts
    /// Between date and time: a space, or "T".
    private let separator: String
    /// "+00", "Z" and the like, kept as it is.
    public let zone: String
    private let fraction: String
    private let original: Date
    private let hasSeconds: Bool

    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    /// What a column of this type holds; nil for a type without a date or a time.
    public static func parts(ofType name: String) -> Parts? {
        let type = name.lowercased()
        if type.hasPrefix("timestamp") || type.hasPrefix("datetime") { return .both }
        if type.hasPrefix("date") { return .date }
        if type.hasPrefix("time") { return .time }
        return nil
    }

    /// Whether values of this type carry a time zone.
    public static func hasZone(type name: String) -> Bool {
        let type = name.lowercased()
        return type.hasSuffix("tz") || type.contains("with time zone")
    }

    /// The value of a cell. An empty cell, or a text that is not a date, starts at `now`; with `zoned` it says
    /// the zone of this Mac, so that the server does not take the time for one of its own.
    public init(_ text: String, parts: Parts, zoned: Bool = false, now: Date = .now) {
        self.parts = parts
        if let match = text.firstMatch(of: /^(?:(\d{4})-(\d{2})-(\d{2}))?([ T])?(?:(\d{2}):(\d{2})(?::(\d{2})(\.\d+)?)?)?(Z|[+-]\d{2}(?::?\d{2}){0,2})?$/),
           match.1 != nil || match.5 != nil {
            func number(_ part: Substring?) -> Int? { part.flatMap { Int($0) } }
            var components = DateComponents()
            components.year = number(match.1) ?? 2000
            components.month = number(match.2) ?? 1
            components.day = number(match.3) ?? 1
            components.hour = number(match.5) ?? 0
            components.minute = number(match.6) ?? 0
            components.second = number(match.7) ?? 0
            if let found = Self.calendar.date(from: components) {
                date = found
                original = found
                separator = match.4.map(String.init) ?? " "
                fraction = match.8.map(String.init) ?? ""
                zone = match.9.map(String.init) ?? ""
                hasSeconds = match.7 != nil || match.5 == nil
                return
            }
        }
        // The clock on the wall, as if it were in the calendar's zone.
        let local = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: now)
        date = Self.calendar.date(from: local) ?? now
        original = .distantPast
        separator = " "
        fraction = ""
        let minutes = TimeZone.current.secondsFromGMT(for: now) / 60
        zone = zoned ? String(format: minutes % 60 == 0 ? "%@%02d" : "%@%02d:%02d", minutes < 0 ? "-" : "+", abs(minutes) / 60, abs(minutes) % 60) : ""
        hasSeconds = true
    }

    public var text: String {
        let part = Self.calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let day = String(format: "%04d-%02d-%02d", part.year ?? 0, part.month ?? 0, part.day ?? 0)
        var time = String(format: "%02d:%02d", part.hour ?? 0, part.minute ?? 0)
        if hasSeconds { time += String(format: ":%02d", part.second ?? 0) }
        // The fraction belongs to the second it was read with.
        let before = Self.calendar.dateComponents([.hour, .minute, .second], from: original)
        if before.hour == part.hour, before.minute == part.minute, before.second == part.second { time += fraction }
        switch parts {
        case .date: return day
        case .time: return time + zone
        case .both: return day + separator + time + zone
        }
    }
}

/// Bytes written as hex, for editing by hand.
public enum HexText {
    public static func text(_ data: Data) -> String {
        stride(from: 0, to: data.count, by: 16).map { start in
            data[data.startIndex + start..<min(data.startIndex + start + 16, data.endIndex)].map { String(format: "%02X", $0) }.joined(separator: " ")
        }.joined(separator: "\n")
    }

    /// Spaces and line breaks do not count, and "0x" may stand in front.
    public static func data(_ text: String) throws -> Data {
        var digits = text.filter { !$0.isWhitespace }
        if digits.lowercased().hasPrefix("0x") { digits.removeFirst(2) }
        if let wrong = digits.first(where: { !$0.isHexDigit || !$0.isASCII }) {
            throw ConnectionFailure("\"\(wrong)\" is not a hex digit. Use 0 to 9 and A to F.")
        }
        guard digits.count.isMultiple(of: 2) else {
            throw ConnectionFailure("Every byte needs two hex digits; the last one has only one.")
        }
        let all = Array(digits.utf8)
        return Data(stride(from: 0, to: all.count, by: 2).map { UInt8(String(decoding: all[$0...$0 + 1], as: UTF8.self), radix: 16)! })
    }
}
