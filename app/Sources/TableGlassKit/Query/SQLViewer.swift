import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// "File > New SQL Viewer": a SQL file in a window of its own, to read. It runs nothing and saves nothing.
@MainActor
@Observable
final class SQLViewerModel {
    let file: URL
    var text: String
    var selection = NSRange(location: 0, length: 0)
    let problem: String?
    /// Above this the text is shown without colours, which a very long file would wait for.
    static let colourLimit = 2_000_000

    init(file: URL) {
        self.file = file
        if let data = try? Data(contentsOf: file) {
            if let read = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) {
                text = read
                problem = nil
            } else {
                text = ""
                problem = "The file is not text."
            }
        } else {
            text = ""
            problem = "The file cannot be read."
        }
    }

    var summary: String {
        // A line break at the very end closes the last line; it does not start another.
        let breaks = text.utf8.reduce(0) { $1 == 10 ? $0 + 1 : $0 }
        let lines = text.isEmpty ? 0 : breaks + (text.hasSuffix("\n") ? 0 : 1)
        let size = ByteCountFormatter.string(fromByteCount: Int64(text.utf8.count), countStyle: .file)
        return "\(lines.formatted()) line\(lines == 1 ? "" : "s") · \(size)"
    }
}

struct SQLViewerView: View {
    @Bindable var model: SQLViewerModel
    let style: AppStyle

    var body: some View {
        VStack(spacing: 0) {
            if let problem = model.problem {
                Placeholder(symbol: "exclamationmark.triangle", title: model.file.lastPathComponent, text: problem, style: style)
                    .uiID("viewer.problem", text: problem)
            } else {
                SQLTextView(
                    text: .constant(model.text), selection: $model.selection, style: style, backslashEscapes: false,
                    sql: model.text.utf8.count <= SQLViewerModel.colourLimit, completion: CompletionOptions(tables: false, functions: false, keywords: false),
                    identifier: "viewer.text", readOnly: true, showsGutter: true
                )
            }
            Divider()
            HStack(spacing: 8) {
                PathBar(file: model.file)
                    .frame(height: 22)
                Spacer(minLength: 8)
                Text(model.summary)
                    .font(.caption)
                    .foregroundStyle(style.secondary)
                    .uiID("viewer.summary", text: model.summary)
                Text("Read only")
                    .font(.caption)
                    .foregroundStyle(style.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .uiID("viewer.path", text: model.file.path)
        }
        .background(style.background.color)
    }
}

/// The folders down to the file; a click on one shows it in the Finder.
private struct PathBar: NSViewRepresentable {
    let file: URL

    func makeNSView(context: Context) -> NSPathControl {
        let control = NSPathControl()
        control.pathStyle = .standard
        control.isEditable = false
        control.url = file
        control.target = context.coordinator
        control.action = #selector(Coordinator.clicked(_:))
        control.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return control
    }

    func updateNSView(_ control: NSPathControl, context: Context) {
        if control.url != file { control.url = file }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    @MainActor
    final class Coordinator: NSObject {
        @objc func clicked(_ sender: NSPathControl) {
            guard let url = sender.clickedPathItem?.url else { return }
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }
}

/// The open viewer windows: one for each file.
@MainActor
enum SQLViewerWindows {
    private static var windows: [URL: NSWindow] = [:]

    static var openFiles: [URL] { Array(windows.keys) }

    /// Asks for a SQL file and shows it.
    static func choose(style: AppStyle) {
        #if DEBUG
        if let url = DebugDriver.panelURL() {
            show(url, style: style)
            return
        }
        #endif
        let panel = NSOpenPanel()
        panel.title = "Open a SQL file in a viewer"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [UTType(filenameExtension: "sql") ?? .plainText, .plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        show(url, style: style)
    }

    static func show(_ file: URL, style: AppStyle) {
        let key = file.standardizedFileURL
        if let open = windows[key] {
            open.makeKeyAndOrderFront(nil)
            return
        }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 820, height: 600),
            styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false
        )
        window.title = "\(file.lastPathComponent) — SQL Viewer"
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(rootView: SQLViewerView(model: SQLViewerModel(file: file), style: style))
        window.setContentSize(NSSize(width: 820, height: 600))
        window.center()
        #if DEBUG
        if DebugDriver.keepsWindowsHidden { window.level = DebugDriver.hiddenLevel }
        #endif
        windows[key] = window
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { _ in
            MainActor.assumeIsolated { windows[key] = nil }
        }
        window.makeKeyAndOrderFront(nil)
    }
}
