import Foundation
import Testing
@testable import TableGlassKit

@Suite("Split panes")
@MainActor
struct PaneTests {
    private func workspace(_ names: String...) -> (WorkspaceModel, [UUID]) {
        let model = WorkspaceModel(connection: SavedConnection(driver: .postgres))
        let ids = names.map { model.newTab(.item(name: $0)) }
        return (model, ids)
    }

    private func titles(_ model: WorkspaceModel, _ pane: Int) -> [String] { model.tabs(in: pane).map(\.title) }

    @Test("Splitting opens an empty tab on the right, and commands work on the active pane")
    func split() {
        let (model, ids) = workspace("a", "b")
        model.splitPaneRight()
        #expect(model.isSplit && model.activePane == 1 && titles(model, 1) == ["New Tab"])
        #expect(model.shownTab(in: 0)?.id == ids[1])
        model.splitPaneRight()
        #expect(model.tabs.count == 3)
        let c = model.newTab(.item(name: "c"))
        #expect(titles(model, 1) == ["New Tab", "c"] && model.selectedTabID == c)
        model.selectNextTab()
        #expect(model.selectedTab?.title == "New Tab")
        model.selectTab(number: 2)
        #expect(model.selectedTabID == c)
        model.selectOtherPane()
        #expect(model.activePane == 0 && model.selectedTabID == ids[1] && model.shownTab(in: 1)?.id == c)
        model.selectNextTab()
        #expect(model.selectedTabID == ids[0])
        model.selectOtherPane()
        #expect(model.selectedTabID == c && model.shownTab(in: 0)?.id == ids[0])
    }

    @Test("A pane goes with its last tab, or is closed and its tabs stay")
    func close() {
        let (model, ids) = workspace("a", "b")
        model.moveToOtherPane(ids[1])
        #expect(model.isSplit && titles(model, 0) == ["a"] && titles(model, 1) == ["b"] && model.activePane == 1)
        model.activate(pane: 0)
        model.closeTab(ids[0])
        #expect(!model.isSplit && model.activePane == 0 && model.selectedTabID == ids[1])
        #expect(!model.canMoveToOtherPane(ids[1]))
        model.moveToOtherPane(ids[1])
        #expect(!model.isSplit)
        model.splitPaneRight()
        model.closePane(1)
        #expect(!model.isSplit && titles(model, 0) == ["b"] && model.selectedTabID == ids[1])
        let c = model.newTab(.item(name: "c"))
        model.moveToOtherPane(c)
        model.closePane(0)
        #expect(!model.isSplit && titles(model, 0) == ["b", "c"] && model.selectedTabID == c)
    }

    @Test("Tabs are dragged from one pane to the other")
    func drag() {
        let (model, ids) = workspace("a", "b", "c")
        model.moveToOtherPane(ids[2])
        model.moveTab(ids[0], to: ids[2])
        #expect(titles(model, 0) == ["b"] && titles(model, 1) == ["a", "c"] && model.selectedTabID == ids[0] && model.activePane == 1)
        model.move(ids[1], toPane: 1, before: nil)
        #expect(!model.isSplit && titles(model, 0) == ["a", "c", "b"] && model.selectedTabID == ids[1])
    }

    @Test("Close other tabs and close to the right stay in their pane")
    func closeSome() {
        let (model, ids) = workspace("a", "b", "c", "d")
        model.moveToOtherPane(ids[3])
        model.closeTabs(rightOf: ids[1])
        #expect(titles(model, 0) == ["a", "b"] && titles(model, 1) == ["d"])
        model.closeOtherTabs(than: ids[0])
        #expect(titles(model, 0) == ["a"] && titles(model, 1) == ["d"])
        model.closeAllTabs()
        #expect(model.tabs.isEmpty && model.activePane == 0 && model.selectedTabID == nil)
        model.splitPaneRight()
        #expect(titles(model, 0) == ["New Tab"] && titles(model, 1) == ["New Tab"])
    }

    @Test("An item opens in the active pane, also when the other one shows it")
    func open() {
        let (model, _) = workspace("a")
        model.splitPaneRight()
        model.openItem(SidebarItem(name: "a", kind: .table, group: "Tables"))
        #expect(titles(model, 0) == ["a"] && titles(model, 1) == ["a"])
        model.openItem(SidebarItem(name: "b", kind: .table, group: "Tables"))
        #expect(titles(model, 1) == ["b"])
    }

    @Test("With an editor in front, a table tab nothing waits in takes the item")
    func reuse() {
        let model = WorkspaceModel(connection: SavedConnection(driver: .postgres))
        func item(_ name: String) -> SidebarItem { SidebarItem(name: name, kind: .table, group: "Tables") }
        model.openItem(item("a"))
        model.newTab(.query)
        model.openItem(item("b"))
        #expect(model.tabs.map(\.title) == ["b", "SQL Query"] && model.selectedTab?.title == "b")
        model.keepItemOpen(item("b"))
        model.newTab(.query)
        model.openItem(item("c"))
        #expect(model.tabs.map(\.title).filter { $0 != "SQL Query" } == ["b", "c"])
    }
}
