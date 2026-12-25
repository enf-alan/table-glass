import SwiftUI

/// What the safe mode of a connection asks before statements are sent.
public enum SafeGate {
    /// Whether a statement only reads: SELECT, EXPLAIN or SHOW. Comments in front do not count.
    public static func isReadOnly(_ sql: String) -> Bool {
        var rest = Substring(sql)
        while true {
            rest = rest.drop(while: { $0.isWhitespace || $0 == "(" })
            if rest.hasPrefix("--") || rest.hasPrefix("#") {
                rest = rest.drop(while: { $0 != "\n" })
            } else if rest.hasPrefix("/*") {
                guard let end = rest.range(of: "*/") else { return false }
                rest = rest[end.upperBound...]
            } else {
                break
            }
        }
        let word = rest.prefix(while: { $0.isLetter }).lowercased()
        return word == "select" || word == "explain" || word == "show"
    }

    /// Whether a statement is an UPDATE or DELETE with no WHERE: it changes every row of its table.
    /// Text in quotes and comments does not count as a WHERE.
    public static func lacksWhere(_ sql: String) -> Bool {
        var bare = ""
        var rest = Substring(sql)
        while let character = rest.first {
            if rest.hasPrefix("--") || rest.hasPrefix("#") {
                rest = rest.drop(while: { $0 != "\n" })
            } else if rest.hasPrefix("/*") {
                guard let end = rest.range(of: "*/") else { break }
                rest = rest[end.upperBound...]
                bare.append(" ")
            } else if character == "'" || character == "\"" || character == "`" {
                // To the closing quote; a doubled quote stays inside.
                var inside = rest.dropFirst()
                while let next = inside.first {
                    inside = inside.dropFirst()
                    if next == "\\", character != "`" {
                        inside = inside.dropFirst()
                    } else if next == character {
                        if inside.first == character { inside = inside.dropFirst() } else { break }
                    }
                }
                rest = inside
                bare.append(" x ")
            } else {
                bare.append(character)
                rest = rest.dropFirst()
            }
        }
        let words = bare.lowercased().split(whereSeparator: { !($0.isLetter || $0.isNumber || $0 == "_") })
        guard let first = words.first, first == "update" || first == "delete" else { return false }
        return !words.contains("where")
    }

    /// Redis commands that only read.
    static let redisReads: Set<String> = [
        "GET", "MGET", "GETRANGE", "STRLEN", "EXISTS", "TYPE", "TTL", "PTTL", "EXPIRETIME", "PEXPIRETIME", "SCAN", "KEYS", "RANDOMKEY", "DBSIZE",
        "HGET", "HMGET", "HGETALL", "HKEYS", "HVALS", "HLEN", "HEXISTS", "HSTRLEN", "HSCAN", "HRANDFIELD",
        "LRANGE", "LLEN", "LINDEX", "LPOS", "SMEMBERS", "SCARD", "SISMEMBER", "SMISMEMBER", "SRANDMEMBER", "SSCAN", "SINTER", "SUNION", "SDIFF",
        "ZRANGE", "ZREVRANGE", "ZRANGEBYSCORE", "ZREVRANGEBYSCORE", "ZRANGEBYLEX", "ZCARD", "ZCOUNT", "ZSCORE", "ZMSCORE", "ZRANK", "ZREVRANK", "ZSCAN",
        "XRANGE", "XREVRANGE", "XLEN", "XINFO", "BITCOUNT", "GETBIT", "PFCOUNT", "GEOPOS", "GEODIST", "JSON.GET", "JSON.MGET", "JSON.TYPE",
        "INFO", "PING", "ECHO", "TIME", "LASTSAVE", "MEMORY", "OBJECT", "DUMP",
    ]

    /// MongoDB commands that only read.
    static let mongoReads: Set<String> = [
        "find", "count", "distinct", "listindexes", "listcollections", "listdatabases", "ping", "hello", "ismaster", "buildinfo",
        "dbstats", "collstats", "serverstatus", "connectionstatus", "explain", "usersinfo", "hostinfo", "datasize",
    ]

    /// The commands a MongoDB statement sends; none for a read, or text that is not a statement.
    private static func mongoCommands(_ statement: String) -> [JSONValue] {
        switch try? MongoText.request(statement, database: "db", rowLimit: nil) {
        case .command(let json, _): [json].compactMap { try? JSONValue(parsing: $0) }
        case .commands(let all): all.compactMap { try? JSONValue(parsing: $0) }
        default: []
        }
    }

    /// Whether a statement only reads, in the language of its connection.
    public static func isReadOnly(_ statement: String, language: QueryLanguage) -> Bool {
        switch language {
        case .sql:
            return isReadOnly(statement)
        case .redis:
            let word = statement.split(whereSeparator: \.isWhitespace).first.map { $0.uppercased() } ?? ""
            return redisReads.contains(word)
        case .mongo:
            guard let request = try? MongoText.request(statement, database: "db", rowLimit: nil) else { return false }
            // bulkWrite only writes.
            if case .commands = request { return false }
            guard case .command(let json, _) = request else { return true }
            guard let command = try? JSONValue(parsing: json), let name = command.fields?.first?.name.lowercased() else { return false }
            if name == "aggregate" {
                // A pipeline reads unless a stage writes its result somewhere.
                let stages = command["pipeline"]?.items ?? []
                return !stages.contains { stage in stage.fields?.contains { $0.name == "$out" || $0.name == "$merge" } ?? false }
            }
            return mongoReads.contains(name)
        }
    }

    /// Whether a statement changes or deletes everything it could: an UPDATE or DELETE with no WHERE,
    /// a MongoDB updateMany or deleteMany with an empty filter, a Redis FLUSHDB or FLUSHALL.
    public static func sweeps(_ statement: String, language: QueryLanguage) -> Bool {
        switch language {
        case .sql:
            return lacksWhere(statement)
        case .redis:
            let word = statement.split(whereSeparator: \.isWhitespace).first.map { $0.uppercased() } ?? ""
            return word == "FLUSHDB" || word == "FLUSHALL"
        case .mongo:
            let commands = mongoCommands(statement)
            let updates = commands.flatMap { $0["updates"]?.items ?? [] }
            let deletes = commands.flatMap { $0["deletes"]?.items ?? [] }
            return updates.contains { $0["q"]?.fields?.isEmpty == true && $0["multi"] == .bool(true) }
                || deletes.contains { $0["q"]?.fields?.isEmpty == true && $0["limit"]?.intValue == 0 }
        }
    }

    /// Whether this level asks before these statements.
    public static func asks(_ mode: SafeMode, for statements: [String], language: QueryLanguage = .sql) -> Bool {
        switch mode {
        case .silent: false
        case .alert1, .safe1: true
        case .alert2, .safe2: !statements.allSatisfy { isReadOnly($0, language: language) }
        }
    }

    /// Whether going from one level to another makes the connection less protected.
    public static func lowers(from old: SafeMode, to new: SafeMode) -> Bool {
        func rank(_ mode: SafeMode) -> Int {
            switch mode {
            case .silent: 0
            case .alert2: 1
            case .alert1: 2
            case .safe2: 3
            case .safe1: 4
            }
        }
        return rank(new) < rank(old)
    }
}

/// The question on screen before statements are sent, or before the level is lowered.
public struct SafePrompt: Equatable, Sendable {
    public enum Purpose: Equatable, Sendable {
        case send
        case changeLevel(SafeMode)
    }

    public let purpose: Purpose
    public let statements: [String]
    /// The password of the connection must be typed (Safe Mode 1 and 2).
    public let needsPassword: Bool
    /// How many of the statements are an UPDATE or DELETE with no WHERE.
    public var withoutWhere = 0
    /// True when the question is asked only because of those (the connection's level would not ask).
    public var onlyWarns = false
    /// What the statements are written in, for the wording of that warning.
    public var language = QueryLanguage.sql
    /// The AI agent that wants to send them; `nil` for the user.
    public var agent: String?
}

extension SafeMode {
    /// The shield in the toolbar.
    var symbol: String {
        switch self {
        case .silent: "shield"
        case .safe1, .safe2: "lock.shield"
        default: "exclamationmark.shield"
        }
    }
}

extension WorkspaceModel {
    /// The password of the connection as it is stored; `nil` or empty when there is none.
    private var storedPassword: String? {
        guard let password = passwordReader?(), !password.isEmpty else { return nil }
        return password
    }

    private var isSafeLevel: Bool { connection.safeMode == .safe1 || connection.safeMode == .safe2 }

    /// Asked before anything is sent to the database: `true` to go on.
    /// Silent Mode never asks; Alert Mode shows the statements; Safe Mode also
    /// wants the connection's password (when the connection has one stored).
    public func confirmSending(_ statements: [String]) async -> Bool {
        let language = queryLanguage
        let risky = settings?.warnsWithoutWhere == true ? statements.filter { SafeGate.sweeps($0, language: language) } : []
        if SafeGate.asks(connection.safeMode, for: statements, language: language) {
            var prompt = SafePrompt(purpose: .send, statements: statements, needsPassword: isSafeLevel && storedPassword != nil)
            prompt.language = language
            prompt.withoutWhere = risky.count
            return await ask(prompt)
        }
        guard !risky.isEmpty else { return true }
        // The level would not ask, but these change every row: show just them.
        var prompt = SafePrompt(purpose: .send, statements: risky, needsPassword: false)
        prompt.withoutWhere = risky.count
        prompt.language = language
        prompt.onlyWarns = true
        return await ask(prompt)
    }

    /// The question before an AI agent sends something: what the safe mode asks, and with `asksAnyway` also in
    /// Silent Mode. `appears` is told when there is a question, to bring the window forward.
    func confirmAgent(_ agent: String, sends statements: [String], asksAnyway: Bool, appears: () -> Void) async throws -> Bool {
        let language = queryLanguage
        let gate = SafeGate.asks(connection.safeMode, for: statements, language: language)
        let risky = statements.count { SafeGate.sweeps($0, language: language) }
        guard gate || asksAnyway || (risky > 0 && settings?.warnsWithoutWhere == true) else { return true }
        // Another question is answered first; this one waits for it.
        while safePrompt != nil { try await Task.sleep(for: .milliseconds(200)) }
        try Task.checkCancellation()
        var prompt = SafePrompt(purpose: .send, statements: statements, needsPassword: gate && isSafeLevel && storedPassword != nil)
        prompt.language = language
        prompt.withoutWhere = risky
        prompt.agent = agent
        appears()
        let asked = prompt
        return await withTaskCancellationHandler { await ask(asked) } onCancel: {
            Task { @MainActor in if self.safePrompt == asked { self.answerSafePrompt(send: false) } }
        }
    }

    /// The same question, asked for a window that covers this one (an import wizard): that window steps
    /// aside while the question is up, since the question shows on the window under it.
    func confirmSending(_ statements: [String], hide: () -> Void, show: () -> Void) async -> Bool {
        let language = queryLanguage
        let asks = SafeGate.asks(connection.safeMode, for: statements, language: language)
            || (settings?.warnsWithoutWhere == true && statements.contains { SafeGate.sweeps($0, language: language) })
        guard asks else { return true }
        hide()
        try? await Task.sleep(for: .milliseconds(500))
        let answer = await confirmSending(statements)
        try? await Task.sleep(for: .milliseconds(500))
        show()
        return answer
    }

    /// The toolbar's level menu: lowering the level from a safe mode wants the password first.
    public func requestSafeMode(_ mode: SafeMode) async {
        guard mode != connection.safeMode else { return }
        if isSafeLevel, SafeGate.lowers(from: connection.safeMode, to: mode), storedPassword != nil {
            guard await ask(SafePrompt(purpose: .changeLevel(mode), statements: [], needsPassword: true)) else { return }
        }
        setSafeMode(mode)
    }

    private func ask(_ prompt: SafePrompt) async -> Bool {
        // One question at a time: a second one is answered "no".
        guard safePrompt == nil else { return false }
        safePassword = ""
        safeProblem = nil
        safePrompt = prompt
        return await withCheckedContinuation { safeContinuation = $0 }
    }

    /// Whether a finger can stand in for the password now.
    var safeTakesFinger: Bool { safePrompt?.needsPassword == true && settings?.safeModeTouchID == true && finger.isAvailable }

    func answerSafePromptWithTouchID() async {
        guard let asked = safePrompt, safeTakesFinger else { return }
        let words = asked.purpose == .send ? "send the statements to \(connection.title)" : "change the safe mode of \(connection.title)"
        guard await finger.ask(words), safePrompt == asked else { return }
        finishSafePrompt(send: true)
    }

    /// Send or Cancel in the window.
    public func answerSafePrompt(send: Bool) {
        guard let prompt = safePrompt else { return }
        if send, prompt.needsPassword, safePassword != storedPassword {
            safeProblem = safePassword.isEmpty ? "Type the password of this connection." : "That is not the password of this connection."
            return
        }
        finishSafePrompt(send: send)
    }

    private func finishSafePrompt(send: Bool) {
        safePrompt = nil
        safePassword = ""
        safeProblem = nil
        let waiting = safeContinuation
        safeContinuation = nil
        waiting?.resume(returning: send)
    }
}

/// The window of Alert Mode and Safe Mode.
struct SafePromptView: View {
    @Bindable var model: WorkspaceModel
    let prompt: SafePrompt
    @FocusState private var passwordFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(title, systemImage: prompt.needsPassword ? "lock.shield" : "exclamationmark.shield")
                .font(.headline)
                .uiID("safe.title", text: title)
            Text(explanation)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if prompt.withoutWhere > 0, !prompt.onlyWarns {
                let warning = SafeWords.warning(prompt)
                Label(warning, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .uiID("safe.where", text: warning)
            }
            if !prompt.statements.isEmpty {
                let text = prompt.statements.map { $0.hasSuffix(";") ? $0 : $0 + ";" }.joined(separator: "\n")
                ScrollView {
                    Text(text)
                        .font(.system(.callout, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .uiID("safe.sql", text: text)
                }
                .frame(minHeight: 120, maxHeight: 240)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
            }
            if prompt.needsPassword {
                SecureField("Password of this connection", text: $model.safePassword)
                    .textFieldStyle(.roundedBorder)
                    .focused($passwordFocused)
                    .onSubmit { model.answerSafePrompt(send: true) }
                    .onAppear { passwordFocused = true }
                    .uiID("safe.password")
                if model.safeTakesFinger {
                    Button { Task { await model.answerSafePromptWithTouchID() } } label: {
                        Label("Use Touch ID", systemImage: "touchid")
                    }
                    .uiID("safe.touchID")
                    .task { await model.answerSafePromptWithTouchID() }
                } else if model.finger.isAvailable {
                    let hint = "Touch ID can stand in for the password: Preferences > Security > \(SettingItem.safeModeTouchID.label)."
                    Text(hint)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .uiID("safe.touchIDHint", text: hint)
                }
            }
            if let problem = model.safeProblem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
                    .uiID("safe.problem", text: problem)
            }
            HStack {
                Spacer()
                Button(prompt.agent == nil ? "Cancel" : "Deny") { model.answerSafePrompt(send: false) }
                    .keyboardShortcut(.cancelAction)
                    .uiID("safe.cancel")
                Button(prompt.agent != nil ? "Allow" : prompt.purpose == .send ? "Send" : "Change") { model.answerSafePrompt(send: true) }
                    .keyboardShortcut(.defaultAction)
                    .uiID("safe.send")
            }
        }
        .padding(18)
        .frame(width: 560)
    }

    private var level: String { model.connection.safeMode.label }

    private var title: String {
        switch prompt.purpose {
        case .send where prompt.agent != nil: "Approve AI Agent Query"
        case .send: prompt.onlyWarns ? SafeWords.title(prompt.language) : "\(level) is on"
        case .changeLevel(let mode): "Change \(level) to \(mode.label)?"
        }
    }

    private var explanation: String {
        switch prompt.purpose {
        case .send where prompt.agent != nil:
            let what = prompt.statements.count == 1 ? "this" : "these \(prompt.statements.count) statements"
            return "\(prompt.agent ?? "") wants to run \(what) on \(model.shortName)." + (prompt.needsPassword ? " Type the password of the connection to allow it." : "")
        case .send where prompt.onlyWarns:
            return SafeWords.question(prompt, connection: model.connection.title)
                + (model.connection.safeMode == .silent
                    ? "\n\nThis connection is in Silent Mode. The question comes from \"\(SettingItem.warnsWithoutWhere.label)\" in Preferences > Security." : "")
        case .send:
            let count = prompt.statements.count
            let what = count == 1 ? "This statement is" : "These \(count) statements are"
            return prompt.needsPassword
                ? "\(what) about to be sent to \(model.connection.title). Type the password of the connection to send."
                : "\(what) about to be sent to \(model.connection.title)."
        case .changeLevel:
            return "This lowers the protection of \(model.connection.title). Type the password of the connection to change it."
        }
    }
}

/// The words of the warning about a statement that changes everything, in each language.
enum SafeWords {
    static func title(_ language: QueryLanguage) -> String {
        switch language {
        case .sql: "No WHERE: every row is changed"
        case .mongo: "Empty filter: every document is changed"
        case .redis: "Every key is deleted"
        }
    }

    /// The line under the statements when the level asks anyway.
    static func warning(_ prompt: SafePrompt) -> String {
        let one = prompt.statements.count == 1
        let count = prompt.withoutWhere
        switch prompt.language {
        case .sql:
            return one ? "It has no WHERE: it changes or deletes every row of its table."
                : count == 1 ? "One of them is an UPDATE or DELETE without WHERE: it changes every row of its table."
                : "\(count) of them are an UPDATE or DELETE without WHERE: they change every row of their tables."
        case .mongo:
            return one ? "Its filter is empty: it changes or deletes every document of its collection."
                : count == 1 ? "One of them has an empty filter: it changes or deletes every document of its collection."
                : "\(count) of them have an empty filter: they change or delete every document of their collections."
        case .redis:
            return one ? "It deletes every key." : count == 1 ? "One of them deletes every key." : "\(count) of them delete every key."
        }
    }

    /// The question when the level would not ask but the statements change everything.
    static func question(_ prompt: SafePrompt, connection: String) -> String {
        let count = prompt.statements.count
        switch prompt.language {
        case .sql:
            return count == 1
                ? "This statement has no WHERE, so it changes or deletes every row of its table in \(connection). Send it anyway?"
                : "These \(count) statements have no WHERE, so each changes or deletes every row of its table in \(connection). Send them anyway?"
        case .mongo:
            return count == 1
                ? "This statement has an empty filter, so it changes or deletes every document of its collection in \(connection). Send it anyway?"
                : "These \(count) statements have an empty filter, so each changes or deletes every document of its collection in \(connection). Send them anyway?"
        case .redis:
            return count == 1
                ? "This command deletes every key of its database in \(connection). Send it anyway?"
                : "These \(count) commands delete every key of their databases in \(connection). Send them anyway?"
        }
    }
}
