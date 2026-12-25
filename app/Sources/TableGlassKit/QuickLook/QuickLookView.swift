import AppKit
import PDFKit
import SwiftUI

/// The Quick Look Editor: in a popover under the cell, or in a window of its own.
struct QuickLookView: View {
    @Bindable var model: QuickLookModel
    let inWindow: Bool
    let openInWindow: () -> Void
    let close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if let problem = model.problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .uiID("quick.problem", text: problem)
            }
            Divider()
            footer
        }
        .frame(minWidth: 460, idealWidth: 500, minHeight: 300, idealHeight: 360)
        .onExitCommand(perform: close)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text(model.column)
                .font(.headline)
                .lineLimit(1)
                .uiID("quick.title", text: model.column)
            Text(model.typeName)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text("Row \(model.rowNumber)")
                .font(.callout)
                .foregroundStyle(.secondary)
            if let placeholder = model.placeholder {
                Text(placeholder)
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.quaternary, in: Capsule())
                    .help("The cell holds \(placeholder). Type to give it a value.")
                    .uiID("quick.placeholder", text: placeholder)
            }
            Spacer(minLength: 12)
            if model.tabs.count > 1 {
                HStack(spacing: 2) {
                    ForEach(model.tabs, id: \.self) { tab in
                        Button(tab.rawValue) { model.show(tab) }
                            .buttonStyle(.plain)
                            .font(.callout.weight(model.tab == tab ? .semibold : .regular))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 3)
                            .background(model.tab == tab ? AnyShapeStyle(Color.accentColor.opacity(0.25)) : AnyShapeStyle(.clear), in: RoundedRectangle(cornerRadius: 6))
                            .contentShape(Rectangle())
                            .uiID("quick.tab.\(tab.rawValue)", text: model.tab == tab ? "on" : "off")
                    }
                }
                .padding(2)
                .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
            }
            if !inWindow {
                Button("Open in Window", action: openInWindow)
                    .controlSize(.small)
                    .help("Move the editor into its own window")
                    .uiID("quick.window")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    @ViewBuilder private var content: some View {
        switch model.tab {
        case .text, .raw:
            QuickLookTextView(
                text: model.text, isEditable: model.isEditable,
                changed: { model.setText($0) },
                caret: { line, column in model.caret = (line, column) },
                escape: close
            )
            .uiID("quick.text", text: model.text)
        case .tree:
            tree
        case .table:
            table
        case .map:
            if let geometry = model.geometry { GeometryMap(geometry: geometry, showsPins: model.showsPins) }
        case .image:
            if let image = model.image {
                VStack(spacing: 6) {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    Text("\(Int(image.size.width)) × \(Int(image.size.height))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .uiID("quick.image", text: "\(Int(image.size.width)) × \(Int(image.size.height))")
                }
                .padding(10)
            }
        case .pdf:
            if let data = model.data {
                QuickLookPDFView(data: data)
                    .uiID("quick.pdf")
            }
        case .bytes:
            QuickLookTextView(text: model.bytesText, isEditable: false, changed: { _ in }, caret: { _, _ in }, escape: close)
                .uiID("quick.bytes", text: model.bytesText)
        }
    }

    @ViewBuilder private var table: some View {
        if let table = model.jsonTable, !table.columns.isEmpty {
            ScrollView([.horizontal, .vertical]) {
                Grid(alignment: .topLeading, horizontalSpacing: 14, verticalSpacing: 4) {
                    GridRow {
                        ForEach(Array(table.columns.enumerated()), id: \.offset) { _, name in Text(name).fontWeight(.semibold) }
                    }
                    Divider()
                    ForEach(Array(table.rows.enumerated()), id: \.offset) { _, row in
                        GridRow {
                            ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                                Text(cell ?? "").lineLimit(3).frame(maxWidth: 260, alignment: .leading).textSelection(.enabled)
                            }
                        }
                    }
                }
                .font(.system(size: 12))
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .defaultScrollAnchor(.topLeading)
            .uiID("quick.table", text: "\(table.columns.joined(separator: ",")) \(table.rows.count)")
        } else {
            Text(model.text.isEmpty ? "The cell holds no JSON." : model.jsonTable == nil ? "The text is no valid JSON. Correct it in Raw, then come back." : "The JSON is empty.")
                .foregroundStyle(.secondary)
                .padding(24)
                .uiID("quick.table", text: "none")
        }
    }

    @ViewBuilder private var tree: some View {
        // Read, so that the tree is drawn again after each change.
        let _ = model.treeRevision
        if let problem = model.treeProblem {
            VStack(spacing: 8) {
                Image(systemName: "curlybraces")
                    .font(.title)
                    .foregroundStyle(.secondary)
                Text(problem)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .uiID("quick.tree.problem", text: problem)
                Text("Correct the text in Raw, then come back.")
                    .font(.callout)
                    .foregroundStyle(.tertiary)
            }
            .padding(24)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(model.lines.enumerated()), id: \.element.id) { place, line in
                        treeLine(line, place: place)
                    }
                }
                .padding(.vertical, 4)
            }
        }
    }

    private func treeLine(_ line: QuickLookModel.Line, place: Int) -> some View {
        let node = line.node
        return HStack(spacing: 6) {
            Color.clear.frame(width: CGFloat(line.depth) * 16, height: 1)
            if node.isContainer {
                Button { model.toggle(node) } label: {
                    Image(systemName: node.isOpen ? "chevron.down" : "chevron.right")
                        .font(.caption2.weight(.bold))
                        .frame(width: 14, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(node.isOpen ? "Fold" : "Unfold")
                .uiID("quick.tree.fold.\(place)")
            } else {
                Color.clear.frame(width: 14, height: 1)
            }
            if let key = node.key {
                CommitField(text: key, isEditable: model.isEditable, bold: true, focused: { model.selectedNode = node.id }) { model.setKey($0, of: node) }
                    .frame(width: 130, height: 20)
                    .uiID("quick.tree.key.\(place)", text: key)
            } else {
                Text(line.place.map { "[\($0)]" } ?? "top")
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .frame(width: 130, alignment: .leading)
                    .uiID("quick.tree.key.\(place)", text: line.place.map { "[\($0)]" } ?? "top")
            }
            switch node.kind {
            case .object, .array:
                let count = node.children.count
                Text(node.kind == .object ? "{ \(count) key\(count == 1 ? "" : "s") }" : "[ \(count) item\(count == 1 ? "" : "s") ]")
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .uiID("quick.tree.value.\(place)", text: node.kind.rawValue)
            case .null:
                Text("null")
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .uiID("quick.tree.value.\(place)", text: "null")
            case .string, .number, .bool:
                CommitField(text: node.text, isEditable: model.isEditable, bold: false, focused: { model.selectedNode = node.id }) { model.setValue($0, of: node) }
                    .frame(maxWidth: .infinity)
                    .frame(height: 20)
                    .uiID("quick.tree.value.\(place)", text: node.text)
            }
            Menu {
                if !node.isContainer {
                    ForEach([JSONNode.Kind.string, .bool, .number, .null], id: \.self) { kind in
                        Button(Self.title(kind)) { model.setKind(kind, of: node) }
                    }
                    Divider()
                }
                Button("REMOVE") { model.remove(node) }
            } label: {
                Text(Self.title(node.kind))
                    .font(.caption)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .disabled(!model.isEditable)
            .help("The type of the value")
            .uiID("quick.tree.type.\(place)", text: Self.title(node.kind))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 1)
        .background(model.selectedNode == node.id ? Color.accentColor.opacity(0.18) : .clear)
        .contentShape(Rectangle())
        .onTapGesture { model.selectedNode = node.id }
    }

    private static func title(_ kind: JSONNode.Kind) -> String {
        switch kind {
        case .string: "String"
        case .bool: "Boolean"
        case .number: "Number"
        case .null: "Null"
        case .object: "Object"
        case .array: "Array"
        }
    }

    private var status: String {
        switch model.tab {
        case .text, .raw: "Ln \(model.caret.line), Col \(model.caret.column) · \(model.size)"
        default: model.size
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Text(status)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .uiID("quick.status", text: status)
            if let reason = model.lockReason {
                Label(reason, systemImage: "lock.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .help(reason)
                    .uiID("quick.lock", text: reason)
            }
            Spacer(minLength: 8)
            if model.tab == .map {
                Toggle("Show pins", isOn: $model.showsPins)
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
                    .uiID("quick.pins")
            }
            if model.tab == .tree {
                Button { model.add() } label: {
                    Image(systemName: "plus")
                }
                .controlSize(.small)
                .keyboardShortcut("i", modifiers: .command)
                .disabled(!model.canAdd || model.treeProblem != nil)
                .help("Add a line (⌘I)")
                .accessibilityLabel("Add a line")
                .uiID("quick.add")
            }
            if model.tab == .raw {
                Button("PRETTY") { model.pretty() }
                    .controlSize(.small)
                    .help("Lay the JSON out on indented lines")
                    .uiID("quick.pretty")
                Button("MINIFY") { model.minify() }
                    .controlSize(.small)
                    .help("Take every space and line break out of the JSON")
                    .uiID("quick.minify")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }
}

/// A text view that reports its text, its caret and Esc.
private struct QuickLookTextView: NSViewRepresentable {
    let text: String
    let isEditable: Bool
    let changed: (String) -> Void
    let caret: (Int, Int) -> Void
    let escape: () -> Void

    final class EscapeTextView: NSTextView {
        var escape: (() -> Void)?

        override func cancelOperation(_ sender: Any?) {
            escape?()
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: QuickLookTextView
        /// True while the text is being set from the model, which is not an edit.
        var isLoading = false

        init(_ parent: QuickLookTextView) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard !isLoading, let view = notification.object as? NSTextView else { return }
            parent.changed(view.string)
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            let text = view.string as NSString
            let before = text.substring(to: min(view.selectedRange().location, text.length))
            let lines = before.components(separatedBy: "\n")
            parent.caret(lines.count, (lines.last ?? "").count + 1)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        let view = EscapeTextView()
        view.isRichText = false
        view.allowsUndo = true
        view.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        view.textColor = .labelColor
        view.drawsBackground = false
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.textContainerInset = NSSize(width: 8, height: 8)
        view.isVerticallyResizable = true
        view.autoresizingMask = [.width]
        view.textContainer?.widthTracksTextView = true
        view.minSize = .zero
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.delegate = context.coordinator
        view.setAccessibilityIdentifier("quick.text")
        scroll.documentView = view
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let view = scroll.documentView as? EscapeTextView else { return }
        view.escape = escape
        view.isEditable = isEditable
        view.isSelectable = true
        if view.string != text {
            context.coordinator.isLoading = true
            view.string = text
            context.coordinator.isLoading = false
        }
    }
}

/// A one-line field that hands its text over when the edit ends, not at every key.
private struct CommitField: NSViewRepresentable {
    let text: String
    let isEditable: Bool
    let bold: Bool
    /// Called when the field takes the keyboard.
    let focused: () -> Void
    let commit: (String) -> Void

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: CommitField

        init(_ parent: CommitField) {
            self.parent = parent
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            let new = field.stringValue
            if new != parent.text { parent.commit(new) }
            // Then the field shows what the model holds now: the new text, or the old one if it was refused.
            DispatchQueue.main.async { [weak self, weak field] in
                guard let self, let field else { return }
                // Return leaves the field with the keyboard; a refused text must not stay in it.
                if field.stringValue != self.parent.text {
                    field.abortEditing()
                    field.stringValue = self.parent.text
                }
            }
        }
    }

    /// A field that says when the keyboard comes to it.
    final class Field: NSTextField {
        var focused: (() -> Void)?

        override func becomeFirstResponder() -> Bool {
            let took = super.becomeFirstResponder()
            if took { focused?() }
            return took
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> Field {
        let field = Field(string: text)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.lineBreakMode = .byTruncatingTail
        field.cell?.usesSingleLineMode = true
        field.delegate = context.coordinator
        return field
    }

    func updateNSView(_ field: Field, context: Context) {
        context.coordinator.parent = self
        field.focused = focused
        field.font = .monospacedSystemFont(ofSize: 12, weight: bold ? .semibold : .regular)
        field.isEditable = isEditable
        field.isSelectable = true
        if field.currentEditor() == nil, field.stringValue != text { field.stringValue = text }
    }
}

private struct QuickLookPDFView: NSViewRepresentable {
    let data: Data

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.document = PDFDocument(data: data)
        return view
    }

    func updateNSView(_ view: PDFView, context: Context) {}
}

/// Quick Look editors that were moved into windows of their own.
@MainActor
enum QuickLookWindows {
    private static var open: [NSWindow] = []

    static func show(_ model: QuickLookModel) {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 620, height: 460),
            styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false
        )
        window.title = "\(model.column) · Row \(model.rowNumber)"
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(rootView: QuickLookView(
            model: model, inWindow: true, openInWindow: {}, close: { [weak window] in window?.close() }
        ))
        window.setContentSize(NSSize(width: 620, height: 460))
        window.center()
        open.append(window)
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { note in
            let closed = note.object as? NSWindow
            MainActor.assumeIsolated { open.removeAll { $0 === closed } }
        }
        #if DEBUG
        if DebugDriver.keepsWindowsHidden { window.level = DebugDriver.hiddenLevel }
        #endif
        window.makeKeyAndOrderFront(nil)
    }
}
