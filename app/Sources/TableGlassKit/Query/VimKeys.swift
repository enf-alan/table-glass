import Foundation

/// The editor's Vim key binding: the usual motions, operators, text objects and modes, worked out on plain text.
/// It holds what has been typed of a command; the text view makes the changes it returns.
struct VimKeys {
    enum Mode: String, Sendable {
        case normal = "NORMAL"
        case insert = "INSERT"
        case visual = "VISUAL"
        case visualLine = "VISUAL LINE"
    }

    enum Action: Equatable {
        case undo, redo, find, findNext, findPrevious, save, joinHalfPage(Int)
    }

    struct Outcome: Equatable {
        var edit: TextEdit?
        var selection: NSRange?
        var action: Action?
        /// The key belongs to the editor (insert mode, or a key Vim has no use for).
        var passes = false
    }

    private(set) var mode = Mode.normal
    /// What is typed of a command so far, for the status text.
    private(set) var typed = ""
    private(set) var register = (text: "", lines: false)
    private var visualAnchor = 0
    private var visualHead = 0
    private var lastFind: (key: String, sign: String)?
    /// The last change, for ".": its keys, and what was typed after it.
    private var lastChange: (keys: [String], inserted: String)?
    private var insertStart: (location: Int, length: Int, keys: [String])?
    private var repeating = false

    /// What the keys typed so far mean.
    private enum Parsed {
        case incomplete
        case unknown
        case command(count: Int?, name: String, argument: String?, target: String?, targetArgument: String?)
    }

    private static let operators: Set<String> = ["d", "c", "y", ">", "<", "gu", "gU"]
    private static let withSign: Set<String> = ["f", "F", "t", "T", "r"]
    private static let motions: Set<String> = [
        "h", "j", "k", "l", "w", "W", "b", "B", "e", "E", "0", "^", "$", "G", "gg", "f", "F", "t", "T", ";", ",", "{", "}", "%", " ",
    ]

    private var keys: [String] = []

    /// Leaves insert or visual mode, or drops a command half typed.
    mutating func escape(text: String, selection: NSRange) -> Outcome {
        keys = []
        typed = ""
        let whole = text as NSString
        switch mode {
        case .insert:
            mode = .normal
            if let start = insertStart {
                let added = whole.length - start.length
                let inserted = added > 0 && start.location + added <= whole.length ? whole.substring(with: NSRange(location: start.location, length: added)) : ""
                lastChange = (start.keys, inserted)
                insertStart = nil
            }
            let line = EditorCarets.lineStart(whole, selection.location)
            return Outcome(selection: NSRange(location: max(line, selection.location - 1), length: 0))
        case .visual, .visualLine:
            mode = .normal
            return Outcome(selection: NSRange(location: Self.onCharacter(whole, visualHead), length: 0))
        case .normal:
            return Outcome(selection: NSRange(location: Self.onCharacter(whole, selection.location), length: 0))
        }
    }

    mutating func press(_ key: String, control: Bool = false, text: String, selection: NSRange) -> Outcome {
        if mode == .insert { return Outcome(passes: true) }
        let whole = text as NSString
        if control {
            switch key {
            case "r": return Outcome(action: .redo)
            case "d": return Outcome(action: .joinHalfPage(1))
            case "u": return Outcome(action: .joinHalfPage(-1))
            default: return Outcome(passes: true)
            }
        }
        keys.append(key)
        typed = keys.joined()
        switch Self.parse(keys, visual: mode != .normal) {
        case .incomplete:
            return Outcome()
        case .unknown:
            keys = []
            typed = ""
            return Outcome()
        case .command(let count, let name, let argument, let target, let targetArgument):
            let used = keys
            keys = []
            typed = ""
            if mode == .normal {
                return normal(count, name, argument, target, targetArgument, used, whole, min(selection.location, whole.length))
            }
            return visual(count, name, argument, target, whole)
        }
    }

    // MARK: Reading the keys

    private static func parse(_ keys: [String], visual: Bool) -> Parsed {
        var index = 0
        func number() -> Int? {
            var digits = ""
            while index < keys.count, let sign = keys[index].first, sign.isASCII, sign.isNumber, !(digits.isEmpty && sign == "0") {
                digits.append(sign)
                index += 1
            }
            return digits.isEmpty ? nil : min(Int(digits) ?? 9999, 99_999)
        }
        func name() -> String? {
            guard index < keys.count else { return nil }
            var found = keys[index]
            index += 1
            if found == "g" {
                guard index < keys.count else { return nil }
                found += keys[index]
                index += 1
            }
            return found
        }
        let count = number()
        guard let command = name() else { return .incomplete }
        if withSign.contains(command) {
            guard index < keys.count else { return .incomplete }
            return .command(count: count, name: command, argument: keys[index], target: nil, targetArgument: nil)
        }
        if visual, command == "i" || command == "a" {
            guard index < keys.count else { return .incomplete }
            return .command(count: count, name: command + "object", argument: keys[index], target: nil, targetArgument: nil)
        }
        guard !visual, operators.contains(command) else {
            return .command(count: count, name: command, argument: nil, target: nil, targetArgument: nil)
        }
        let second = number()
        let times = count == nil && second == nil ? nil : (count ?? 1) * (second ?? 1)
        guard let target = name() else { return .incomplete }
        if target == command || (command.hasPrefix("g") && target == String(command.last!)) {
            return .command(count: times, name: command, argument: nil, target: "line", targetArgument: nil)
        }
        if target == "i" || target == "a" || withSign.contains(target) {
            guard index < keys.count else { return .incomplete }
            return .command(count: times, name: command, argument: nil, target: target, targetArgument: keys[index])
        }
        return motions.contains(target) ? .command(count: times, name: command, argument: nil, target: target, targetArgument: nil) : .unknown
    }

    // MARK: Places in the text

    /// In normal mode the caret stands on a character, not behind the last one of its line.
    static func onCharacter(_ text: NSString, _ index: Int) -> Int {
        let at = min(max(index, 0), text.length)
        let start = EditorCarets.lineStart(text, at), end = EditorCarets.lineEnd(text, at)
        return at == end && end > start ? EditorCarets.target(.left, from: at, in: text) : at
    }

    private static func firstNonBlank(_ text: NSString, _ index: Int) -> Int {
        var at = EditorCarets.lineStart(text, index)
        let end = EditorCarets.lineEnd(text, index)
        while at < end, [32, 9].contains(text.character(at: at)) { at += 1 }
        return at
    }

    /// 0: space, 1: a word, 2: signs.
    private static func kind(_ text: NSString, _ index: Int, big: Bool) -> Int {
        if [32, 9, 10, 13].contains(text.character(at: index)) { return 0 }
        return big || EditorCarets.isWord(text, index) ? 1 : 2
    }

    private struct Target {
        var place: Int
        /// The character at the place is part of what an operator takes.
        var inclusive = false
        var lines = false
    }

    private mutating func motion(_ name: String, _ argument: String?, count: Int?, from: Int, in text: NSString, forOperator: Bool) -> Target? {
        let times = count ?? 1
        var at = from
        switch name {
        case "h":
            for _ in 0..<times where at > EditorCarets.lineStart(text, at) { at = EditorCarets.target(.left, from: at, in: text) }
            return Target(place: at)
        case "l", " ":
            for _ in 0..<times where at < EditorCarets.lineEnd(text, at) { at = EditorCarets.target(.right, from: at, in: text) }
            return Target(place: at)
        case "j", "k":
            let column = at - EditorCarets.lineStart(text, at)
            var line = EditorCarets.lineStart(text, at)
            for _ in 0..<times {
                if name == "j" {
                    let end = EditorCarets.lineEnd(text, line)
                    if end >= text.length { break }
                    line = end + 1
                } else {
                    if line == 0 { break }
                    line = EditorCarets.lineStart(text, line - 1)
                }
            }
            return Target(place: min(line + column, EditorCarets.lineEnd(text, line)), lines: true)
        case "w", "W":
            let big = name == "W"
            for step in 0..<times {
                guard at < text.length else { break }
                let start = Self.kind(text, at, big: big)
                while at < text.length, start != 0, Self.kind(text, at, big: big) == start { at += 1 }
                // An operator on the last word of a line stops at the end of that line.
                let lineEnd = EditorCarets.lineEnd(text, at)
                while at < text.length, Self.kind(text, at, big: big) == 0 { at += 1 }
                if forOperator, step == times - 1, at > lineEnd { at = max(lineEnd, from) }
            }
            return Target(place: at)
        case "b", "B":
            let big = name == "B"
            for _ in 0..<times {
                while at > 0, Self.kind(text, at - 1, big: big) == 0 { at -= 1 }
                guard at > 0 else { break }
                let start = Self.kind(text, at - 1, big: big)
                while at > 0, Self.kind(text, at - 1, big: big) == start { at -= 1 }
            }
            return Target(place: at)
        case "e", "E":
            let big = name == "E"
            for _ in 0..<times {
                var next = at + 1
                while next < text.length, Self.kind(text, next, big: big) == 0 { next += 1 }
                guard next < text.length else { break }
                let start = Self.kind(text, next, big: big)
                while next + 1 < text.length, Self.kind(text, next + 1, big: big) == start { next += 1 }
                at = next
            }
            return Target(place: at, inclusive: true)
        case "0": return Target(place: EditorCarets.lineStart(text, at))
        case "^": return Target(place: Self.firstNonBlank(text, at))
        case "$":
            for _ in 1..<max(times, 1) { at = min(EditorCarets.lineEnd(text, at) + 1, text.length) }
            return Target(place: EditorCarets.lineEnd(text, at))
        case "G", "gg":
            guard count != nil || name == "gg" else { return Target(place: Self.firstNonBlank(text, text.length), lines: true) }
            var line = 0
            for _ in 1..<max(times, 1) {
                let end = EditorCarets.lineEnd(text, line)
                if end >= text.length { break }
                line = end + 1
            }
            return Target(place: Self.firstNonBlank(text, line), lines: true)
        case "{", "}":
            func isEmptyLine(_ line: Int) -> Bool { EditorCarets.lineEnd(text, line) == line }
            for _ in 0..<times {
                var line = EditorCarets.lineStart(text, at)
                repeat {
                    if name == "}" {
                        let end = EditorCarets.lineEnd(text, line)
                        if end >= text.length { line = text.length; break }
                        line = end + 1
                    } else {
                        if line == 0 { break }
                        line = EditorCarets.lineStart(text, line - 1)
                    }
                } while !isEmptyLine(line)
                at = line
            }
            return Target(place: at)
        case "%":
            let pairs: [unichar: (unichar, Int)] = [40: (41, 1), 41: (40, -1), 91: (93, 1), 93: (91, -1), 123: (125, 1), 125: (123, -1)]
            let end = EditorCarets.lineEnd(text, at)
            while at < end, pairs[text.character(at: at)] == nil { at += 1 }
            guard at < end, let (other, step) = pairs[text.character(at: at)] else { return nil }
            let own = text.character(at: at)
            var depth = 0
            while at >= 0, at < text.length {
                let sign = text.character(at: at)
                if sign == own { depth += 1 } else if sign == other { depth -= 1 }
                if depth == 0 { return Target(place: at, inclusive: true) }
                at += step
            }
            return nil
        case "f", "F", "t", "T":
            guard let argument else { return nil }
            lastFind = (name, argument)
            return find(name, argument, times, from, text)
        case ";", ",":
            guard let last = lastFind else { return nil }
            let turned = ["f": "F", "F": "f", "t": "T", "T": "t"]
            return find(name == ";" ? last.key : turned[last.key]!, last.sign, times, from, text, again: true)
        default: return nil
        }
    }

    private func find(_ key: String, _ sign: String, _ times: Int, _ from: Int, _ text: NSString, again: Bool = false) -> Target? {
        let forward = key == "f" || key == "t"
        let start = EditorCarets.lineStart(text, from), end = EditorCarets.lineEnd(text, from)
        var at = from
        // "t" stands right before the last find: repeated, it goes on behind it.
        if again, key == "t" { at += 1 }
        if again, key == "T" { at -= 1 }
        for _ in 0..<times {
            let range = forward ? NSRange(location: min(at + 1, end), length: max(0, end - at - 1)) : NSRange(location: start, length: max(0, at - start))
            let found = text.range(of: sign, options: forward ? [] : .backwards, range: range)
            guard found.location != NSNotFound else { return nil }
            at = found.location
        }
        switch key {
        case "t": at -= 1
        case "T": at += 1
        default: break
        }
        return Target(place: at, inclusive: forward)
    }

    /// "iw", "a(", "i'" and the like.
    private static func object(_ around: Bool, _ sign: String, at index: Int, in text: NSString) -> NSRange? {
        switch sign {
        case "w", "W":
            guard index < text.length else { return nil }
            let big = sign == "W"
            let own = kind(text, index, big: big)
            var from = index, to = index + 1
            let lineStart = EditorCarets.lineStart(text, index), lineEnd = EditorCarets.lineEnd(text, index)
            while from > lineStart, kind(text, from - 1, big: big) == own { from -= 1 }
            while to < lineEnd, kind(text, to, big: big) == own { to += 1 }
            if around {
                let end = to
                while to < lineEnd, kind(text, to, big: big) == 0 { to += 1 }
                if to == end { while from > lineStart, kind(text, from - 1, big: big) == 0 { from -= 1 } }
            }
            return NSRange(location: from, length: to - from)
        case "'", "\"", "`":
            let line = NSRange(location: EditorCarets.lineStart(text, index), length: EditorCarets.lineEnd(text, index) - EditorCarets.lineStart(text, index))
            var places: [Int] = []
            var from = line.location
            while from < line.location + line.length {
                let found = text.range(of: sign, options: [], range: NSRange(location: from, length: line.location + line.length - from))
                if found.location == NSNotFound { break }
                places.append(found.location)
                from = found.location + 1
            }
            var pair = 0
            while pair + 1 < places.count {
                if index <= places[pair + 1] {
                    let inner = NSRange(location: places[pair] + 1, length: places[pair + 1] - places[pair] - 1)
                    return around ? NSRange(location: inner.location - 1, length: inner.length + 2) : inner
                }
                pair += 2
            }
            return nil
        case "(", ")", "b", "[", "]", "{", "}", "B":
            let (open, close): (unichar, unichar) = "()b".contains(sign) ? (40, 41) : "[]".contains(sign) ? (91, 93) : (123, 125)
            var depth = 0
            var from = min(index, text.length - 1)
            guard from >= 0 else { return nil }
            if text.character(at: from) == close { from -= 1 }
            while from >= 0 {
                let sign = text.character(at: from)
                if sign == close { depth += 1 } else if sign == open {
                    if depth == 0 { break }
                    depth -= 1
                }
                from -= 1
            }
            guard from >= 0 else { return nil }
            depth = 0
            var to = from + 1
            while to < text.length {
                let sign = text.character(at: to)
                if sign == open { depth += 1 } else if sign == close {
                    if depth == 0 { break }
                    depth -= 1
                }
                to += 1
            }
            guard to < text.length else { return nil }
            return around ? NSRange(location: from, length: to - from + 1) : NSRange(location: from + 1, length: to - from - 1)
        default: return nil
        }
    }

    /// The whole lines a range touches, with the break behind the last one.
    private static func lines(_ range: NSRange, in text: NSString) -> NSRange {
        let start = EditorCarets.lineStart(text, range.location)
        var last = range.location + range.length
        // The break behind a line belongs to that line, not to the next one.
        if range.length > 0, last <= text.length, text.character(at: last - 1) == 10 { last -= 1 }
        let end = EditorCarets.lineEnd(text, last)
        return NSRange(location: start, length: min(end + 1, text.length) - start)
    }

    // MARK: Changes

    private mutating func insert(_ keys: [String], at location: Int, length: Int) {
        mode = .insert
        insertStart = (location, length, keys)
    }

    /// One of d, c, y, >, <, gu, gU on a range.
    private mutating func apply(_ name: String, _ range: NSRange, lines: Bool, _ used: [String], _ text: NSString, caret: Int) -> Outcome {
        let source = text.substring(with: range)
        if ["d", "c", "y"].contains(name) {
            register = (lines && !source.hasSuffix("\n") ? source + "\n" : source, lines)
        }
        func place(_ index: Int) -> NSRange { NSRange(location: index, length: 0) }
        switch name {
        case "y":
            mode = .normal
            return Outcome(selection: place(lines ? min(caret, range.location + max(0, range.length - 1)) : range.location))
        case "d":
            mode = .normal
            if !repeating { lastChange = (used, "") }
            var cut = range
            // The last line goes with the break before it.
            if lines, !source.hasSuffix("\n"), cut.location > 0 { cut = NSRange(location: cut.location - 1, length: cut.length + 1) }
            let left = text.replacingCharacters(in: cut, with: "") as NSString
            let at = lines ? Self.firstNonBlank(left, min(cut.location == range.location ? range.location : EditorCarets.lineStart(left, left.length), left.length))
                : Self.onCharacter(left, cut.location)
            return Outcome(edit: TextEdit(range: cut, replacement: "", selection: place(at)))
        case "c":
            // Lines keep one empty line, with its indent.
            var kept = ""
            var cut = range
            if lines {
                if source.hasSuffix("\n") { cut.length -= 1 }
                kept = String(source.prefix { $0 == " " || $0 == "\t" })
            }
            let at = cut.location + (kept as NSString).length
            insert(used, at: at, length: text.length - cut.length + (kept as NSString).length)
            return Outcome(edit: TextEdit(range: cut, replacement: kept, selection: place(at)))
        case "gu", "gU", "~":
            mode = .normal
            if !repeating { lastChange = (used, "") }
            let changed = name == "gu" ? source.lowercased() : name == "gU" ? source.uppercased()
                : String(source.map { $0.isLowercase ? Character($0.uppercased()) : Character($0.lowercased()) })
            return Outcome(edit: TextEdit(range: range, replacement: changed, selection: place(range.location)))
        default:
            mode = .normal
            if !repeating { lastChange = (used, "") }
            let whole = Self.lines(range, in: text)
            var body = text.substring(with: whole)
            let endsWithBreak = body.hasSuffix("\n")
            if endsWithBreak { body.removeLast() }
            let result = body.components(separatedBy: "\n").map { line -> String in
                if name == ">" { return line.isEmpty ? line : "  " + line }
                return line.hasPrefix("\t") ? String(line.dropFirst()) : String(line.dropFirst(line.prefix(2).prefix { $0 == " " }.count))
            }.joined(separator: "\n") + (endsWithBreak ? "\n" : "")
            let after = text.replacingCharacters(in: whole, with: result) as NSString
            return Outcome(edit: TextEdit(range: whole, replacement: result, selection: place(Self.firstNonBlank(after, whole.location))))
        }
    }

    private mutating func put(before: Bool, times: Int, over range: NSRange?, _ used: [String], _ text: NSString, at: Int) -> Outcome {
        guard !register.text.isEmpty else { return Outcome() }
        if !repeating { lastChange = (used, "") }
        let content = String(repeating: register.text, count: times)
        let length = (content as NSString).length
        if let range {
            register = (text.substring(with: range), false)
            return Outcome(edit: TextEdit(range: range, replacement: content, selection: NSRange(location: max(range.location, range.location + length - 1), length: 0)))
        }
        if register.lines {
            let end = EditorCarets.lineEnd(text, at)
            if before {
                let start = EditorCarets.lineStart(text, at)
                return Outcome(edit: TextEdit(range: NSRange(location: start, length: 0), replacement: content, selection: NSRange(location: start, length: 0)))
            }
            if end >= text.length {
                // Below the last line, which has no break of its own.
                return Outcome(edit: TextEdit(range: NSRange(location: text.length, length: 0), replacement: "\n" + String(content.dropLast()), selection: NSRange(location: text.length + 1, length: 0)))
            }
            return Outcome(edit: TextEdit(range: NSRange(location: end + 1, length: 0), replacement: content, selection: NSRange(location: end + 1, length: 0)))
        }
        let place = before || at >= EditorCarets.lineEnd(text, at) ? at : EditorCarets.target(.right, from: at, in: text)
        return Outcome(edit: TextEdit(range: NSRange(location: place, length: 0), replacement: content, selection: NSRange(location: place + max(0, length - 1), length: 0)))
    }

    private mutating func normal(_ count: Int?, _ name: String, _ argument: String?, _ target: String?, _ targetArgument: String?, _ used: [String], _ text: NSString, _ at: Int) -> Outcome {
        let times = count ?? 1
        func place(_ index: Int) -> NSRange { NSRange(location: index, length: 0) }
        let lineStart = EditorCarets.lineStart(text, at), lineEnd = EditorCarets.lineEnd(text, at)

        if let target {
            if target == "line" {
                var end = lineEnd
                for _ in 1..<max(times, 1) where end < text.length { end = EditorCarets.lineEnd(text, end + 1) }
                return apply(name, NSRange(location: lineStart, length: min(end + 1, text.length) - lineStart), lines: true, used, text, caret: at)
            }
            if target == "i" || target == "a" {
                guard let range = Self.object(target == "a", targetArgument ?? "", at: at, in: text) else { return Outcome() }
                return apply(name, range, lines: false, used, text, caret: at)
            }
            // "cw" leaves the space behind the word, like "ce".
            let onWord = at < text.length && Self.kind(text, at, big: false) != 0
            let motionName = name == "c" && onWord && target.lowercased() == "w" ? (target == "w" ? "e" : "E") : target
            let begin = motionName != target && at + 1 < text.length && Self.kind(text, at + 1, big: target == "W") != Self.kind(text, at, big: target == "W") && times == 1 ? at - 1 : at
            guard let goal = motion(motionName, targetArgument, count: count, from: begin, in: text, forOperator: true) else { return Outcome() }
            var from = min(at, goal.place), to = max(at, goal.place)
            if goal.lines {
                let start = EditorCarets.lineStart(text, from)
                let whole = NSRange(location: start, length: min(EditorCarets.lineEnd(text, to) + 1, text.length) - start)
                return apply(name, whole, lines: true, used, text, caret: at)
            }
            if goal.inclusive, goal.place >= at { to = min(EditorCarets.target(.right, from: goal.place, in: text), text.length) }
            if goal.inclusive, goal.place < at { from = goal.place; to = min(at + 1, text.length) }
            guard to > from else {
                if name == "c" { insert(used, at: at, length: text.length) }
                return Outcome()
            }
            return apply(name, NSRange(location: from, length: to - from), lines: false, used, text, caret: at)
        }

        switch name {
        case "i":
            insert(used, at: at, length: text.length)
            return Outcome(selection: place(at))
        case "a":
            let next = at < lineEnd ? EditorCarets.target(.right, from: at, in: text) : at
            insert(used, at: next, length: text.length)
            return Outcome(selection: place(next))
        case "I":
            let first = Self.firstNonBlank(text, at)
            insert(used, at: first, length: text.length)
            return Outcome(selection: place(first))
        case "A":
            insert(used, at: lineEnd, length: text.length)
            return Outcome(selection: place(lineEnd))
        case "o", "O":
            let indent = text.substring(with: NSRange(location: lineStart, length: Self.firstNonBlank(text, at) - lineStart))
            let size = (indent as NSString).length
            let spot = name == "o" ? lineEnd : lineStart
            let caret = name == "o" ? spot + 1 + size : spot + size
            insert(used, at: caret, length: text.length + size + 1)
            return Outcome(edit: TextEdit(range: place(spot), replacement: name == "o" ? "\n" + indent : indent + "\n", selection: place(caret)))
        case "x", "s", "X":
            var from = at, to = at
            for _ in 0..<times {
                if name == "X" { if from > lineStart { from = EditorCarets.target(.left, from: from, in: text) } }
                else if to < lineEnd { to = EditorCarets.target(.right, from: to, in: text) }
            }
            if to == from {
                if name == "s" { insert(used, at: at, length: text.length) }
                return Outcome()
            }
            return apply(name == "s" ? "c" : "d", NSRange(location: from, length: to - from), lines: false, used, text, caret: at)
        case "D", "C":
            guard lineEnd > at else {
                if name == "C" { insert(used, at: at, length: text.length) }
                return Outcome()
            }
            return apply(name == "D" ? "d" : "c", NSRange(location: at, length: lineEnd - at), lines: false, used, text, caret: at)
        case "S": return apply("c", Self.lines(place(at), in: text), lines: true, used, text, caret: at)
        case "Y": return apply("y", Self.lines(place(at), in: text), lines: true, used, text, caret: at)
        case "p", "P": return put(before: name == "P", times: times, over: nil, used, text, at: at)
        case "r":
            guard at + times <= lineEnd, let argument else { return Outcome() }
            if !repeating { lastChange = (used, "") }
            let filled = argument == "\r" ? "\n" : String(repeating: argument, count: times)
            return Outcome(edit: TextEdit(range: NSRange(location: at, length: times), replacement: filled, selection: place(at + times - 1)))
        case "~":
            guard at < lineEnd else { return Outcome() }
            let range = NSRange(location: at, length: min(times, lineEnd - at))
            var outcome = apply("~", range, lines: false, used, text, caret: at)
            outcome.edit?.selection = place(min(at + range.length, max(lineStart, lineEnd - 1)))
            return outcome
        case "J":
            guard lineEnd < text.length else { return Outcome() }
            if !repeating { lastChange = (used, "") }
            var next = lineEnd + 1
            while next < text.length, [32, 9].contains(text.character(at: next)) { next += 1 }
            let gap = next < text.length && text.character(at: next) != 41 && lineEnd > lineStart ? " " : ""
            return Outcome(edit: TextEdit(range: NSRange(location: lineEnd, length: next - lineEnd), replacement: gap, selection: place(lineEnd)))
        case "u": return Outcome(action: .undo)
        case "/", "?": return Outcome(action: .find)
        case "n": return Outcome(action: .findNext)
        case "N": return Outcome(action: .findPrevious)
        case "v", "V":
            mode = name == "v" ? .visual : .visualLine
            (visualAnchor, visualHead) = (at, at)
            return Outcome(selection: visualRange(text))
        case ".":
            guard let last = lastChange else { return Outcome() }
            repeating = true
            defer { repeating = false }
            var outcome = Outcome()
            for key in last.keys { outcome = press(key, text: text as String, selection: place(at)) }
            if mode == .insert {
                mode = .normal
                insertStart = nil
                // The text typed the last time goes in with the same change.
                let caret = outcome.edit?.selection.location ?? outcome.selection?.location ?? at
                if var edit = outcome.edit {
                    let inner = caret - edit.range.location
                    edit.replacement = (edit.replacement as NSString).replacingCharacters(in: NSRange(location: inner, length: 0), with: last.inserted)
                    outcome.edit = edit
                } else if !last.inserted.isEmpty {
                    outcome.edit = TextEdit(range: place(caret), replacement: last.inserted, selection: place(caret))
                }
                outcome.selection = nil
                outcome.edit?.selection = place(max(caret, caret + (last.inserted as NSString).length - 1))
            }
            return outcome
        case "ZZ": return Outcome(action: .save)
        default:
            guard Self.motions.contains(name), let goal = motion(name, argument, count: count, from: at, in: text, forOperator: false) else { return Outcome() }
            return Outcome(selection: place(Self.onCharacter(text, goal.place)))
        }
    }

    // MARK: Visual mode

    private func visualRange(_ text: NSString) -> NSRange {
        let from = min(visualAnchor, visualHead), to = max(visualAnchor, visualHead)
        if mode == .visualLine {
            let start = EditorCarets.lineStart(text, from)
            return NSRange(location: start, length: min(EditorCarets.lineEnd(text, to) + 1, text.length) - start)
        }
        return NSRange(location: from, length: min(EditorCarets.target(.right, from: to, in: text), text.length) - from)
    }

    private mutating func visual(_ count: Int?, _ name: String, _ argument: String?, _ target: String?, _ text: NSString) -> Outcome {
        let range = visualRange(text)
        let lines = mode == .visualLine
        // "." after a visual change repeats it for the same number of characters.
        let used = lines ? [name == "x" ? "d" : name] + [String(name.last ?? "d")] : []
        switch name {
        case "v", "V":
            let wanted: Mode = name == "v" ? .visual : .visualLine
            if mode == wanted { return escape(text: text as String, selection: range) }
            mode = wanted
            return Outcome(selection: visualRange(text))
        case "o":
            (visualAnchor, visualHead) = (visualHead, visualAnchor)
            return Outcome(selection: range)
        case "d", "x", "c", "s", "y", ">", "<", "gu", "gU", "~", "u", "U", "D", "Y", "X", "S":
            let command = ["x": "d", "s": "c", "u": "gu", "U": "gU", "D": "d", "Y": "y", "X": "d", "S": "c"][name] ?? name
            let whole = ["D", "Y", "X", "S"].contains(name) ? Self.lines(range, in: text) : range
            let kept = lastChange
            let outcome = apply(command, whole, lines: lines || whole != range, used, text, caret: range.location)
            if used.isEmpty, mode != .insert { lastChange = kept }
            return outcome
        case "p", "P":
            mode = .normal
            return put(before: false, times: count ?? 1, over: range, ["p"], text, at: range.location)
        case "J":
            mode = .normal
            let joined = text.substring(with: range).components(separatedBy: "\n").enumerated()
                .map { $0.offset == 0 ? $0.element : $0.element.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
            return Outcome(edit: TextEdit(range: range, replacement: joined + (lines && text.substring(with: range).hasSuffix("\n") ? "\n" : ""), selection: NSRange(location: range.location, length: 0)))
        case "iobject", "aobject":
            guard let found = Self.object(name.hasPrefix("a"), argument ?? "", at: visualHead, in: text), found.length > 0 else { return Outcome() }
            (visualAnchor, visualHead) = (found.location, found.location + found.length - 1)
            return Outcome(selection: visualRange(text))
        case "/": return Outcome(action: .find)
        default:
            guard Self.motions.contains(name), let goal = motion(name, argument, count: count, from: visualHead, in: text, forOperator: false) else { return Outcome() }
            visualHead = Self.onCharacter(text, goal.place)
            return Outcome(selection: visualRange(text))
        }
    }

    /// The caret was put somewhere with the mouse.
    mutating func placed(_ selection: NSRange, in text: String) {
        guard mode != .insert else { return }
        keys = []
        typed = ""
        if selection.length > 0 {
            mode = .visual
            (visualAnchor, visualHead) = (selection.location, selection.location + selection.length - 1)
        } else {
            mode = .normal
        }
    }
}
