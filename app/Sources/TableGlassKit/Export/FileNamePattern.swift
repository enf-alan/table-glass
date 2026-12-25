import SwiftUI

/// A file name made from parts such as {database} and {year}.
public struct FileNamePattern {
    /// What the parts stand for in one export.
    public struct Place: Equatable, Sendable {
        public var connection = ""
        public var database = ""
        public var schema = ""
        public var table = ""
        public var tag = ""
        public init(connection: String = "", database: String = "", schema: String = "", table: String = "", tag: String = "") {
            self.connection = connection
            self.database = database
            self.schema = schema
            self.table = table
            self.tag = tag
        }
    }

    public struct Part: Identifiable, Sendable {
        public let name: String
        public let title: String
        public var id: String { name }
        public var text: String { "{\(name)}" }
    }

    static let table = Part(name: "table", title: "Table name")
    static let place = [
        Part(name: "connection", title: "Connection name"), Part(name: "database", title: "Database name"),
        Part(name: "schema", title: "Schema name"), table, Part(name: "tag", title: "Tag"),
    ]
    static let time = [
        Part(name: "year", title: "Year"), Part(name: "month", title: "Month"), Part(name: "monthname", title: "Month as a word"),
        Part(name: "day", title: "Day"), Part(name: "hour", title: "Hour"), Part(name: "minute", title: "Minute"), Part(name: "second", title: "Second"),
        Part(name: "date", title: "Date"), Part(name: "time", title: "Time"),
    ]
    static let separators: [(title: String, text: String)] = [("Hyphen", "-"), ("Underscore", "_"), ("Slash", "/"), ("Space", " ")]

    /// The pattern with its parts filled in. A slash makes a folder where `folders` is set, and a hyphen elsewhere;
    /// one inside a value never does.
    public static func fill(_ pattern: String, _ place: Place, date: Date, folders: Bool = false, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        func time(_ format: String) -> String {
            formatter.dateFormat = format
            return formatter.string(from: date)
        }
        let values: [String: String] = [
            "connection": place.connection, "database": place.database, "schema": place.schema, "table": place.table, "tag": place.tag,
            "year": time("yyyy"), "month": time("MM"), "monthname": time("MMMM"), "day": time("dd"), "hour": time("HH"),
            "minute": time("mm"), "second": time("ss"), "date": time("yyyy-MM-dd"), "time": time("HHmmss"),
        ]
        func safe(_ text: String) -> String { text.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-") }
        // In one pass, so that a value that looks like a part is not filled in again.
        var out = ""
        var rest = Substring(folders ? pattern : safe(pattern))
        while let open = rest.firstIndex(of: "{") {
            out += rest[..<open]
            rest = rest[open...]
            guard let close = rest.firstIndex(of: "}"), let value = values[String(rest[rest.index(after: open)..<close])] else {
                out += "{"
                rest = rest.dropFirst()
                continue
            }
            out += safe(value)
            rest = rest[rest.index(after: close)...]
        }
        out += rest
        // Nothing in a name may hide the file or walk to another folder.
        return out.replacingOccurrences(of: ":", with: "-").split(separator: "/").map { step in
            let name = step.trimmingCharacters(in: .whitespaces)
            return name.hasPrefix(".") ? "_" + name.dropFirst() : name
        }.filter { !$0.isEmpty }.joined(separator: "/")
    }
}

/// The window "Customize file name" while it is open: a copy of the pattern until OK.
@MainActor
@Observable
public final class FileNameEditor: Identifiable {
    public nonisolated let id = UUID()
    public var pattern: String
    public let hasTable: Bool
    public let folders: Bool
    let place: FileNamePattern.Place
    let standard: String

    init(pattern: String, standard: String, place: FileNamePattern.Place, hasTable: Bool, folders: Bool) {
        self.pattern = pattern
        self.standard = standard
        self.place = place
        self.hasTable = hasTable
        self.folders = folders
    }

    public var preview: String { FileNamePattern.fill(pattern, place, date: Date(), folders: folders) }
    public var canAccept: Bool { !preview.isEmpty }
}

struct FileNameSheet: View {
    @Bindable var model: FileNameEditor
    /// `nil` when nothing changes.
    let done: (String?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Customize file name").font(.headline)
            VStack(alignment: .leading, spacing: 4) {
                Text("Patterns").font(.callout)
                HStack {
                    TextField("", text: $model.pattern, prompt: Text(model.standard))
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.body, design: .monospaced))
                        .accessibilityLabel("Pattern")
                        .uiID("fileName.pattern", text: model.pattern)
                    Button("Clear") { model.pattern = "" }.uiID("fileName.clear")
                }
                Text(model.preview.isEmpty ? "The name is empty" : model.preview)
                    .font(.callout)
                    .foregroundStyle(model.preview.isEmpty ? Color.red : .secondary)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .uiID("fileName.preview", text: model.preview)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Available patterns").font(.callout)
                // A part with nothing behind it here is not offered.
                parts(FileNamePattern.place.filter { ($0.name != "table" || model.hasTable) && ($0.name != "schema" || !model.place.schema.isEmpty) })
                parts(FileNamePattern.time)
                HStack(spacing: 6) {
                    ForEach(FileNamePattern.separators, id: \.title) { separator in
                        if separator.text != "/" || model.folders {
                            Button(separator.text == " " ? "Space" : "\(separator.title)  \(separator.text)") { model.pattern += separator.text }
                                .help(separator.text == "/" ? "Puts what comes before it in a folder" : "Add to the end of the name")
                                .uiID("fileName.add.\(separator.title)")
                        }
                    }
                }
                .controlSize(.small)
            }
            HStack {
                Button("Use Default") { model.pattern = model.standard }.uiID("fileName.default")
                Spacer()
                Button("Cancel") { done(nil) }.keyboardShortcut(.cancelAction).uiID("fileName.cancel")
                Button("OK") { done(model.pattern) }.keyboardShortcut(.defaultAction).disabled(!model.canAccept).uiID("fileName.ok")
            }
        }
        .padding(18)
        .frame(width: 480)
    }

    private func parts(_ all: [FileNamePattern.Part]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 128), spacing: 6, alignment: .leading)], alignment: .leading, spacing: 6) {
            ForEach(all) { part in
                Button { model.pattern += part.text } label: { Text(part.title).frame(maxWidth: .infinity) }
                    .controlSize(.small)
                    .help("Add \(part.text) to the end of the name")
                    .uiID("fileName.add.\(part.name)")
            }
        }
    }
}
