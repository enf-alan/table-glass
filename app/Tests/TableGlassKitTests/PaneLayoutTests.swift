import AppKit
import SwiftUI
import Testing
@testable import TableGlassKit

@Suite("The layout of a window is remembered")
@MainActor
struct PaneLayoutTests {
    private func settings(_ name: String) -> AppSettings { AppSettings(defaults: UserDefaults(suiteName: testSuite(name))!) }

    private func workspace(_ settings: AppSettings) -> WorkspaceModel {
        let model = WorkspaceModel(connection: SavedConnection(driver: .sqlite))
        model.settings = settings
        return model
    }

    @Test("Open and closed panes: the next window starts as the last was left")
    func openPanes() {
        let name = "panes-\(UUID())"
        let first = workspace(settings(name))
        #expect(first.showsSidebar && !first.showsDetail && !first.showsConsole && !first.showsAssistant)
        first.showsSidebar = false
        first.showsDetail = true
        first.showsConsole = true
        let next = workspace(settings(name))
        #expect(!next.showsSidebar && next.showsDetail && next.showsConsole && !next.showsAssistant)
        next.showsDetail = false
        #expect(!workspace(settings(name)).showsDetail)
    }

    @Test("Sizes: only sensible ones are used")
    func sizes() {
        let layout = settings("panes-\(UUID())").panes
        #expect(layout.size(.sidebar) == nil)
        layout.setSize(.sidebar, 312)
        layout.setSize(.detail, -4)
        #expect(layout.size(.sidebar) == 312 && layout.size(.detail) == nil)
    }

    @Test("A pane opens with the size it had; what the system moves is not taken for the user's choice")
    func placing() async throws {
        let layout = settings("panes-\(UUID())").panes
        layout.setSize(.detail, 300)
        let split = NSSplitView(frame: NSRect(x: 0, y: 0, width: 1000, height: 400))
        split.isVertical = true
        let left = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 400)), right = NSView(frame: NSRect(x: 801, y: 0, width: 199, height: 400))
        split.addArrangedSubview(left)
        split.addArrangedSubview(right)
        let window = NSWindow(contentRect: split.frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = split
        right.addSubview(PaneSizeView(part: .detail, layout: layout))
        for _ in 0 ..< 200 where abs(right.frame.width - 300) > 1 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(abs(right.frame.width - 300) <= 1)
        split.setPosition(500, ofDividerAt: 0)
        #expect(layout.size(.detail) == 300)
    }
}
