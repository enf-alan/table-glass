import AppKit
import SwiftUI

/// "Export Results from All Tabs": every result into a file of its own, in one folder.
@MainActor
@Observable
public final class ResultsExportModel: Identifiable {
    public nonisolated let id = UUID()
    public var options = ExportOptions.standard
    public private(set) var problem: String?
    public private(set) var result: String?
    public private(set) var files: [URL] = []
    @ObservationIgnored private let results: [(title: String, grid: TableGridModel)]

    init(results: [(title: String, grid: TableGridModel)]) { self.results = results }

    public var count: Int { results.count }

    public func check() -> Bool {
        problem = options.problem
        return problem == nil
    }

    /// Files that are there already are never replaced: the new one gets a number.
    public func run(into folder: URL) async {
        guard check() else { return }
        files = []
        do {
            for (title, grid) in results {
                if grid.columns.isEmpty { await grid.load() }
                let names = grid.columns.map(\.name)
                let rows = try await grid.exportRows(.page, columns: names, offset: 0, limit: .max)
                let text = ExportWriter.start(columns: names, options: options)
                    + ExportWriter.rows(columns: names, rows: rows, options: options, first: true)
                    + ExportWriter.end(options: options, wroteRows: !rows.isEmpty)
                let url = Self.freeFile(title, options.format.fileExtension, in: folder)
                try Data(text.utf8).write(to: url, options: .withoutOverwriting)
                files.append(url)
            }
            result = "Exported \(files.count) result\(files.count == 1 ? "" : "s") to \(folder.lastPathComponent)."
        } catch {
            problem = "The export stopped after \(files.count) of \(results.count) files: \(error.localizedDescription)"
        }
    }

    static func freeFile(_ title: String, _ ending: String, in folder: URL) -> URL {
        var name = String(title.map { "/:\\".contains($0) || $0.isNewline ? "-" : $0 })
        if name.hasPrefix(".") { name = "_" + name.dropFirst() }
        var url = folder.appendingPathComponent("\(name).\(ending)")
        var number = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("\(name) \(number).\(ending)")
            number += 1
        }
        return url
    }
}

struct ResultsExportSheet: View {
    @Bindable var model: ResultsExportModel
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Export \(model.count) result\(model.count == 1 ? "" : "s")").font(.headline).uiID("exportAll.title", text: "\(model.count)")
            Text("Each result goes into a file of its own, named like its tab, in the folder you choose.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ExportFormatView(options: $model.options, formats: [.csv, .json])
            if let problem = model.problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true).uiID("exportAll.problem", text: problem)
            }
            if let result = model.result {
                Label(result, systemImage: "checkmark.circle.fill").font(.callout).foregroundStyle(.green).uiID("exportAll.result", text: result)
            }
            HStack {
                Spacer()
                if model.result == nil {
                    Button("Cancel", action: close).keyboardShortcut(.cancelAction).uiID("exportAll.cancel")
                    Button("Export...") { Task { await export() } }.keyboardShortcut(.defaultAction).uiID("exportAll.export")
                } else {
                    if AppSettings.shared.offersFolder { Button("Open containing folder") { NSWorkspace.shared.activateFileViewerSelecting(model.files) }.uiID("exportAll.openFolder") }
                    Button("Done", action: close).keyboardShortcut(.defaultAction).uiID("exportAll.done")
                }
            }
        }
        .padding(18)
        .frame(width: 420, height: 380)
    }

    private func export() async {
        guard model.check(), let folder = await chooseFolder() else { return }
        await model.run(into: folder)
    }

    private func chooseFolder() async -> URL? {
        #if DEBUG
        if let url = DebugDriver.panelURL() { return url }
        #endif
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Export"
        return await panel.begin() == .OK ? panel.url : nil
    }
}
