import Foundation
import Observation

/// One tab of a workspace window.
public struct WorkspaceTab: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// A new tab with nothing opened in it yet.
        case empty
        /// A SQL editor.
        case query
        /// A table, view or other item of the database.
        case item(name: String)
    }

    public let id: UUID
    public var kind: Kind
    /// The name the user gave the tab with "Rename Tab"; `nil` shows the standard title.
    public var customName: String?
    /// True while the tab holds changes that are not committed yet.
    public var hasPendingChanges = false

    public init(id: UUID = UUID(), kind: Kind, customName: String? = nil) {
        self.id = id
        self.kind = kind
        self.customName = customName
    }

    public var title: String {
        if let customName, !customName.isEmpty { return customName }
        switch kind {
        case .empty: return "New Tab"
        case .query: return "SQL Query"
        case .item(let name): return name
        }
    }
}

/// One line of the console log.
public struct ConsoleEntry: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let time: Date
    public let text: String

    public init(id: UUID = UUID(), time: Date = Date(), text: String) {
        self.id = id
        self.time = time
        self.text = text
    }
}

/// Which list the left sidebar shows.
public enum SidebarMode: String, CaseIterable, Sendable {
    case items
    case queries
    case history

    public var label: String {
        switch self {
        case .items: "Items"
        case .queries: "Queries"
        case .history: "History"
        }
    }
}

/// The state of the link to the server.
public enum WorkspaceLink: Equatable, Sendable {
    case notConnected
    case connecting
    case connected
    case failed(String)
}

/// The state of one workspace window: its connection, tabs and panels.
@MainActor
@Observable
public final class WorkspaceModel {
    public private(set) var connection: SavedConnection
    public var link: WorkspaceLink = .notConnected

    public private(set) var tabs: [WorkspaceTab] = []
    public private(set) var selectedTabID: UUID?

    /// The tab under the pointer, which shows its close button.
    public var hoveredTabID: UUID?

    public var showsSidebar = true
    public var showsConsole = false
    public var showsDetail = false
    public var sidebarMode: SidebarMode = .items
    public var sidebarSearch = ""
    /// Counts up each time the sidebar's search field should take the keyboard.
    public private(set) var sidebarSearchFocus = 0

    public private(set) var console: [ConsoleEntry] = []

    /// The tab being renamed and the text typed so far; `nil` when no rename is open.
    public var renaming: (id: UUID, text: String)?

    /// Saves a changed connection (its safe mode, its look) to the connection list.
    @ObservationIgnored public var persist: @MainActor (SavedConnection) -> Void = { _ in }

    public init(connection: SavedConnection) {
        self.connection = connection
    }

    public var selectedTab: WorkspaceTab? {
        tabs.first { $0.id == selectedTabID }
    }

    public var selectedIndex: Int? {
        tabs.firstIndex { $0.id == selectedTabID }
    }

    // MARK: Tabs

    /// Opens a new tab after the current one and shows it.
    @discardableResult
    public func newTab(_ kind: WorkspaceTab.Kind = .query) -> UUID {
        let tab = WorkspaceTab(kind: kind)
        if let index = selectedIndex {
            tabs.insert(tab, at: index + 1)
        } else {
            tabs.append(tab)
        }
        selectedTabID = tab.id
        return tab.id
    }

    public func select(_ id: UUID) {
        if tabs.contains(where: { $0.id == id }) {
            selectedTabID = id
        }
    }

    /// Shows tab number `number`, counted from 1. Does nothing when there is no such tab.
    public func selectTab(number: Int) {
        guard tabs.indices.contains(number - 1) else { return }
        selectedTabID = tabs[number - 1].id
    }

    /// Shows the next tab; after the last one comes the first.
    public func selectNextTab() {
        step(by: 1)
    }

    public func selectPreviousTab() {
        step(by: -1)
    }

    private func step(by offset: Int) {
        guard let index = selectedIndex, tabs.count > 1 else { return }
        selectedTabID = tabs[(index + offset + tabs.count) % tabs.count].id
    }

    /// Closes a tab. The tab to its right is shown next, or the one to its left when it was the last.
    public func closeTab(_ id: UUID) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        let wasSelected = selectedTabID == id
        tabs.remove(at: index)
        if wasSelected {
            selectedTabID = tabs.indices.contains(index) ? tabs[index].id : tabs.last?.id
        }
    }

    public func closeCurrentTab() {
        if let id = selectedTabID {
            closeTab(id)
        }
    }

    public func closeOtherTabs(than id: UUID) {
        guard tabs.contains(where: { $0.id == id }) else { return }
        tabs.removeAll { $0.id != id }
        selectedTabID = id
    }

    public func closeTabs(rightOf id: UUID) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        tabs.removeSubrange((index + 1)...)
        if selectedIndex == nil {
            selectedTabID = id
        }
    }

    public func closeAllTabs() {
        tabs.removeAll()
        selectedTabID = nil
    }

    /// Moves a tab so that it sits where `target` is now.
    public func moveTab(_ id: UUID, to target: UUID) {
        guard id != target,
              let from = tabs.firstIndex(where: { $0.id == id }),
              let to = tabs.firstIndex(where: { $0.id == target }) else { return }
        let tab = tabs.remove(at: from)
        tabs.insert(tab, at: to)
    }

    public func beginRename(_ id: UUID) {
        guard let tab = tabs.first(where: { $0.id == id }) else { return }
        renaming = (id, tab.title)
    }

    /// Gives the tab the typed name. An empty name brings the standard title back.
    public func finishRename() {
        guard let (id, text) = renaming, let index = tabs.firstIndex(where: { $0.id == id }) else {
            renaming = nil
            return
        }
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        tabs[index].customName = name.isEmpty ? nil : name
        renaming = nil
    }

    // MARK: Panels

    public func focusSidebarSearch() {
        showsSidebar = true
        sidebarSearchFocus += 1
    }

    // MARK: Connection settings kept with the connection

    public func setSafeMode(_ mode: SafeMode) {
        guard connection.safeMode != mode else { return }
        connection.safeMode = mode
        persist(connection)
    }

    public func setStatusColor(_ hex: String) {
        guard connection.statusColor != hex else { return }
        connection.statusColor = hex
        persist(connection)
    }

    /// Remembers a style for this connection's windows.
    public func setStyle(_ style: AppStyle) {
        if style.isDark {
            connection.look.darkStyle = style.id
        } else {
            connection.look.lightStyle = style.id
        }
        persist(connection)
    }

    /// Takes over a connection that was edited elsewhere (the connection form).
    public func update(_ connection: SavedConnection) {
        guard connection.id == self.connection.id else { return }
        self.connection = connection
    }

    // MARK: Console

    public func log(_ text: String, at time: Date = Date()) {
        console.append(ConsoleEntry(time: time, text: text))
        // The log is for looking back a while, not for ever.
        if console.count > 5000 {
            console.removeFirst(console.count - 5000)
        }
    }

    public func clearConsole() {
        console.removeAll()
    }
}
