import Foundation

/// A table whose definition goes with a question.
struct ChatContext: Codable, Equatable, Sendable, Identifiable {
    var name: String
    var schema: String?
    var definition: String
    var id: String { (schema.map { $0 + "." } ?? "") + name }
}

/// Something the model asked the app to do.
struct ChatCall: Codable, Equatable, Sendable, Identifiable {
    enum State: String, Codable, Sendable { case waiting, running, done, failed, declined }
    /// The id the provider gave it.
    var id: String
    var name: String
    /// The arguments, as JSON.
    var input: String
    var output = ""
    var state = State.running
    /// It was done by a program that works by itself; the app only shows it.
    var isOutside = false

    var query: String { word("query") }
    var table: String { word("table") }
    private func word(_ name: String) -> String { (try? JSONValue(strict: Data(input.utf8)))?[name]?.stringValue ?? "" }
}

struct ChatMessage: Codable, Equatable, Sendable, Identifiable {
    enum Role: String, Codable, Sendable { case user, assistant }
    var id = UUID()
    var role: Role
    var text = ""
    var time = Date()
    var context: [ChatContext] = []
    var calls: [ChatCall] = []
    /// What the provider wants to get back as it was: its own form of this answer.
    var raw: String?
    /// Which provider and model `raw` is from.
    var source = ""
    var model = ""
    var problem: String?

    init(_ role: Role, _ text: String = "") {
        self.role = role
        self.text = text
    }

    /// The question with the tables that go with it.
    var fullText: String {
        context.isEmpty ? text : context.map { "Definition of \($0.id):\n\($0.definition)" }.joined(separator: "\n\n") + "\n\n" + text
    }
}

struct Chat: Codable, Equatable, Sendable, Identifiable {
    var id = UUID()
    /// The connection or the board it belongs to.
    var owner: UUID
    var title = ""
    var created = Date()
    var updated = Date()
    var messages: [ChatMessage] = []

    var name: String { title.isEmpty ? "New chat" : title }

    mutating func nameItself() {
        guard title.isEmpty, let first = messages.first(where: { $0.role == .user })?.text else { return }
        let line = SQLScanner.oneLine(first)
        title = line.count > 60 ? line.prefix(60) + "…" : line
    }
}

/// The chats of this Mac: a file for each.
struct ChatStore: Sendable {
    let folder: URL

    func chats(of owner: UUID) -> [Chat] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder.appendingPathComponent(owner.uuidString), includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }.compactMap { try? JSONDecoder().decode(Chat.self, from: Data(contentsOf: $0)) }.sorted { $0.updated > $1.updated }
    }

    private func file(_ chat: Chat) -> URL { folder.appendingPathComponent(chat.owner.uuidString).appendingPathComponent(chat.id.uuidString + ".json") }

    func save(_ chat: Chat) throws { try PrivateFile.write(try JSONEncoder().encode(chat), to: file(chat)) }
    func delete(_ chat: Chat) throws {
        let file = file(chat)
        if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
    }
}

/// A part of an answer, as it is shown.
enum ChatBlock: Equatable {
    case text(String), heading(String), bullet(String, mark: String, level: Int), code(String, language: String), table([[String]])

    /// Takes Markdown apart. A code block that is still being written shows too.
    static func blocks(_ text: String) -> [ChatBlock] {
        var blocks: [ChatBlock] = [], paragraph: [String] = [], code: (lines: [String], language: String, fence: String)?, rows: [[String]] = []
        func endParagraph() {
            if !paragraph.isEmpty { blocks.append(.text(paragraph.joined(separator: "\n"))) }
            paragraph = []
        }
        func endTable() {
            if rows.count > 1 { blocks.append(.table(rows)) } else if let only = rows.first { blocks.append(.text(only.joined(separator: " | "))) }
            rows = []
        }
        for line in text.components(separatedBy: "\n") {
            let bare = line.trimmingCharacters(in: .whitespaces)
            if let open = code {
                if bare.hasPrefix(open.fence), bare.allSatisfy({ $0 == open.fence.first }) {
                    blocks.append(.code(open.lines.joined(separator: "\n"), language: open.language))
                    code = nil
                } else {
                    code?.lines.append(line)
                }
                continue
            }
            if bare.hasPrefix("|"), bare.count > 1 {
                endParagraph()
                let cells = bare.dropFirst().split(separator: "|", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
                let row = cells.last == "" ? Array(cells.dropLast()) : cells
                if !row.allSatisfy({ !$0.isEmpty && $0.allSatisfy { "-: ".contains($0) } }) { rows.append(row) }
                continue
            }
            endTable()
            if bare.hasPrefix("```") || bare.hasPrefix("~~~") {
                endParagraph()
                let fence = String(bare.prefix { $0 == bare.first })
                code = ([], bare.dropFirst(fence.count).trimmingCharacters(in: .whitespaces).lowercased(), fence)
            } else if bare.isEmpty {
                endParagraph()
            } else if bare.hasPrefix("#"), let space = bare.firstIndex(of: " "), bare[..<space].allSatisfy({ $0 == "#" }) {
                endParagraph()
                blocks.append(.heading(String(bare[bare.index(after: space)...])))
            } else if let mark = bullet(bare) {
                endParagraph()
                blocks.append(.bullet(String(bare.dropFirst(mark.count + 1)), mark: mark.last?.isNumber == false && mark.count == 1 ? "•" : mark, level: line.prefix { $0 == " " }.count / 2))
            } else {
                paragraph.append(bare)
            }
        }
        endParagraph()
        endTable()
        if let code { blocks.append(.code(code.lines.joined(separator: "\n"), language: code.language)) }
        return blocks
    }

    private static func bullet(_ line: String) -> String? {
        guard let space = line.firstIndex(of: " ") else { return nil }
        let mark = String(line[..<space])
        if ["-", "*", "+"].contains(mark) { return mark }
        return mark.count < 5 && (mark.hasSuffix(".") || mark.hasSuffix(")")) && mark.dropLast().allSatisfy(\.isNumber) && mark.count > 1 ? mark : nil
    }

    /// Bold, italic and code in a line. Links are shown as text: a click must not take data out of the app.
    static func styled(_ text: String) -> AttributedString {
        guard var styled = try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) else { return AttributedString(text) }
        for run in styled.runs where run.link != nil || run.imageURL != nil {
            styled[run.range].link = nil
            styled[run.range].imageURL = nil
        }
        return styled
    }
}
