import ApplicationServices
import AppKit
// axmenu <process> <window title prefix> <text> [nth]
// Opens the right-click menu of the element that shows <text> inside the one window whose title starts with
// the prefix, prints the menu (path, key, on|off), and closes it again without choosing anything.
let args = CommandLine.arguments
guard args.count >= 4, let app = NSWorkspace.shared.runningApplications.first(where: { $0.localizedName == args[1] }) else { print("usage or not running"); exit(1) }
let root = AXUIElementCreateApplication(app.processIdentifier)
AXUIElementSetMessagingTimeout(root, 1.5)
func attr(_ e: AXUIElement, _ a: String) -> AnyObject? { var v: AnyObject?; return AXUIElementCopyAttributeValue(e, a as CFString, &v) == .success ? v : nil }
func role(_ e: AXUIElement) -> String { attr(e, kAXRoleAttribute) as? String ?? "" }
func kids(_ e: AXUIElement) -> [AXUIElement] { (attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? [] }
let windows = ((attr(root, kAXWindowsAttribute) as? [AXUIElement]) ?? []).filter { (attr($0, kAXTitleAttribute) as? String ?? "").hasPrefix(args[2]) }
guard windows.count == 1 else { print("refused: \(windows.count) windows match \"\(args[2])\""); exit(2) }
func texts(_ e: AXUIElement) -> [String] { [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute].compactMap { attr(e, $0) as? String } }
var hits: [AXUIElement] = []
func collect(_ e: AXUIElement) { if texts(e).contains(args[3]) { hits.append(e) }; for c in kids(e) { collect(c) } }
collect(windows[0])
let nth = args.count > 4 ? Int(args[4]) ?? 0 : 0
guard nth < hits.count else { print("no element shows \"\(args[3])\" (\(hits.count) found)"); exit(3) }
func actions(_ e: AXUIElement) -> [String] { var names: CFArray?; AXUIElementCopyActionNames(e, &names); return (names as? [String]) ?? [] }
// The element itself, or the nearest thing around it that has a menu.
var target: AXUIElement? = hits[nth]
while let t = target, !actions(t).contains(kAXShowMenuAction as String) { target = attr(t, kAXParentAttribute).map { $0 as! AXUIElement } }
guard let target else { print("nothing around \"\(args[3])\" has a menu"); exit(4) }
func findMenu(_ e: AXUIElement, _ depth: Int) -> AXUIElement? {
    if role(e) == "AXMenu" { return e }
    if depth > 12 { return nil }
    for c in kids(e) { if let m = findMenu(c, depth + 1) { return m } }
    return nil
}
// A right-click menu is inside the window or stands on its own under the app; the menu bar is never looked into.
func openMenu() -> AXUIElement? { findMenu(windows[0], 0) ?? kids(root).first { role($0) == "AXMenu" } }
_ = AXUIElementPerformAction(target, kAXShowMenuAction as CFString)
var menu: AXUIElement?
for _ in 0..<15 { Thread.sleep(forTimeInterval: 0.2); menu = openMenu(); if menu != nil { break } }
guard let menu else { print("no menu opened on \(role(target))"); exit(5) }
func dump(_ m: AXUIElement, _ path: String) {
    for item in kids(m) {
        let title = attr(item, kAXTitleAttribute) as? String ?? ""
        if title.isEmpty { print(path + "---"); continue }
        let on = (attr(item, kAXEnabledAttribute) as? Bool ?? true) ? "on" : "off"
        let key = attr(item, kAXMenuItemCmdCharAttribute) as? String ?? ""
        let mods = attr(item, kAXMenuItemCmdModifiersAttribute) as? Int ?? 0
        let mark = attr(item, kAXMenuItemMarkCharAttribute) as? String ?? ""
        var keyText = ""
        if !key.isEmpty { keyText = (mods & 4 != 0 ? "⌃" : "") + (mods & 2 != 0 ? "⌥" : "") + (mods & 1 != 0 ? "⇧" : "") + (mods & 8 == 0 ? "⌘" : "") + key }
        print("\(path)\(title)\t\(keyText)\t\(on)\(mark.isEmpty ? "" : "\t" + mark)")
        for sub in kids(item) where role(sub) == "AXMenu" { dump(sub, path + title + " > ") }
    }
}
dump(menu, "")
_ = AXUIElementPerformAction(menu, kAXCancelAction as CFString)
Thread.sleep(forTimeInterval: 0.4)
if openMenu() != nil {
    // Still open: Escape, sent to this app only.
    for down in [true, false] { CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: down)?.postToPid(app.processIdentifier) }
    Thread.sleep(forTimeInterval: 0.4)
    print(openMenu() == nil ? "(closed with Escape)" : "(MENU STILL OPEN)")
}
