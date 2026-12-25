import AppKit
import SwiftUI

/// A step that would throw away changes: it waits until the user agrees.
public struct LosingStep: Identifiable {
    public let id = UUID()
    let title: String
    /// What would be lost, one line each.
    let names: [String]
    let button: String
    let run: @MainActor () -> Void

    var message: String {
        let shown = names.prefix(6)
        let more = names.count - shown.count
        return "Not saved yet:\n" + shown.map { "• " + $0 }.joined(separator: "\n") + (more > 0 ? "\n• and \(more) more" : "")
            + "\n\nPress ⌘S in a tab to save its changes first."
    }
}

// MARK: Changes that would be lost

extension WorkspaceModel {
    /// The changes in these tabs, and those marked in the item list, by name.
    func unsaved(in tabs: [WorkspaceTab], items: Bool) -> [String] {
        let inTabs = tabs.filter(\.hasPendingChanges).map { tab in
            if let changed = queries[tab.id]?.changedResults, !changed.isEmpty {
                let rows = changed.map(\.changeCount).reduce(0, +)
                return "\(tab.title): \(rows) \(rows == 1 ? "row" : "rows") of a result"
            }
            guard tab.kind != .query, let grid = grids[tab.id], grid.hasChanges else { return tab.title }
            return "\(tab.title): \(grid.changeCount) \(grid.changeCount == 1 ? "row" : "rows")"
        }
        let marked: [String] = !items ? [] : pendingItemOperations.map { operation in
            if case .delete = operation.action { return "delete \(operation.item.name)" }
            return "truncate \(operation.item.name)"
        }
        return inTabs + marked
    }

    /// Everything in this window that is not saved.
    public var unsavedNames: [String] { unsaved(in: tabs, items: true) }

    /// Runs the step at once when nothing would be lost, or else after a question.
    func carefully(_ title: String, button: String, losing names: [String], _ step: @escaping @MainActor () -> Void) {
        if names.isEmpty {
            step()
        } else {
            losing = LosingStep(title: title, names: names, button: button, run: step)
        }
    }

    /// Closes several tabs, after a question when some of them have changes. `keeping` is shown afterwards.
    func closeTabs(_ closing: [WorkspaceTab], keeping: UUID?) {
        for tab in closing { if let query = queries[tab.id] { autoSave(query) } }
        // Saving may have cleared the marks.
        let closing = tabs.filter { tab in closing.contains { $0.id == tab.id } }
        let title = closing.count == 1 ? "Close this tab and lose its changes?" : "Close \(closing.count) tabs and lose their changes?"
        carefully(title, button: "Discard Changes", losing: unsaved(in: closing, items: false)) { [weak self] in
            guard let self else { return }
            let gone = Set(closing.map(\.id))
            self.tabs.removeAll { gone.contains($0.id) }
            if self.selectedIndex == nil { self.selectedTabID = keeping ?? self.tabs.last?.id }
        }
    }

    // MARK: Reading again

    /// ⌘R: the item list and the tab in front; ⌥⌘R: only the tab.
    public func reload(items: Bool) {
        // What is typed in an editor is not read from the server.
        let losing = currentQuery == nil ? selectedTab.map { unsaved(in: [$0], items: false) } ?? [] : []
        carefully("Reload and discard the changes in this tab?", button: "Reload and Discard", losing: losing) { [weak self] in
            Task {
                if items { await self?.reloadItems() }
                await self?.reloadFront(discarding: !losing.isEmpty)
            }
        }
    }

    private func reloadFront(discarding: Bool) async {
        if let object = currentObject {
            if discarding { object.discard() }
            await object.reload()
        } else if let definition = currentDefinition {
            if discarding { definition.discard() }
            await definition.load()
        } else if let structure = currentStructure {
            if discarding { structure.discard() }
            await structure.reload()
            // The rows may be marked too, behind the structure.
            if discarding, let grid = currentGrid, grid.hasChanges { grid.discardChanges() }
        } else if let grid = currentGrid {
            if discarding {
                grid.discardChanges()
                grid.structure?.discard()
            }
            await grid.reload()
        }
    }

    // MARK: The link

    /// The server stopped answering. The tabs stay as they are, with their changes, for the next connection.
    func linkWasLost(_ reason: String) {
        guard link == .connected else { return }
        let old = backend
        backend = nil
        link = .failed("The connection to \(connection.title) was lost: \(reason)")
        log("-- The connection was lost: \(reason)")
        asksToReconnect = true
        Task { await old?.disconnect() }
    }

    /// Asks the server for a sign of life; without one the connection counts as lost.
    func checkLink() async {
        guard link == .connected, !isCheckingLink, let asked = backend else { return }
        isCheckingLink = true
        defer { isCheckingLink = false }
        let mine = attempt
        do {
            try await asked.ping()
        } catch {
            guard mine == attempt else { return }
            linkWasLost(error.localizedDescription)
        }
    }

    /// Asks every 30 seconds while the setting is on, so that a server or a router does not drop an idle connection.
    func keepLinkAlive() {
        keepAlive?.cancel()
        let pause = keepAliveInterval
        keepAlive = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: pause)
                guard !Task.isCancelled, let self, self.link == .connected else { return }
                if self.settings?.keepsAlive == true { await self.checkLink() }
            }
        }
    }

    /// The other open workspaces whose connection was lost as well.
    var othersLost: [WorkspaceModel] {
        otherWorkspaces().filter { other in
            guard other !== self, case .failed = other.link else { return false }
            return true
        }
    }

    func reconnect(all: Bool) {
        asksToReconnect = false
        for model in [self] + (all ? othersLost : []) {
            model.asksToReconnect = false
            Task { await model.connect() }
        }
    }

    // MARK: Work in progress

    /// Something is being read from or sent to the server for what is in front.
    var isWorking: Bool {
        link == .connecting || isLoadingItems || currentQuery?.isRunning == true || currentGrid?.isLoading == true
    }

    /// The table whose rows take longer than the time-out.
    var slowGrid: TableGridModel? { grids.values.first { $0.waitedSeconds != nil } }

    /// The editor whose statement runs longer than the time-out.
    var slowQuery: QueryTabModel? { queries.values.first { $0.waitedSeconds != nil } }
}

/// How the status area shows that something is running.
public enum ProgressStyle: String, CaseIterable, Sendable {
    case line = "Line"
    case spinner = "Spinner"
    case off = "None"
}

/// The questions of this file.
struct CareDialogs: ViewModifier {
    @Bindable var model: WorkspaceModel

    static func duration(_ seconds: Int) -> String {
        if seconds < 60 { return seconds == 1 ? "1 second" : "\(seconds) seconds" }
        let minutes = seconds / 60, rest = seconds % 60
        return (minutes == 1 ? "1 minute" : "\(minutes) minutes") + (rest == 0 ? "" : " \(rest) seconds")
    }

    func body(content: Content) -> some View {
        content
            .alert(model.losing?.title ?? "", isPresented: Binding(
                get: { model.losing != nil }, set: { if !$0 { model.losing = nil } }
            )) {
                Button("Cancel", role: .cancel) { model.losing = nil }
                Button(model.losing?.button ?? "Discard", role: .destructive) {
                    let step = model.losing
                    model.losing = nil
                    step?.run()
                }
            } message: {
                Text(model.losing?.message ?? "")
            }
            .alert("The connection was lost", isPresented: $model.asksToReconnect) {
                Button("Reconnect") { model.reconnect(all: false) }
                    .keyboardShortcut(.defaultAction)
                if !model.othersLost.isEmpty {
                    Button("Reconnect All Workspaces") { model.reconnect(all: true) }
                }
                Button("Not Now", role: .cancel) {}
            } message: {
                Text((model.lostReason ?? "") + "\n\nYour tabs and their changes stay. You can also reconnect later with ⇧⌘R.")
            }
            .alert("This query is still running", isPresented: Binding(
                get: { model.slowQuery != nil }, set: { if !$0 { model.slowQuery?.keepWaiting() } }
            )) {
                Button("Keep Waiting", role: .cancel) { model.slowQuery?.keepWaiting() }
                if model.slowQuery?.canTryAgain == true {
                    Button("Try Again") {
                        if let query = model.slowQuery { Task { await query.tryAgain() } }
                    }
                }
                Button("Stop", role: .destructive) {
                    if let query = model.slowQuery {
                        query.keepWaiting()
                        Task { await query.cancel() }
                    }
                }
            } message: {
                Text("It has been running for \(Self.duration(model.slowQuery?.waitedSeconds ?? 0)):\n"
                    + "\((model.slowQuery?.runningStatement ?? "").prefix(200))\n\nThe time-out is set in Preferences > General.")
            }
    }
}

/// The question about a table that takes long to read.
struct SlowTableDialog: ViewModifier {
    let model: WorkspaceModel

    func body(content: Content) -> some View {
        content.alert("This table is still loading", isPresented: Binding(
            get: { model.slowGrid != nil }, set: { if !$0 { model.slowGrid?.keepWaiting() } }
        )) {
            Button("Keep Waiting", role: .cancel) { model.slowGrid?.keepWaiting() }
            Button("Try Again") {
                if let grid = model.slowGrid { Task { await grid.tryAgain() } }
            }
            Button("Stop", role: .destructive) {
                if let grid = model.slowGrid { Task { await grid.stopLoading() } }
            }
        } message: {
            Text("\(model.slowGrid?.table ?? "") has been loading for \(CareDialogs.duration(model.slowGrid?.waitedSeconds ?? 0)).\n\nThe time-out is set in Preferences > General.")
        }
    }
}

extension WorkspaceModel {
    var lostReason: String? {
        if case .failed(let reason) = link { reason } else { nil }
    }
}

/// Closes a tab with the middle mouse button; every other click goes to what is under it.
struct MiddleClick: NSViewRepresentable {
    let action: () -> Void

    final class Catcher: NSView {
        var action: () -> Void = {}

        override func hitTest(_ point: NSPoint) -> NSView? {
            let event = NSApp.currentEvent
            guard event?.type == .otherMouseDown || event?.type == .otherMouseUp, event?.buttonNumber == 2 else { return nil }
            return super.hitTest(point)
        }

        override func otherMouseDown(with event: NSEvent) {}
        override func otherMouseUp(with event: NSEvent) {
            if bounds.contains(convert(event.locationInWindow, from: nil)) { action() }
        }
    }

    func makeNSView(context: Context) -> Catcher { Catcher() }
    func updateNSView(_ view: Catcher, context: Context) { view.action = action }
}
