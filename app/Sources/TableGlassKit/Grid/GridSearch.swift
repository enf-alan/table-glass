import Observation
import SwiftUI

/// "Search and Replace Within Table": looks in the rows that are loaded, not in the database.
@MainActor
@Observable
public final class GridSearch {
    public struct Match: Hashable, Sendable {
        public let row: Int
        public let column: Int
    }

    /// No more matches than this are listed.
    public static let limit = 1000

    public var isShown = false
    public var search = TextSearch() { didSet { if search != oldValue { find() } } }
    /// The column to look in; `nil` is any column.
    public var column: String? { didSet { if column != oldValue { find() } } }
    public var replacement = ""
    public private(set) var matches: [Match] = [] { didSet { matchedCells = Set(matches) } }
    /// The same, to ask for one cell while drawing.
    @ObservationIgnored private(set) var matchedCells: Set<Match> = []
    public private(set) var current = 0
    /// Raised to put the keyboard in the search field.
    public private(set) var focusRequest = 0
    @ObservationIgnored weak var grid: TableGridModel?

    init() {}

    public func open() {
        isShown = true
        focusRequest += 1
        find()
    }

    public func close() {
        isShown = false
        matches = []
        grid?.searchChanged()
    }

    /// Looks again, from the match that was current.
    func find() {
        guard isShown, let grid else { return }
        matches = []
        defer {
            current = min(current, max(matches.count - 1, 0))
            grid.searchChanged()
        }
        guard let matcher = search.matcher() else { return }
        let columns = grid.visibleColumns.filter { column == nil || $0.column.name == column }.map(\.index)
        for row in 0..<grid.displayRowCount {
            for index in columns {
                guard let value = grid.displayValue(row: row, column: index), value != .null, matcher.matches(value.copyText) else { continue }
                matches.append(Match(row: row, column: index))
                if matches.count == Self.limit { return }
            }
        }
    }

    public func step(by step: Int) {
        guard !matches.isEmpty else { return }
        current = (current + step + matches.count) % matches.count
        show()
    }

    /// Makes the current match the current cell.
    public func show() {
        guard let grid, matches.indices.contains(current) else { return }
        grid.showCell(row: matches[current].row, column: matches[current].column)
    }

    public var canReplace: Bool { grid?.isEditable == true && search.mode != .notContains }

    /// Return in the replacement field: the current match, then on to the next one.
    public func replaceCurrent() {
        guard canReplace, let grid, let matcher = search.matcher(), matches.indices.contains(current) else { return }
        let at = matches[current]
        replace(at, matcher, grid)
        // A cell that still matches after its change is not changed again: the next one comes.
        let before = matches.count
        find()
        if matches.count == before { step(by: 1) } else { show() }
    }

    /// ⌘↩: every match, undone in one step. Returns how many cells were changed.
    @discardableResult
    public func replaceAll() -> Int {
        guard canReplace, let grid, let matcher = search.matcher() else { return 0 }
        var changed = 0
        grid.batch {
            for match in matches where replace(match, matcher, grid) { changed += 1 }
        }
        let skipped = matches.count - changed
        find()
        if changed == 0 {
            grid.editProblem = "Nothing was replaced."
        } else if skipped > 0 {
            grid.editProblem = "Replaced in \(changed) cell\(changed == 1 ? "" : "s"). \(skipped) could not be changed or stayed the same."
        }
        return changed
    }

    @discardableResult
    private func replace(_ match: Match, _ matcher: TextSearch.Matcher, _ grid: TableGridModel) -> Bool {
        guard grid.canEdit(row: match.row, column: match.column), let value = grid.displayValue(row: match.row, column: match.column) else { return false }
        let new = matcher.replacing(in: value.copyText, with: replacement)
        guard new != value.copyText else { return false }
        grid.setText(new, row: match.row, column: match.column)
        return true
    }

    public var status: String {
        if let problem = search.problem { return problem }
        if search.text.isEmpty { return "" }
        if matches.isEmpty { return "No match" }
        return "\(current + 1) of \(matches.count)\(matches.count == Self.limit ? "+" : "")"
    }
}

/// The options shared by the search fields: case, whole word, regular expression, and how to match.
struct SearchOptionsMenu: View {
    @Binding var search: TextSearch
    let modes: [TextSearch.Mode]
    let id: String

    var body: some View {
        Menu {
            Toggle("Match Case", isOn: $search.matchesCase)
            Toggle("Match Whole Word", isOn: $search.wholeWord)
            Toggle("Regular Expression", isOn: $search.isRegex)
            if !modes.isEmpty {
                Divider()
                Picker("Matching", selection: $search.mode) {
                    ForEach(modes, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
        } label: {
            Image(systemName: "magnifyingglass")
        }
        .menuIndicator(.hidden)
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Search options")
        .accessibilityLabel("Search options")
        .uiID(id, text: [search.mode.rawValue, search.matchesCase ? "case" : "", search.wholeWord ? "word" : "", search.isRegex ? "regex" : ""].filter { !$0.isEmpty }.joined(separator: " "))
    }
}

/// The bar over the grid: the search on the first line, the replacement on the second.
struct GridSearchBar: View {
    @Bindable var model: GridSearch
    let columns: [String]
    let style: AppStyle
    @FocusState private var searching: Bool

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                SearchOptionsMenu(search: $model.search, modes: [.contains, .notContains, .prefix, .suffix, .loose], id: "search.options")
                TextField("", text: $model.search.text, prompt: Text("Search in the loaded rows"))
                    .textFieldStyle(.roundedBorder)
                    .focused($searching)
                    .onSubmit { model.step(by: 1) }
                    .uiID("search.text")
                Text("in").foregroundStyle(style.secondary)
                Picker("Column", selection: $model.column) {
                    Text("Any column").tag(String?.none)
                    Divider()
                    ForEach(columns, id: \.self) { Text($0).tag(String?.some($0)) }
                }
                .labelsHidden()
                .frame(width: 150)
                .uiID("search.column")
                Text(model.status)
                    .font(.caption)
                    .foregroundStyle(model.search.problem == nil ? AnyShapeStyle(style[.searchCount]) : AnyShapeStyle(style[.failure]))
                    .monospacedDigit()
                    .lineLimit(1)
                    .frame(minWidth: 70, alignment: .leading)
                    .uiID("search.status", text: model.status)
                Button { model.step(by: -1) } label: { Image(systemName: "chevron.up") }
                    .disabled(model.matches.isEmpty)
                    .help("Previous match")
                    .accessibilityLabel("Previous match")
                    .uiID("search.previous")
                Button { model.step(by: 1) } label: { Image(systemName: "chevron.down") }
                    .disabled(model.matches.isEmpty)
                    .help("Next match (↵)")
                    .accessibilityLabel("Next match")
                    .uiID("search.next")
                Button("Done") { model.close() }
                    .uiID("search.done")
            }
            if model.grid?.isEditable == true {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.triangle.2.circlepath").foregroundStyle(style.secondary)
                    TextField("", text: $model.replacement, prompt: Text(model.search.isRegex ? "Replace with ($1 is the first group)" : "Replace with"))
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { model.replaceCurrent() }
                        .uiID("search.replacement")
                    Button("Replace") { model.replaceCurrent() }
                        .disabled(model.matches.isEmpty || !model.canReplace)
                        .help("Replace the current match (↵)")
                        .uiID("search.replace")
                    Button("All") { model.replaceAll() }
                        .disabled(model.matches.isEmpty || !model.canReplace)
                        .keyboardShortcut(.return, modifiers: .command)
                        .help("Replace all matches (⌘↵)")
                        .uiID("search.replaceAll")
                }
            }
        }
        .controlSize(.small)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .onExitCommand { model.close() }
        .onChange(of: model.focusRequest, initial: true) { searching = true }
        .uiID("search.bar")
    }
}
