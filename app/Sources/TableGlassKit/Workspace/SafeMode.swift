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

    /// Whether this level asks before these statements.
    public static func asks(_ mode: SafeMode, for statements: [String]) -> Bool {
        switch mode {
        case .silent: false
        case .alert1, .safe1: true
        case .alert2, .safe2: !statements.allSatisfy(isReadOnly)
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
        let risky = settings?.warnsWithoutWhere == true ? statements.filter(SafeGate.lacksWhere) : []
        if SafeGate.asks(connection.safeMode, for: statements) {
            var prompt = SafePrompt(purpose: .send, statements: statements, needsPassword: isSafeLevel && storedPassword != nil)
            prompt.withoutWhere = risky.count
            return await ask(prompt)
        }
        guard !risky.isEmpty else { return true }
        // The level would not ask, but these change every row: show just them.
        var prompt = SafePrompt(purpose: .send, statements: risky, needsPassword: false)
        prompt.withoutWhere = risky.count
        prompt.onlyWarns = true
        return await ask(prompt)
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

    /// Send or Cancel in the window.
    public func answerSafePrompt(send: Bool) {
        guard let prompt = safePrompt else { return }
        if send, prompt.needsPassword, safePassword != storedPassword {
            safeProblem = safePassword.isEmpty ? "Type the password of this connection." : "That is not the password of this connection."
            return
        }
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
                let warning = prompt.statements.count == 1
                    ? "It has no WHERE: it changes or deletes every row of its table."
                    : prompt.withoutWhere == 1
                        ? "One of them is an UPDATE or DELETE without WHERE: it changes every row of its table."
                        : "\(prompt.withoutWhere) of them are an UPDATE or DELETE without WHERE: they change every row of their tables."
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
            }
            if let problem = model.safeProblem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
                    .uiID("safe.problem", text: problem)
            }
            HStack {
                Spacer()
                Button("Cancel") { model.answerSafePrompt(send: false) }
                    .keyboardShortcut(.cancelAction)
                    .uiID("safe.cancel")
                Button(prompt.purpose == .send ? "Send" : "Change") { model.answerSafePrompt(send: true) }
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
        case .send: prompt.onlyWarns ? "No WHERE: every row is changed" : "\(level) is on"
        case .changeLevel(let mode): "Change \(level) to \(mode.label)?"
        }
    }

    private var explanation: String {
        switch prompt.purpose {
        case .send where prompt.onlyWarns:
            return prompt.statements.count == 1
                ? "This statement has no WHERE, so it changes or deletes every row of its table in \(model.connection.title). Send it anyway?"
                : "These \(prompt.statements.count) statements have no WHERE, so each changes or deletes every row of its table in \(model.connection.title). Send them anyway?"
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
