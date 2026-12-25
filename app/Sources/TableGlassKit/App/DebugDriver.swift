#if DEBUG
import AppKit

/// Lets a script use the app like a person does, in debug builds only: list
/// what is on screen, click, type, press keys, choose from popups.
///
/// Started with `-debug.driver <folder>`. The script writes one command as JSON
/// to `<folder>/command.json`; the app carries it out on the main thread and
/// writes the answer to `<folder>/reply.json`. See scripts/dev/drive.sh.
///
/// Everything happens inside the app: no Accessibility permission is needed, the
/// real mouse pointer does not move, and the app does not come to the front.
@MainActor
final class DebugDriver: NSObject {
    private let folder: URL
    private var timer: Timer?

    /// The driver's folder, for `panelURL()`.
    nonisolated(unsafe) private static var sharedFolder: URL?

    /// The file that open and save panels answer with while the driver runs: the
    /// path written by `drive.sh panel <path>`. `nil` shows the real panel.
    static func panelURL() -> URL? {
        guard let file = sharedFolder?.appendingPathComponent("panel-path"),
              let text = try? String(contentsOf: file, encoding: .utf8)
        else { return nil }
        let path = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return path.isEmpty ? nil : URL(fileURLWithPath: path)
    }

    /// A page that the app wants to show in the browser: while the driver runs its address
    /// is only written down, in "opened-url".
    static func opensURL(_ url: URL) -> Bool {
        guard let file = sharedFolder?.appendingPathComponent("opened-url") else { return false }
        try? url.absoluteString.write(to: file, atomically: true, encoding: .utf8)
        return true
    }

    init(folder: URL) {
        self.folder = folder
        Self.sharedFolder = folder
        super.init()
    }

    @objc private func menuDidBeginTracking(_ note: Notification) {
        // Only noted here. It is acted on from the timer, once the menu is fully up;
        // closing a menu from inside this notification leaves its window behind.
        if let menu = note.object as? NSMenu, menu !== NSApp.mainMenu, menu.supermenu == nil {
            openMenu = menu
        }
    }

    private var openMenu: NSMenu?

    func start() {
        // SwiftUI builds its accessibility elements only once an assistive client
        // has shown up. These two attributes are how such a client announces itself.
        let app = NSApp as NSObject
        let setter = Selector(("accessibilitySetValue:forAttribute:"))
        if app.responds(to: setter) {
            for attribute in ["AXEnhancedUserInterface", "AXManualAccessibility"] {
                app.perform(setter, with: NSNumber(value: true), with: attribute)
            }
        }
        Self.pretendActive()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: folder.appendingPathComponent("command.json"))
        try? "ready".write(to: folder.appendingPathComponent("ready"), atomically: true, encoding: .utf8)
        NotificationCenter.default.addObserver(
            self, selector: #selector(menuDidBeginTracking(_:)),
            name: NSMenu.didBeginTrackingNotification, object: nil
        )
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        // `.common`, so commands are still read while a sheet or popover is up.
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// Keeps the app's windows under the desktop picture, so that driving the app never covers
    /// what the person at the Mac is doing: nothing of it shows, and it can still be photographed.
    /// Sheets, popovers and menus go there too. `-debug.onscreen YES` leaves the windows in view.
    private let hidesWindows = !UserDefaults.standard.bool(forKey: "debug.onscreen")
    static let hiddenLevel = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)

    /// True while a driver runs and keeps the windows out of sight: a new window starts there, so that it never flashes up.
    @MainActor static var keepsWindowsHidden: Bool {
        sharedFolder != nil && !UserDefaults.standard.bool(forKey: "debug.onscreen")
    }

    private func hideWindows() {
        guard hidesWindows else { return }
        for window in NSApp.windows where window.isVisible && window.level != Self.hiddenLevel {
            window.level = Self.hiddenLevel
        }
    }

    private func poll() {
        hideWindows()
        if let menu = openMenu {
            openMenu = nil
            menuOpened(menu)
        }
        let file = folder.appendingPathComponent("command.json")
        guard let data = try? Data(contentsOf: file) else { return }
        try? FileManager.default.removeItem(at: file)
        let reply: [String: Any]
        if let command = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            do {
                reply = ["ok": true, "result": try run(command)]
            } catch {
                reply = ["ok": false, "error": "\(error)"]
            }
        } else {
            reply = ["ok": false, "error": "the command is not a JSON object"]
        }
        let out = (try? JSONSerialization.data(withJSONObject: reply, options: [.prettyPrinted])) ?? Data()
        try? out.write(to: folder.appendingPathComponent("reply.json"), options: .atomic)
    }

    // MARK: Keyboard focus without coming to the front

    /// The window that is treated as the key window while the driver runs.
    nonisolated(unsafe) static weak var keyWindow: NSWindow?

    /// The app stays in the background, where it has no key window, and without one
    /// neither AppKit nor SwiftUI gives any control the keyboard. So, only while the
    /// driver runs, the app is told that it is active and that `keyWindow` is key.
    private static func pretendActive() {
        func swap(_ type: AnyClass, _ original: Selector, _ replacement: Selector) {
            guard let a = class_getInstanceMethod(type, original), let b = class_getInstanceMethod(type, replacement) else { return }
            method_exchangeImplementations(a, b)
        }
        swap(NSWindow.self, #selector(getter: NSWindow.isKeyWindow), #selector(NSWindow.debugDriver_isKeyWindow))
        swap(NSApplication.self, #selector(getter: NSApplication.keyWindow), #selector(NSApplication.debugDriver_keyWindow))
        swap(NSApplication.self, #selector(getter: NSApplication.isActive), #selector(NSApplication.debugDriver_isActive))
        // Copy and paste use a clipboard of the driver's own, so the person's clipboard is left alone.
        if let a = class_getClassMethod(NSPasteboard.self, #selector(getter: NSPasteboard.general)),
           let b = class_getClassMethod(NSPasteboard.self, #selector(getter: NSPasteboard.debugDriver_general)) {
            method_exchangeImplementations(a, b)
        }
        // A sheet takes the keyboard from its window, and in the background AppKit does not
        // hand it back when the sheet closes, as it does for a person. The driver does it then.
        NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: nil, queue: nil) { note in
            if let window = note.object as? NSWindow, window === keyWindow {
                lostKey = true
            }
        }
    }

    /// The key window was told by AppKit, not by the driver, that it lost the keyboard.
    nonisolated(unsafe) private static var lostKey = false

    /// Gives a window the keyboard, inside the app only: the app stays in the background.
    private func focus(_ window: NSWindow) {
        guard window.canBecomeKey else { return }
        if Self.keyWindow === window {
            if Self.lostKey, window.attachedSheet == nil {
                Self.lostKey = false
                window.becomeKey()
            }
            return
        }
        Self.lostKey = false
        if let old = Self.keyWindow, window.parent === old {
            // Into a popover of the key window: the window behind is not told that it
            // lost the keyboard, or it would close the popover at once.
            Self.keyWindow = window
            window.becomeKey()
            return
        }
        unfocus()
        Self.keyWindow = window
        window.becomeKey()
    }

    /// Back to the plain background state, in which clicks are tried.
    private func unfocus() {
        guard let old = Self.keyWindow else { return }
        Self.keyWindow = nil
        old.resignKey()
    }

    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    // MARK: Commands

    private func run(_ command: [String: Any]) throws -> Any {
        let op = command["op"] as? String ?? ""
        let target = command["target"] as? String ?? ""
        let index = command["index"] as? Int ?? 0
        switch op {
        case "tree":
            return elements().map(\.line)
        case "windows":
            // Places are counted from the top left corner of the first screen.
            let top = NSScreen.screens.first?.frame.maxY ?? 0
            return NSApp.windows.filter(\.isVisible).map {
                let place = "at \(Int($0.frame.minX)),\(Int(top - $0.frame.maxY))"
                return "\($0.title.isEmpty ? "(untitled)" : $0.title) \(Int($0.frame.width))x\(Int($0.frame.height)) \(place)\($0.isKeyWindow ? " key" : "")\($0.sheetParent != nil ? " sheet" : "")\($0.attachedSheet != nil ? " has-sheet" : "") responder=\($0.firstResponder.map { String(describing: Swift.type(of: $0)) } ?? "none")\(($0.firstResponder as? NSView).map { $0.window == nil ? " (off the window)" : "" } ?? "")"
            }
        case "click":
            let element = try find(target, index: index)
            return try click(element, count: command["count"] as? Int ?? 1, right: false, modifiers: try flags(command["modifiers"] as? [String] ?? []))
        case "drag":
            var words = command["modifiers"] as? [String] ?? []
            let holds = words.contains("hold"), goesOn = words.contains("on")
            words.removeAll { $0 == "hold" || $0 == "on" }
            return try drag(command["points"] as? [String] ?? [], modifiers: try flags(words), goesOn: goesOn, holds: holds)
        case "type":
            return try type(command["text"] as? String ?? "", into: target.isEmpty ? nil : try find(target, index: index))
        case "app":
            // As if the user went to another app, and came back.
            let back = target == "back"
            NotificationCenter.default.post(name: back ? NSApplication.didBecomeActiveNotification : NSApplication.didResignActiveNotification, object: NSApp)
            return back ? "came back" : "went away"
        case "key":
            return try key(command["key"] as? String ?? "", modifiers: command["modifiers"] as? [String] ?? [])
        case "choose":
            // Opens the popup with a click, then picks the item from the open menu.
            pendingMenuPath = command["path"] as? [String] ?? [command["value"] as? String ?? ""]
            lastMenuResult = "the menu did not open"
            let element = try find(target, index: index)
            // In a form the name covers the whole line; the popup is at its end.
            return try click(element, count: 1, right: false, at: NSPoint(x: element.frame.maxX - 14, y: element.frame.midY))
        case "context":
            // Right-click, then pick the item (a path through submenus) from the menu that opens.
            pendingMenuPath = command["path"] as? [String] ?? []
            lastMenuResult = "the menu did not open"
            return try click(try find(target, index: index), count: 1, right: true)
        case "keytrace":
            return Self.keyTrace
        case "menuresult":
            return lastMenuResult
        case "slide":
            return try slide(try find(target, index: index), to: Double(command["value"] as? String ?? "") ?? 0)
        case "toolbar":
            return try toolbar(target, pick: command["item"] as? String ?? "")
        case "scroll":
            return try scroll(try find(target, index: index), lines: command["count"] as? Int ?? 5)
        case "setpasteboard":
            // Puts text on the app's own clipboard, for a paste.
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(command["text"] as? String ?? "", forType: .string)
            return "set"
        case "pasteboard":
            // What the app last copied. Under the driver the app copies to a clipboard of its own.
            return NSPasteboard.general.string(forType: .string) ?? ""
        case "value":
            return try value(of: try find(target, index: index))
        case "menu":
            return try menu(command["path"] as? [String] ?? [])
        case "grid":
            return try describeGrid(rows: command["count"] as? Int ?? 5)
        case "hover":
            // The pointer over a cell of the grid, or away from it.
            let table = try gridTable()
            guard let row = command["row"] as? Int, let column = command["column"] as? Int, let window = table.window else {
                CellPeek.drivenPointer = .zero
                return "pointer away"
            }
            let place = NSPoint(x: table.frameOfCell(atColumn: column, row: row).minX + 20, y: table.frameOfCell(atColumn: column, row: row).midY)
            CellPeek.drivenPointer = window.convertPoint(toScreen: table.convert(place, to: nil))
            (table as? GridTableView)?.peek?.moved(to: place)
            return "pointer over row \(row), column \(column)"
        case "cell":
            // A click on a cell; with a path, a right-click that picks that menu item.
            let path = command["path"] as? [String] ?? []
            let table = try gridTable()
            let row = command["row"] as? Int ?? 0
            let column = command["column"] as? Int ?? 0
            guard row < table.numberOfRows, column < table.numberOfColumns else {
                throw Failure(description: "the grid has \(table.numberOfRows) rows and \(table.numberOfColumns) columns")
            }
            table.scrollRowToVisible(row)
            table.scrollColumnToVisible(column)
            if command["follow"] as? Bool == true {
                // The arrow of a foreign key cell.
                guard let cell = table.view(atColumn: column, row: row, makeIfNecessary: true) as? GridCellView,
                      let follow = cell.follow, !follow.isHidden
                else { throw Failure(description: "that cell has no foreign key arrow") }
                follow.performClick(nil)
                return "followed the foreign key"
            }
            let rect = table.frameOfCell(atColumn: column, row: row)
            if !path.isEmpty {
                pendingMenuPath = path
                lastMenuResult = "the menu did not open"
            }
            return try press(
                in: table, at: NSPoint(x: rect.midX, y: rect.midY), right: !path.isEmpty,
                modifiers: try flags(command["modifiers"] as? [String] ?? []), count: command["count"] as? Int ?? 1
            )
        case "complete":
            // Lists what the editor suggests at the caret (the open list, or what Esc would show); with a number, picks that one.
            guard let view = (Self.keyWindow ?? NSApp.keyWindow)?.firstResponder as? EditorTextView, let coordinator = view.coordinator else {
                throw Failure(description: "no SQL editor has the keyboard")
            }
            let open = coordinator.popup.isVisible
            let items = open ? coordinator.popup.items : coordinator.suggestions(forced: true)?.items ?? []
            if let pick = command["index"] as? Int {
                guard items.indices.contains(pick) else { throw Failure(description: "there are \(items.count) suggestions") }
                coordinator.accept(items[pick])
                return "accepted \(items[pick])"
            }
            let list = items.isEmpty ? "no suggestions" : items.prefix(12).joined(separator: " | ") + (items.count > 12 ? " | ... \(items.count) in all" : "")
            return "\(open ? "list open, picked \(coordinator.popup.selected ?? "-")" : "list closed"): \(list)"
        case "caret":
            // Puts the caret (or a selection) in the text view that has the keyboard.
            guard let view = (Self.keyWindow ?? NSApp.keyWindow)?.firstResponder as? NSTextView else {
                throw Failure(description: "no text view has the keyboard")
            }
            let length = (view.string as NSString).length
            let location = min(command["index"] as? Int ?? 0, length)
            let range = NSRange(location: location, length: min(command["count"] as? Int ?? 0, length - location))
            view.setSelectedRange(range)
            return "caret at \(range.location), \(range.length) selected of \(length)"
        case "header":
            let path = command["path"] as? [String] ?? []
            let table = try gridTable()
            guard let header = table.headerView,
                  let column = table.tableColumns.firstIndex(where: { $0.title == target })
            else { throw Failure(description: "no column \"\(target)\"; there are: \(try gridTable().tableColumns.map(\.title))") }
            table.scrollColumnToVisible(column)
            let rect = header.headerRect(ofColumn: column)
            if !path.isEmpty {
                pendingMenuPath = path
                lastMenuResult = "the menu did not open"
            }
            return try press(in: header, at: NSPoint(x: rect.midX, y: rect.midY), right: !path.isEmpty, modifiers: [], count: 1)
        case "close":
            guard let window = NSApp.windows.last(where: { $0.isVisible && ($0.title == target || target.isEmpty) }) else {
                throw Failure(description: "no window titled \"\(target)\"")
            }
            window.performClose(nil)
            return "closed \(window.title)"
        case "alert":
            return try answerAlert(target)
        case "open":
            // As if another app or Finder asked to open this link or file.
            guard let url = target.hasPrefix("/") ? URL(fileURLWithPath: target) : URL(string: target) else { throw Failure(description: "not a URL") }
            NSApp.delegate?.application?(NSApp, open: [url])
            return "asked to open it"
        default:
            throw Failure(description: "unknown op \"\(op)\"; use tree, windows, click, type, key, choose, context, menuresult, toolbar, slide, scroll, value, pasteboard, menu, grid, cell, header, close or alert")
        }
    }

    // MARK: What is on screen

    struct Element {
        let object: NSAccessibilityProtocol
        let window: NSWindow
        let role: String
        let identifier: String
        let label: String
        let value: String
        let frame: NSRect
        let enabled: Bool
        let depth: Int

        var line: String {
            var text = String(repeating: "  ", count: depth) + role.replacingOccurrences(of: "AX", with: "")
            if !identifier.isEmpty { text += " #\(identifier)" }
            if !label.isEmpty { text += " \"\(label)\"" }
            if !value.isEmpty { text += " = \"\(value)\"" }
            if !enabled { text += " (disabled)" }
            return text
        }
    }

    /// The named controls (see `uiID`), each with where it is.
    private func markers() -> [Element] {
        UIMarker.MarkerView.all.allObjects.compactMap { view in
            guard let window = view.window, let frame = view.screenFrame else { return nil }
            return Element(
                object: view, window: window, role: "Control", identifier: view.markerID, label: "", value: view.markerText,
                frame: frame, enabled: true, depth: 1
            )
        }.sorted { ($0.window.windowNumber, -$0.frame.maxY, $0.frame.minX) < ($1.window.windowNumber, -$1.frame.maxY, $1.frame.minX) }
    }

    /// Every element of every visible window, front window last.
    private func elements() -> [Element] {
        var result: [Element] = markers()
        for window in NSApp.windows where window.isVisible && window.contentView != nil {
            result.append(Element(
                object: window, window: window, role: "Window", identifier: "",
                label: window.title + (window.sheetParent != nil ? " (sheet)" : ""), value: "",
                frame: window.frame, enabled: true, depth: 0
            ))
            walk(window.contentView as Any, window: window, depth: 1, into: &result)
            // Popovers and sheets are windows of their own and are listed by the loop.
        }
        return result
    }

    private func walk(_ any: Any, window: NSWindow, depth: Int, into result: inout [Element]) {
        guard depth < 40, let object = any as? NSAccessibilityProtocol else { return }
        let role = object.accessibilityRole()?.rawValue ?? ""
        let identifier = object.accessibilityIdentifier() ?? ""
        var label = object.accessibilityLabel() ?? ""
        if label.isEmpty { label = object.accessibilityTitle() ?? "" }
        let rawValue = object.accessibilityValue()
        var value = ""
        if let text = rawValue as? String {
            value = text
        } else if let number = rawValue as? NSNumber {
            value = number.stringValue
        }
        if label.isEmpty, role == NSAccessibility.Role.staticText.rawValue {
            label = value
            value = ""
        }
        if role == NSAccessibility.Role.textField.rawValue, label.isEmpty {
            label = object.accessibilityPlaceholderValue() ?? ""
        }
        let interesting = !identifier.isEmpty || !label.isEmpty || !value.isEmpty
            || [NSAccessibility.Role.button, .textField, .popUpButton, .checkBox, .slider, .row, .menuButton, .radioButton]
                .map(\.rawValue).contains(role)
        var nextDepth = depth
        if interesting, object.isAccessibilityElement() || !identifier.isEmpty || role == NSAccessibility.Role.row.rawValue {
            result.append(Element(
                object: object, window: window, role: role, identifier: identifier, label: label,
                value: String(value.prefix(120)), frame: object.accessibilityFrame(),
                // A text view is not a control and reports itself as not enabled; it is usable when it can be edited.
                enabled: (object as? NSTextView).map { $0.isEditable || $0.isSelectable } ?? object.isAccessibilityEnabled(), depth: depth
            ))
            nextDepth += 1
        }
        for child in object.accessibilityChildren() ?? [] {
            walk(child, window: window, depth: nextDepth, into: &result)
        }
    }

    /// Finds an element by identifier, else by exact label, else by part of the label.
    /// Elements of the frontmost sheet or window win when several match.
    private func find(_ target: String, index: Int) throws -> Element {
        let all = elements().filter { $0.role != "Window" }
        let matches = [
            all.filter { $0.identifier == target },
            all.filter { $0.label == target },
            all.filter { $0.label.localizedCaseInsensitiveContains(target) },
        ].first { !$0.isEmpty } ?? []
        guard !matches.isEmpty else {
            throw Failure(description: "nothing on screen matches \"\(target)\"")
        }
        guard matches.indices.contains(index) else {
            throw Failure(description: "\"\(target)\" matches \(matches.count) elements; index \(index) is out of range")
        }
        return matches[index]
    }

    // MARK: Mouse

    private func click(_ element: Element, count: Int, right: Bool, modifiers: NSEvent.ModifierFlags = [], at place: NSPoint? = nil) throws -> String {
        guard element.enabled else { throw Failure(description: "\(element.line.trimmingCharacters(in: .whitespaces)) is disabled") }
        let window = element.window
        // A click gives its window the keyboard, as it does for a person.
        focus(window)
        let centre = place ?? NSPoint(x: element.frame.midX, y: element.frame.midY)
        let point = window.convertPoint(fromScreen: centre)
        let down: NSEvent.EventType = right ? .rightMouseDown : .leftMouseDown
        let up: NSEvent.EventType = right ? .rightMouseUp : .leftMouseUp
        for click in 1...max(1, count) {
            for type in [down, up] {
                guard let event = NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: click, pressure: type == down ? 1 : 0
                ) else { continue }
                // Posted, not sent: a control's own tracking loop takes the "up" from the queue.
                NSApp.postEvent(Self.withRightButton(event), atStart: false)
            }
        }
        return "clicked \(element.line.trimmingCharacters(in: .whitespaces))"
    }

    /// Presses at the first point of the front window, moves over the others and lets go at the last one.
    /// Points are "x,y" from the window's top left corner, as in a screenshot; one point is a click.
    /// `holds` keeps the button down at the end, and `goesOn` starts with the button down already.
    private func drag(_ points: [String], modifiers: NSEvent.ModifierFlags, goesOn: Bool, holds: Bool) throws -> String {
        guard let window = NSApp.keyWindow ?? NSApp.windows.first(where: \.isVisible) else { throw Failure(description: "no window is open") }
        let places = points.compactMap { text -> NSPoint? in
            let parts = text.split(separator: ",").compactMap { Double($0) }
            return parts.count == 2 ? NSPoint(x: parts[0], y: window.frame.height - parts[1]) : nil
        }
        guard let first = places.first, let last = places.last, places.count == points.count else { throw Failure(description: "give points as x,y") }
        if !goesOn { focus(window) }
        var steps: [(NSEvent.EventType, NSPoint)] = goesOn ? [(.leftMouseDragged, first)] : [(.leftMouseDown, first)]
        steps += places.dropFirst().map { (.leftMouseDragged, $0) }
        if !holds { steps.append((.leftMouseUp, last)) }
        for (type, place) in steps {
            guard let event = NSEvent.mouseEvent(
                with: type, location: place, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1
            ) else { continue }
            NSApp.postEvent(event, atStart: false)
        }
        return "dragged over \(places.count) points"
    }

    /// `NSEvent.mouseEvent` makes right-button events with the left button's number, and SwiftUI's
    /// lists read the number (they took such a right-click for a click). This puts the number right.
    private static func withRightButton(_ event: NSEvent) -> NSEvent {
        guard event.type == .rightMouseDown || event.type == .rightMouseUp, let cg = event.cgEvent else { return event }
        cg.setIntegerValueField(.mouseEventButtonNumber, value: 1)
        return NSEvent(cgEvent: cg) ?? event
    }

    /// Turns the scroll wheel over an element; a positive number scrolls down.
    private func scroll(_ element: Element, lines: Int) throws -> String {
        let window = element.window
        guard let cg = CGEvent(
            scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: Int32(-lines), wheel2: 0, wheel3: 0
        ) else { throw Failure(description: "could not make a scroll event") }
        // Quartz counts from the top of the main screen, AppKit from the bottom.
        let top = NSScreen.screens.first?.frame.height ?? 0
        cg.location = CGPoint(x: element.frame.midX, y: top - element.frame.midY)
        guard let event = NSEvent(cgEvent: cg) else { throw Failure(description: "could not make a scroll event") }
        var target: NSView? = window.contentView?.hitTest(window.convertPoint(fromScreen: NSPoint(x: element.frame.midX, y: element.frame.midY)))
        while let view = target, !(view is NSScrollView) {
            target = view.superview
        }
        guard let scrollView = target as? NSScrollView else { throw Failure(description: "nothing there scrolls") }
        scrollView.scrollWheel(with: event)
        return "scrolled \(lines) lines"
    }

    /// What a control shows: a text field's text, a popup's chosen item, a switch's state.
    private func value(of element: Element) throws -> String {
        let window = element.window
        let point = window.convertPoint(fromScreen: NSPoint(x: element.frame.midX, y: element.frame.midY))
        var view = window.contentView?.hitTest(point)
        while let current = view {
            if current is NSSecureTextField { return "(hidden)" }
            if let editor = current as? NSTextView, let field = editor.delegate as? NSTextField {
                return field is NSSecureTextField ? "(hidden)" : field.stringValue
            }
            if let field = current as? NSTextField { return field.stringValue }
            if let popup = current as? NSPopUpButton { return popup.titleOfSelectedItem ?? "" }
            if let button = current as? NSButton { return button.state == .on ? "on" : "off" }
            if let control = current as? NSControl { return control.stringValue }
            view = current.superview
        }
        return element.value
    }

    // MARK: Keyboard

    private func type(_ text: String, into element: Element?) throws -> String {
        if let element {
            _ = try click(element, count: 1, right: false)
            // The click is in the event queue; type once it has been handled.
            DispatchQueue.main.async { [weak self] in
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { self?.insert(text, replacing: true, in: element.window) }
            }
            return "typing into \(element.line.trimmingCharacters(in: .whitespaces))"
        }
        guard insert(text, replacing: false, in: NSApp.keyWindow ?? NSApp.windows.last(where: { $0.isVisible && $0.firstResponder is NSTextView })) else { throw Failure(description: "no text field has the keyboard") }
        return "typed"
    }

    @discardableResult
    private func insert(_ text: String, replacing: Bool, in window: NSWindow?) -> Bool {
        guard let editor = window?.firstResponder as? NSTextView else { return false }
        if replacing {
            editor.selectAll(nil)
        }
        editor.insertText(text, replacementRange: editor.selectedRange())
        return true
    }

    private typealias KeyCode = (code: UInt16, characters: String)
    private static let namedKeys: [String: KeyCode] = [
        "return": (36, "\r"), "tab": (48, "\t"), "space": (49, " "), "delete": (51, "\u{7F}"),
        "escape": (53, "\u{1B}"), "left": (123, "\u{F702}"), "right": (124, "\u{F703}"),
        "down": (125, "\u{F701}"), "up": (126, "\u{F700}"),
    ]
    /// The US layout's virtual key codes.
    private static let letterKeys: [(String, UInt16)] = [
        ("a", 0), ("s", 1), ("d", 2), ("f", 3), ("h", 4), ("g", 5), ("z", 6), ("x", 7), ("c", 8), ("v", 9),
        ("b", 11), ("q", 12), ("w", 13), ("e", 14), ("r", 15), ("y", 16), ("t", 17), ("1", 18), ("2", 19),
        ("3", 20), ("4", 21), ("6", 22), ("5", 23), ("=", 24), ("9", 25), ("7", 26), ("-", 27), ("8", 28),
        ("0", 29), ("]", 30), ("o", 31), ("u", 32), ("[", 33), ("i", 34), ("p", 35), ("l", 37), ("j", 38),
        ("k", 40), (",", 43), ("/", 44), ("n", 45), ("m", 46), (".", 47), ("`", 50), ("\\", 42),
    ]
    private static let keyCodes: [String: KeyCode] = {
        var all = namedKeys
        for (letter, code) in letterKeys { all[letter] = (code, letter) }
        return all
    }()

    nonisolated(unsafe) private static var keyTrace = ""

    private func key(_ name: String, modifiers: [String]) throws -> String {
        guard let key = Self.keyCodes[name.lowercased()] else {
            throw Failure(description: "unknown key \"\(name)\"; known: \(Self.keyCodes.keys.sorted().joined(separator: ", "))")
        }
        // A sheet or a newly opened window takes the keyboard, as it does for a person.
        let visible = NSApp.windows.filter { $0.isVisible && $0.canBecomeKey }
        let front = visible.first { $0.sheetParent != nil } ?? visible.max { $0.orderedIndex > $1.orderedIndex }
        guard let window = (Self.keyWindow.flatMap { $0.isVisible && $0.attachedSheet == nil ? $0 : nil }) ?? front else {
            throw Failure(description: "no window to send the key to")
        }
        focus(window)
        var flags: NSEvent.ModifierFlags = []
        for modifier in modifiers {
            switch modifier.lowercased() {
            case "cmd", "command": flags.insert(.command)
            case "shift": flags.insert(.shift)
            case "alt", "option": flags.insert(.option)
            case "ctrl", "control": flags.insert(.control)
            default: throw Failure(description: "unknown modifier \"\(modifier)\"")
            }
        }
        // The app is in the background and has no key window there, so the key is
        // handed over the way the app itself would: shortcuts first, then the window.
        // As the keyboard reports it: with Shift held, the letter "ignoring modifiers" is the capital.
        // A menu names the Delete key as backspace, and AppKit matches the two when the key comes from the keyboard.
        let plain = key.code == 51 && flags.contains(.command) ? "\u{8}" : key.characters
        // With Shift a sign key reports the sign above it (US layout): ⇧] is "}".
        let signs = ["]": "}", "[": "{", ",": "<", ".": ">", "/": "?", "=": "+", "-": "_", "`": "~", "\\": "|"]
        let shifted = flags.contains(.shift) ? (signs[plain] ?? plain.uppercased()) : plain
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: flags.contains(.command) && signs[plain] == nil ? plain : shifted,
                charactersIgnoringModifiers: shifted, isARepeat: false, keyCode: key.code
            ) else { continue }
            DispatchQueue.main.async {
                // A drag hears of Esc before any window does.
                if StripDrag.current != nil { return NSApp.sendEvent(event) }
                // A plain letter, digit or sign is typed text: AppKit gives it to the view that has the keyboard,
                // and does not ask the menus first (or the system's Globe-E item would take every "e").
                let typesText = flags.intersection([.command, .control]).isEmpty && key.characters.count == 1
                    && key.characters.unicodeScalars.allSatisfy { $0.value > 32 && $0.value < 127 || $0 == " " && window.firstResponder is NSTextView }
                if type == .keyDown, !typesText {
                    if window.performKeyEquivalent(with: event) { Self.keyTrace = "window took \(name)"; return }
                    if NSApp.mainMenu?.performKeyEquivalent(with: event) == true { Self.keyTrace = "menu took \(name)"; return }
                }
                if type == .keyDown {
                    Self.keyTrace = "sent \(name), responder \(window.firstResponder.map { String(describing: Swift.type(of: $0)) } ?? "-")"
                }
                window.sendEvent(event)
            }
        }
        return "pressed \(modifiers.joined(separator: "+"))\(modifiers.isEmpty ? "" : "+")\(name)"
    }

    /// Clicks a slider's track at a part of its length (0 is the left end, 1 the
    /// right end); the knob jumps there, as it does for a person's click.
    private func slide(_ element: Element, to part: Double) throws -> String {
        guard (0...1).contains(part) else { throw Failure(description: "give a part of the length from 0 to 1") }
        // The knob's centre cannot reach the very ends of the track.
        let inset = min(10, element.frame.width / 4)
        var spot = element
        let x = element.frame.minX + inset + (element.frame.width - 2 * inset) * part
        spot = Element(
            object: element.object, window: element.window, role: element.role, identifier: element.identifier,
            label: element.label, value: element.value,
            frame: NSRect(x: x - 1, y: element.frame.minY, width: 2, height: element.frame.height),
            enabled: element.enabled, depth: element.depth
        )
        _ = try click(spot, count: 1, right: false)
        return "clicked the track at \(Int((part * 100).rounded()))% of its length"
    }

    // MARK: Toolbar

    /// The toolbar items of the visible windows, groups opened up into their parts.
    private func toolbarItems() -> [(window: NSWindow, item: NSToolbarItem)] {
        NSApp.windows.filter(\.isVisible).flatMap { window in
            (window.toolbar?.items ?? []).flatMap { item -> [NSToolbarItem] in
                (item as? NSToolbarItemGroup)?.subitems ?? [item]
            }.map { (window, $0) }
        }
    }

    /// Presses a toolbar button, found by its label. With no label: lists the buttons.
    private func toolbar(_ label: String, pick: String = "") throws -> Any {
        let all = toolbarItems().filter { !$0.item.label.isEmpty }
        if label.isEmpty {
            return all.map { entry in
                entry.item.validate()
                return "\(entry.item.label)\(entry.item.isEnabled ? "" : " (disabled)")"
            }
        }
        guard let entry = all.last(where: { $0.item.label == label }) else {
            throw Failure(description: "no toolbar button \"\(label)\"; there are: \(all.map(\.item.label))")
        }
        entry.item.validate()
        guard entry.item.isEnabled else { throw Failure(description: "\"\(label)\" is disabled") }
        focus(entry.window)
        if let menuItem = entry.item as? NSMenuToolbarItem, !pick.isEmpty {
            // A menu button: picks the entry with that title.
            guard let wanted = menuItem.menu.items.first(where: { $0.title == pick }), let action = wanted.action else {
                throw Failure(description: "\"\(label)\" has no entry \"\(pick)\"; it has: \(menuItem.menu.items.map(\.title))")
            }
            guard NSApp.sendAction(action, to: wanted.target, from: wanted) else {
                throw Failure(description: "nothing took the action of \"\(pick)\"")
            }
            return "chose \(pick)"
        }
        if let menuItem = entry.item as? NSMenuToolbarItem {
            menuItem.menu.update()
            return menuItem.menu.items.map { "\($0.title)\($0.state == .on ? " ✓" : "")" }
        }
        guard let action = entry.item.action else { throw Failure(description: "\"\(label)\" has no action") }
        // Sent from the window's first responder, as a click on the button is.
        let target = entry.item.target ?? NSApp.target(forAction: action, to: nil, from: entry.item)
        guard NSApp.sendAction(action, to: target, from: entry.item) else {
            throw Failure(description: "nothing took the action of \"\(label)\"")
        }
        return "pressed \(label)"
    }

    // MARK: Open menus (popups and context menus)

    /// The item to pick from the next menu that opens; empty when none is wanted.
    private var pendingMenuPath: [String] = []
    private var lastMenuResult = ""

    private static func listing(_ menu: NSMenu, _ path: String) -> [String] {
        menu.delegate?.menuNeedsUpdate?(menu)
        var lines: [String] = []
        for item in menu.items {
            if item.isSeparatorItem { lines.append(path + "---"); continue }
            var key = ""
            if !item.keyEquivalent.isEmpty {
                let flags = item.keyEquivalentModifierMask
                key = (flags.contains(.control) ? "⌃" : "") + (flags.contains(.option) ? "⌥" : "") + (flags.contains(.shift) ? "⇧" : "")
                    + (flags.contains(.command) ? "⌘" : "") + item.keyEquivalent.uppercased()
            }
            lines.append("\(path)\(item.title)\t\(key)\t\(item.isEnabled ? "on" : "off")")
            if let sub = item.submenu { lines += listing(sub, path + item.title + " > ") }
        }
        return lines
    }

    /// A menu opened. While it is open the app handles nothing else, so the wanted
    /// item is picked right here: the menu is closed and the item's action is run.
    private func menuOpened(_ menu: NSMenu?) {
        guard let menu else { return }
        guard !pendingMenuPath.isEmpty else {
            // Nobody asked for an item: never leave a menu open, it would block the app.
            menu.cancelTracking()
            return
        }
        let path = pendingMenuPath
        pendingMenuPath = []
        var current = menu
        var found: (NSMenu, Int)?
        for (position, title) in path.enumerated() {
            current.update()
            guard let index = current.items.firstIndex(where: { $0.title == title }) else {
                if title == "?" {
                    // "?" lists the menu as it is: separators, shortcuts, greyed items, submenus.
                    lastMenuResult = Self.listing(current, "").joined(separator: "\n")
                    current.cancelTrackingWithoutAnimation()
                    return
                }
                lastMenuResult = "no item \"\(title)\"; the menu has: \(current.items.map(\.title).filter { !$0.isEmpty })"
                menu.cancelTracking()
                return
            }
            let item = current.items[index]
            if position == path.count - 1 {
                guard item.isEnabled else {
                    lastMenuResult = "\"\(title)\" is disabled"
                    menu.cancelTracking()
                    return
                }
                found = (current, index)
            } else if let submenu = item.submenu {
                current = submenu
            } else {
                lastMenuResult = "\"\(title)\" has no submenu"
                menu.cancelTracking()
                return
            }
        }
        menu.cancelTracking()
        if let (owner, index) = found {
            lastMenuResult = "chose \(path.joined(separator: " > "))"
            // After the menu has closed and its tracking loop has ended.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { owner.performActionForItem(at: index) }
        }
    }

    // MARK: The data grid

    /// The grid of the window in front.
    private func gridTable() throws -> NSTableView {
        func search(_ view: NSView) -> NSTableView? {
            if let table = view as? NSTableView, table.accessibilityIdentifier() == "grid.table", !table.isHiddenOrHasHiddenAncestor {
                return table
            }
            for child in view.subviews {
                if let found = search(child) { return found }
            }
            return nil
        }
        let windows = NSApp.windows.filter { $0.isVisible }.sorted { $0.orderedIndex < $1.orderedIndex }
        for window in windows {
            if let content = window.contentView, let table = search(content) { return table }
        }
        throw Failure(description: "no data grid is on screen")
    }

    /// The grid as text: its columns with their order marks, the selection, and the first rows.
    private func describeGrid(rows: Int) throws -> [String] {
        let table = try gridTable()
        let columns = table.tableColumns.map { column -> String in
            let mark = table.indicatorImage(in: column).map { $0.name() == "NSDescendingSortIndicator" ? " ▼" : " ▲" } ?? ""
            return column.title + mark
        }
        var lines = [
            "columns: " + columns.joined(separator: " | "),
            "rows: \(table.numberOfRows), selected: \(table.selectedRowIndexes.map { String($0) }.joined(separator: ","))",
        ]
        for row in 0..<min(rows, table.numberOfRows) {
            let cells = (0..<table.numberOfColumns).map { column -> String in
                let view = table.view(atColumn: column, row: row, makeIfNecessary: true) as? NSTableCellView
                return view?.textField?.stringValue ?? "?"
            }
            lines.append("\(row): " + cells.joined(separator: " | "))
        }
        return lines
    }

    private func flags(_ modifiers: [String]) throws -> NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        for modifier in modifiers {
            switch modifier.lowercased() {
            case "cmd", "command": flags.insert(.command)
            case "shift": flags.insert(.shift)
            case "alt", "option": flags.insert(.option)
            case "ctrl", "control": flags.insert(.control)
            default: throw Failure(description: "unknown modifier \"\(modifier)\"")
            }
        }
        return flags
    }

    /// A mouse press and release at a point of a view.
    private func press(in view: NSView, at point: NSPoint, right: Bool, modifiers: NSEvent.ModifierFlags, count: Int) throws -> String {
        guard let window = view.window else { throw Failure(description: "the grid is not in a window") }
        focus(window)
        let place = view.convert(point, to: nil)
        let down: NSEvent.EventType = right ? .rightMouseDown : .leftMouseDown
        let up: NSEvent.EventType = right ? .rightMouseUp : .leftMouseUp
        for click in 1...max(1, count) {
            for type in [down, up] {
                guard let event = NSEvent.mouseEvent(
                    with: type, location: place, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: click, pressure: type == down ? 1 : 0
                ) else { continue }
                NSApp.postEvent(Self.withRightButton(event), atStart: false)
            }
        }
        return "pressed at \(Int(place.x)),\(Int(place.y))"
    }

    // MARK: Popups, menus, alerts

    /// Runs a menu bar item by its path, for example ["File", "New Connection..."].
    private func menu(_ path: [String]) throws -> String {
        guard !path.isEmpty, var menu = NSApp.mainMenu else { throw Failure(description: "give the menu path") }
        for (position, title) in path.enumerated() {
            // A menu that fills itself when it opens does so here too.
            menu.delegate?.menuNeedsUpdate?(menu)
            guard let item = menu.items.first(where: { $0.title == title }) else {
                throw Failure(description: "no menu item \"\(title)\"; there are: \(menu.items.map(\.title).filter { !$0.isEmpty })")
            }
            if position == path.count - 1 {
                // Back from a sheet, the window takes the keyboard again first, as for a person.
                let visible = NSApp.windows.filter { $0.isVisible && $0.canBecomeKey }
                let front = visible.first { $0.sheetParent != nil } ?? visible.max { $0.orderedIndex > $1.orderedIndex }
                if let window = (Self.keyWindow.flatMap { $0.isVisible && $0.attachedSheet == nil ? $0 : nil }) ?? front { focus(window) }
                guard item.submenu == nil else { throw Failure(description: "\"\(title)\" is a submenu; name one of: \(item.submenu?.items.map(\.title).filter { !$0.isEmpty } ?? [])") }
                menu.update()
                guard item.isEnabled else { throw Failure(description: "\"\(title)\" is disabled") }
                guard let action = item.action else { throw Failure(description: "\"\(title)\" has no action") }
                NSApp.sendAction(action, to: item.target, from: item)
                return "ran \(path.joined(separator: " > "))"
            }
            guard let submenu = item.submenu else { throw Failure(description: "\"\(title)\" has no submenu") }
            menu = submenu
        }
        return ""
    }

    /// Presses a button of the alert that is up, by its title.
    private func answerAlert(_ title: String) throws -> String {
        for window in NSApp.windows.reversed() where window.isVisible {
            var buttons: [NSButton] = []
            collectButtons(window.contentView, into: &buttons)
            let isAlert = window.sheetParent != nil || window.className.contains("Alert") || window is NSPanel
            if isAlert, let button = buttons.first(where: { $0.title == title }) {
                button.performClick(nil)
                return "pressed \(title)"
            }
        }
        throw Failure(description: "no alert with a button \"\(title)\"")
    }

    private func collectButtons(_ view: NSView?, into buttons: inout [NSButton]) {
        guard let view else { return }
        if let button = view as? NSButton {
            buttons.append(button)
        }
        for child in view.subviews {
            collectButtons(child, into: &buttons)
        }
    }
}
#endif

#if DEBUG
extension NSWindow {
    @objc fileprivate func debugDriver_isKeyWindow() -> Bool {
        // The two methods are exchanged, so this call runs AppKit's own.
        DebugDriver.keyWindow == nil ? debugDriver_isKeyWindow() : DebugDriver.keyWindow === self
    }
}

extension NSPasteboard {
    private nonisolated(unsafe) static let debugDriver_own = NSPasteboard(name: NSPasteboard.Name("TableGlassDebugDriver"))
    @objc fileprivate class var debugDriver_general: NSPasteboard { debugDriver_own }
}

extension NSApplication {
    @objc fileprivate func debugDriver_keyWindow() -> NSWindow? {
        DebugDriver.keyWindow ?? debugDriver_keyWindow()
    }

    @objc fileprivate func debugDriver_isActive() -> Bool {
        DebugDriver.keyWindow == nil ? debugDriver_isActive() : true
    }
}
#endif
