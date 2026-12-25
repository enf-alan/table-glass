import AppKit
import SwiftUI

/// The exports and imports of this run of the app, for the list behind the toolbar's bell.
@MainActor
@Observable
public final class BackgroundTasks {
    public static let shared = BackgroundTasks()

    public enum Kind: String, Sendable {
        case export = "Export"
        case `import` = "Import"
    }

    public enum State: Equatable, Sendable {
        case running, completed, stopped, failed

        public var label: String {
            switch self {
            case .running: "Processing"
            case .completed: "Completed"
            case .stopped: "Stopped"
            case .failed: "Failed"
            }
        }
    }

    public struct Entry: Identifiable {
        public let id = UUID()
        public var kind: Kind
        public var title: String
        public var state = State.running
        /// What came of it, once it ended.
        public var detail = ""
        /// Where a finished export put its files.
        public var folder: URL?
        public var ended: Date?
        /// While it runs: how far it is, read when the list is drawn.
        var progress: () -> String = { "" }
        var stop: () -> Void = {}
    }

    public private(set) var entries: [Entry] = []

    public init() {}

    public var runningCount: Int { entries.filter { $0.state == .running }.count }

    /// A task has started. The newest is first in the list.
    @discardableResult
    public func begin(_ kind: Kind, _ title: String, progress: @escaping () -> String = { "" }, stop: @escaping () -> Void = {}) -> UUID {
        var entry = Entry(kind: kind, title: title)
        entry.progress = progress
        entry.stop = stop
        entries.insert(entry, at: 0)
        return entry.id
    }

    /// A task has ended: with `problem` it failed, or was stopped when `stopped`; otherwise it completed.
    public func end(_ id: UUID, result: String?, problem: String?, stopped: Bool, folder: URL? = nil) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[index].state = stopped ? .stopped : problem != nil ? .failed : .completed
        entries[index].detail = problem ?? result ?? ""
        entries[index].folder = stopped || problem != nil ? nil : folder
        entries[index].ended = Date()
        entries[index].progress = { "" }
        entries[index].stop = {}
    }

    public func progress(of entry: Entry) -> String { entry.progress() }

    public func stop(_ id: UUID) {
        entries.first { $0.id == id && $0.state == .running }?.stop()
    }

    /// "Clear finished exports and imports".
    public func clearFinished() {
        entries.removeAll { $0.state != .running }
    }

    public var hasFinished: Bool { entries.contains { $0.state != .running } }
}

/// The popover of the bell.
struct BackgroundTasksView: View {
    let tasks: BackgroundTasks
    var openFolder: (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) }

    private static let relative: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Exports and imports")
                .font(.headline)
                .padding(12)
            Divider()
            if tasks.entries.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "bell.slash")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    Text("Nothing to show")
                        .font(.callout.weight(.medium))
                    Text("Exports and imports show here while they run and after they end.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(24)
                .uiID("tasks.empty")
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(tasks.entries.enumerated()), id: \.element.id) { index, entry in
                            row(entry, index)
                            Divider()
                        }
                    }
                }
                .frame(maxHeight: 320)
            }
            HStack {
                Spacer()
                Button("Clear finished exports and imports") { tasks.clearFinished() }
                    .disabled(!tasks.hasFinished)
                    .uiID("tasks.clear")
            }
            .controlSize(.small)
            .padding(10)
        }
        .frame(width: 400)
    }

    private func row(_ entry: BackgroundTasks.Entry, _ index: Int) -> some View {
        let running = entry.state == .running
        let progress = running ? tasks.progress(of: entry) : ""
        let line = running ? (progress.isEmpty ? "Processing…" : "Processing · \(progress)") : entry.state.label
        return HStack(alignment: .top, spacing: 10) {
            Group {
                if running {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: entry.state == .completed ? "checkmark.circle.fill" : entry.state == .stopped ? "stop.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(entry.state == .completed ? Color.green : entry.state == .stopped ? .orange : .red)
                }
            }
            .frame(width: 18)
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.title)
                    .font(.callout.weight(.medium))
                    .lineLimit(2)
                HStack(spacing: 6) {
                    Text(line)
                    if let ended = entry.ended {
                        Text("·")
                        Text(Self.relative.localizedString(for: ended, relativeTo: Date()))
                            .help(ended.formatted(date: .abbreviated, time: .standard))
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                if !entry.detail.isEmpty {
                    Text(entry.detail)
                        .font(.caption)
                        .foregroundStyle(entry.state == .failed ? Color.red : .secondary)
                        .lineLimit(4)
                        .textSelection(.enabled)
                }
            }
            Spacer(minLength: 0)
            if running {
                Button("Stop") { tasks.stop(entry.id) }
                    .controlSize(.small)
                    .uiID("tasks.stop.\(index)")
            } else if let folder = entry.folder {
                Button("Open Folder") { openFolder(folder) }
                    .controlSize(.small)
                    .uiID("tasks.folder.\(index)")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .uiID("tasks.entry.\(index)", text: "\(entry.kind.rawValue) | \(entry.title) | \(line) | \(entry.detail)")
    }
}
