import AppKit
import SwiftUI

/// The Json view or the Tree view of a table tab, with its search bar.
struct DocumentsView: View {
    @Bindable var model: DocumentViewModel
    let style: AppStyle

    var body: some View {
        VStack(spacing: 0) {
            DocumentSearchBar(model: model, style: style)
            ThemeSeparator(style: style)
            if model.shown == .tree {
                TreeRows(model: model, style: style)
            } else {
                DocumentBoxes(model: model, style: style)
            }
        }
        .background(DocumentKeyboard(model: model))
        // The rows are other ones after a page turn or a commit, and the matches with them.
        .onChange(of: model.grid.editRevision) { model.search() }
        .onChange(of: model.grid.revision) { model.search() }
    }
}

private struct DocumentSearchBar: View {
    @Bindable var model: DocumentViewModel
    let style: AppStyle
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            if model.shown == .tree {
                Button(model.allOpen ? "Collapse All" : "Expand All") { model.setAllOpen(!model.allOpen) }
                    .fixedSize()
                    .uiID("document.expandAll", text: model.allOpen ? "Collapse All" : "Expand All")
            }
            SearchOptionsMenu(search: $model.find, modes: [.contains, .loose, .prefix, .suffix], id: "document.searchOptions")
            TextField("", text: $model.find.text, prompt: Text("Search for key or value..."))
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onKeyPress(keys: [.return]) { press in
                    model.step(by: press.modifiers.contains(.shift) ? -1 : 1)
                    return .handled
                }
                .onExitCommand {
                    model.find.text = ""
                    focused = false
                }
                .uiID("document.search", text: status)
            if !model.find.text.isEmpty {
                Text(status)
                    .font(.callout)
                    .monospacedDigit()
                    .foregroundStyle(model.find.problem == nil ? style.secondary : .red)
                    .fixedSize()
                Button { model.step(by: -1) } label: { Image(systemName: "chevron.up") }
                    .disabled(model.matches.isEmpty)
                    .help("Previous match (⇧↩)")
                    .accessibilityLabel("Previous match")
                    .uiID("document.previous")
                Button { model.step(by: 1) } label: { Image(systemName: "chevron.down") }
                    .disabled(model.matches.isEmpty)
                    .help("Next match (↩)")
                    .accessibilityLabel("Next match")
                    .uiID("document.next")
            }
        }
        .controlSize(.small)
        .padding(.horizontal, 10)
        .frame(height: 32)
        .onChange(of: model.focusRequest) { focused = true }
    }

    private var status: String {
        if model.find.text.isEmpty { return "" }
        if let problem = model.find.problem { return problem }
        if model.matches.isEmpty { return "No match" }
        let all = model.matches.count
        return "\(model.current + 1) of \(all >= DocumentViewModel.mostMatches ? "\(all)+" : "\(all)")"
    }
}

// MARK: Json view

private struct DocumentBoxes: View {
    @Bindable var model: DocumentViewModel
    let style: AppStyle

    var body: some View {
        // Read, so that the boxes follow the pending changes.
        let _ = model.grid.editRevision
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(0..<model.grid.displayRowCount, id: \.self) { row in
                        JSONBox(model: model, row: row, style: style).id(row)
                    }
                }
                .padding(10)
            }
            .onChange(of: model.scrollRequest?.count) {
                guard let wanted = model.scrollRequest else { return }
                scroll.scrollTo(wanted.row, anchor: UnitPoint(x: 0, y: wanted.part))
            }
        }
    }
}

private struct JSONBox: View {
    let model: DocumentViewModel
    let row: Int
    let style: AppStyle
    /// Longer texts are shown in part: the text view would be slow, and the scroll bar of no use.
    private static let longest = 200_000

    var body: some View {
        let grid = model.grid
        let text = model.text(row: row)
        let problem = model.problem(row: row)
        let state = grid.rowState(row)
        let isPicked = grid.selectedRows.contains(row)
        let isLong = text.utf16.count > Self.longest
        let match = model.currentMatch.flatMap { $0.place.row == row ? $0.range : nil }
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 0) {
                Text("\(grid.offset + row + 1)")
                    .font(.callout.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(problem == nil ? (isPicked ? style.foreground.color : style.secondary) : .red)
                    .frame(minWidth: 34, maxHeight: .infinity, alignment: .top)
                    .padding(.vertical, 8)
                    .padding(.horizontal, 4)
                    .background(isPicked ? style[.selection] : style.foreground.color.opacity(0.05))
                    .contentShape(Rectangle())
                    .onTapGesture { pick() }
                    .contextMenu { RowMenu(model: model, row: row) }
                    .help(problem ?? "Click to select the row")
                    .accessibilityLabel("Row \(grid.offset + row + 1)")
                    .uiID("json.number.\(row)", text: problem ?? (state == .deleted ? "deleted" : state == .inserted ? "new" : isPicked ? "selected" : ""))
                SQLTextView(
                    text: Binding(get: { isLong ? String(text.prefix(Self.longest)) : text }, set: { model.type($0, row: row) }),
                    selection: Binding(get: { match ?? NSRange() }, set: { _ in }),
                    style: style, backslashEscapes: true, sql: false,
                    revision: match == nil ? 0 : model.current + 1,
                    fontSize: EditorSettings.shared.fontSize, fonts: .chosen,
                    completion: CompletionOptions(tables: false, functions: false, keywords: false),
                    identifier: "json.text.\(row)",
                    readOnly: !grid.isEditable || state == .deleted || isLong, showsGutter: true,
                    onHeight: { model.heights[row] = $0 },
                    onFocus: { if grid.selectedRows != [row] { grid.selectedRows = [row] } },
                    focusRequest: model.caretRequest.map { $0.row == row ? $0.count : 0 } ?? 0
                )
                .frame(height: model.heights[row] ?? guess(text))
                .opacity(state == .deleted ? 0.5 : 1)
            }
            if isLong {
                Text("The text is cut at \(Self.longest.formatted()) characters. Use the Data view to change this row.")
                    .font(.callout).foregroundStyle(style.secondary).padding(8)
            }
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
                    .padding(8)
                    .uiID("json.problem.\(row)", text: problem)
            }
        }
        .background(background(state))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(problem != nil ? Color.red : isPicked ? style.accent.color : style.foreground.color.opacity(0.14)))
    }

    /// Until the text view has measured itself.
    private func guess(_ text: String) -> CGFloat {
        let lines = text.utf8.reduce(1) { $1 == 10 ? $0 + 1 : $0 }
        return CGFloat(lines) * (EditorSettings.shared.fontSize * 1.25) + 16
    }

    private func background(_ state: TableGridModel.RowState) -> Color {
        switch state {
        case .deleted: style[.deletedRow]
        case .inserted: style[.insertedRow]
        case .normal: model.grid.changedCells[row] == nil ? style.foreground.color.opacity(0.03) : style[.modifiedCell].opacity(0.45)
        }
    }

    private func pick() {
        let modifiers = NSEvent.modifierFlags
        model.pick(row, toggling: modifiers.contains(.command), extending: modifiers.contains(.shift))
        DocumentKeyboard.take(model)
    }
}

/// The menu of a document's number, in both views.
private struct RowMenu: View {
    let model: DocumentViewModel
    let row: Int

    var body: some View {
        let grid = model.grid
        let editable = grid.isEditable
        Button("Copy") {
            keepPicked()
            model.copySelected()
        }
        Divider()
        Button("Add Row") { model.addRow() }.disabled(!editable)
        Button("Duplicate") {
            keepPicked()
            grid.duplicateSelectedRows()
        }
        .disabled(!editable)
        Button("Delete") {
            keepPicked()
            model.deleteSelectedRows()
        }
        .disabled(!editable)
        Divider()
        Button("Show in Data") {
            grid.selectedRows = [row]
            model.show(.data)
        }
    }

    /// The menu is for the picked rows when it was opened on one of them.
    private func keepPicked() {
        if !model.grid.selectedRows.contains(row) { model.grid.selectedRows = [row] }
    }
}

// MARK: Tree view

private struct TreeRows: View {
    @Bindable var model: DocumentViewModel
    let style: AppStyle

    var body: some View {
        let _ = model.grid.editRevision
        let lines = model.lines
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(lines.enumerated()), id: \.element.id) { index, line in
                        TreeLine(model: model, line: line, index: index, style: style).id(line.id)
                    }
                }
                .padding(.vertical, 6)
            }
            .onChange(of: model.selection) {
                if let place = model.selection { scroll.scrollTo(place) }
            }
        }
    }
}

private struct TreeLine: View {
    let model: DocumentViewModel
    let line: DocumentViewModel.Line
    let index: Int
    let style: AppStyle

    var body: some View {
        let place = line.place
        let leaf = line.value.leafText
        let isRow = place.path.isEmpty
        let isPicked = model.selection == place || (isRow && model.selection == nil && model.grid.selectedRows.contains(place.row))
        let state = model.grid.rowState(place.row)
        HStack(spacing: 6) {
            Color.clear.frame(width: CGFloat(line.depth) * 18, height: 1)
            if leaf == nil {
                Button { model.toggle(place) } label: {
                    Image(systemName: model.isOpen(place) ? "chevron.down" : "chevron.right")
                        .font(.caption2.weight(.bold))
                        .frame(width: 14, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(model.isOpen(place) ? "Close" : "Open")
                .accessibilityLabel(model.isOpen(place) ? "Close" : "Open")
                .uiID("tree.toggle.\(index)", text: model.isOpen(place) ? "open" : "closed")
            } else {
                Color.clear.frame(width: 14, height: 1)
            }
            Text(line.name)
                .fontWeight(isRow ? .semibold : .regular)
                .foregroundStyle(isRow ? style.foreground.color : style[.jsonKey])
                .lineLimit(1)
                .fixedSize()
                .uiID("tree.name.\(index)", text: line.name)
            if let leaf {
                Text(line.value == .string("") ? "EMPTY" : String(leaf.prefix(500)).replacingOccurrences(of: "\n", with: " "))
                    .foregroundStyle(colour(leaf))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .uiID("tree.value.\(index)", text: leaf)
            } else {
                let text = summary
                Text(text)
                    .foregroundStyle(style.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .uiID("tree.value.\(index)", text: text)
            }
            Spacer(minLength: 8)
            Text(isRow ? "" : DocumentViewModel.kindName(line.value))
                .font(.caption)
                .foregroundStyle(style.secondary)
        }
        .font(.system(size: 12, design: .monospaced))
        .strikethrough(state == .deleted)
        .padding(.horizontal, 10)
        .frame(height: 24)
        .background(isPicked ? style[.selection] : state == .deleted ? style[.deletedRow] : state == .inserted ? style[.insertedRow] : isChanged ? style[.modifiedCell].opacity(0.45) : .clear)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { if leaf == nil { model.toggle(place) } else { model.editSelection() } }
        .simultaneousGesture(TapGesture().onEnded {
            model.selection = place
            DocumentKeyboard.take(model)
        })
        .contextMenu {
            if isRow {
                RowMenu(model: model, row: place.row)
            } else {
                Button("Copy Value") { model.copy(line.value) }
                Button("Copy Name") { model.copy(.string(line.name)) }
                Divider()
                Button("Add") { model.add(at: place) }.disabled(!model.canAdd(at: place))
                Button("Delete") { model.remove(place) }.disabled(!model.grid.isEditable || model.isFixed(place))
            }
        }
    }

    private var isChanged: Bool {
        guard case .key(let name) = line.place.path.first, let column = model.grid.columns.firstIndex(where: { $0.name == name }) else { return false }
        return model.grid.isChanged(row: line.place.row, column: column)
    }

    /// For a document what tells it apart, for the values in it how many they are.
    private var summary: String {
        if line.place.path.isEmpty, let first = line.value.fields?.first {
            let more = (line.value.fields?.count ?? 1) - 1
            return "\(first.name): \(first.value.leafText ?? "...")" + (more > 0 ? " and \(more) more" : "")
        }
        if let fields = line.value.fields { return "{ \(fields.count) }" }
        return "[ \(line.value.items?.count ?? 0) ]"
    }

    private func colour(_ leaf: String) -> Color {
        switch line.value {
        case .null: style.secondary
        case .string(let text): text.isEmpty ? style.secondary : style[.singleQuoted]
        case .number, .bool: style[.number]
        default: style.foreground.color
        }
    }
}

// MARK: The value in the right sidebar

/// The selected value of the Tree view, in the right sidebar.
struct TreeValueSidebar: View {
    @Bindable var model: DocumentViewModel
    let style: AppStyle

    var body: some View {
        if let place = model.selection, !place.path.isEmpty, let value = model.value(at: place) {
            TreeValueForm(model: model, place: place, value: value, style: style)
                // Another value starts with its own texts.
                .id(place)
        } else {
            Placeholder(symbol: "list.bullet.indent", title: "No value selected", text: "Select a value in the tree to change it here.", style: style)
        }
    }
}

private struct TreeValueForm: View {
    @Bindable var model: DocumentViewModel
    let place: DocumentViewModel.Place
    let value: JSONValue
    let style: AppStyle
    @FocusState private var editing: Bool

    var body: some View {
        let editable = model.grid.isEditable && model.grid.rowState(place.row) != .deleted
        let isID = model.isFixed(place) && model.grid.documentSource?.fieldsAreOpen == true
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                caption(isName ? "Name" : "Place")
                TextField("", text: Binding(get: { model.typedName ?? model.name(of: place) }, set: { model.typeName($0, at: place) }))
                    .textFieldStyle(.roundedBorder)
                    .disabled(!editable || !isName || model.isFixed(place))
                    .onSubmit {
                        model.takeName()
                        if model.valueProblem == nil { DocumentKeyboard.take(model) }
                    }
                    .uiID("value.name", text: model.typedName ?? model.name(of: place))
            }
            VStack(alignment: .leading, spacing: 3) {
                caption("Type")
                Menu {
                    ForEach(model.kinds, id: \.self) { kind in
                        Button(kind.rawValue) { model.setKind(kind, at: place) }
                    }
                } label: {
                    Text(DocumentViewModel.kindName(value)).frame(maxWidth: .infinity, alignment: .leading)
                }
                .disabled(!editable || isID)
                .uiID("value.type", text: DocumentViewModel.kindName(value))
            }
            VStack(alignment: .leading, spacing: 3) {
                caption("Value")
                if let leaf = value.leafText {
                    TextField("", text: Binding(
                        get: { model.typedValue ?? (value == .null ? "" : leaf) },
                        set: { model.typeValue($0, at: place) }
                    ), prompt: Text(value == .null ? "NULL" : "EMPTY"), axis: .vertical)
                        .textFieldStyle(.plain)
                        .lineLimit(1...16)
                        .padding(6)
                        .background(style.foreground.color.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                        .focused($editing)
                        .disabled(!editable || isID)
                        .uiID("value.text", text: model.typedValue ?? leaf)
                } else {
                    Text(value.fields.map { "An object with \($0.count) \($0.count == 1 ? "field" : "fields")" } ?? "A list with \(value.items?.count ?? 0) \(value.items?.count == 1 ? "item" : "items")")
                        .foregroundStyle(style.secondary)
                        .uiID("value.text", text: "")
                }
            }
            if let problem = model.valueProblem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .uiID("value.problem", text: problem)
            }
            HStack {
                Button(value.items == nil ? "Add field" : "Add item") { model.add(at: place) }
                    .disabled(!model.canAdd(at: place))
                    .uiID("value.add")
                Spacer()
                Button { model.remove(place) } label: { Image(systemName: "trash") }
                    .disabled(!editable || model.isFixed(place))
                    .help("Delete")
                    .accessibilityLabel("Delete")
                    .uiID("value.delete")
            }
            .controlSize(.small)
            Spacer(minLength: 0)
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .onChange(of: model.valueFocusRequest, initial: true) { if model.wantsValueFocus { editing = true; model.wantsValueFocus = false } }
        .uiID("value")
    }

    private var isName: Bool { if case .key = place.path.last { true } else { false } }

    private func caption(_ text: String) -> some View {
        Text(text).font(.caption.weight(.semibold)).foregroundStyle(style.secondary)
    }
}

// MARK: Keyboard

/// Has the keyboard while no text of the views has it: Delete, ⌘C, ⌘A, undo and the arrow keys.
struct DocumentKeyboard: NSViewRepresentable {
    let model: DocumentViewModel

    final class KeyView: NSView, NSUserInterfaceValidations {
        weak var model: DocumentViewModel?

        override var acceptsFirstResponder: Bool { window != nil }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            // The keyboard must not stay with a view that is no longer shown.
            if newWindow == nil, let window, window.firstResponder === self { window.makeFirstResponder(nil) }
            super.viewWillMove(toWindow: newWindow)
        }

        override func keyDown(with event: NSEvent) {
            let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
            guard let model, modifiers.isEmpty else { return super.keyDown(with: event) }
            let isTree = model.shown == .tree
            switch event.keyCode {
            case 51, 117: model.deleteSelection()
            case 126: isTree ? model.move(.up) : model.moveRow(by: -1)
            case 125: isTree ? model.move(.down) : model.moveRow(by: 1)
            case 123 where isTree: model.move(.left)
            case 124 where isTree: model.move(.right)
            case 36 where isTree: model.editSelection()
            case 49: NSApp.sendAction(#selector(AppCommands.toggleRightSidebar(_:)), to: nil, from: self)
            default: super.keyDown(with: event)
            }
        }

        @objc func copy(_ sender: Any?) { model?.copySelected() }
        @objc func undo(_ sender: Any?) { model?.grid.undo() }
        @objc func redo(_ sender: Any?) { model?.grid.redo() }
        override func selectAll(_ sender: Any?) {
            guard let grid = model?.grid else { return }
            model?.selection = nil
            grid.selectedRows = IndexSet(integersIn: 0..<grid.displayRowCount)
        }

        func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
            guard let grid = model?.grid else { return false }
            switch item.action {
            case #selector(undo(_:)): return grid.canUndo
            case #selector(redo(_:)): return grid.canRedo
            case #selector(copy(_:)): return !grid.selectedRows.isEmpty
            default: return true
            }
        }
    }

    func makeNSView(context: Context) -> KeyView {
        let view = KeyView()
        view.model = model
        model.keyboard = view
        return view
    }

    func updateNSView(_ view: KeyView, context: Context) {
        view.model = model
        model.keyboard = view
    }

    static func take(_ model: DocumentViewModel) {
        guard let view = model.keyboard else { return }
        view.window?.makeFirstResponder(view)
    }
}
