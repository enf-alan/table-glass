import ApplicationServices
import AppKit
// axdo <process> <window title prefix> select-row <text> | press <text>
// Acts only inside the one window whose title starts with the prefix; refuses when that is not exactly one window.
let args = CommandLine.arguments
guard args.count >= 5, let app = NSWorkspace.shared.runningApplications.first(where: { $0.localizedName == args[1] }) else { print("usage or not running"); exit(1) }
let root = AXUIElementCreateApplication(app.processIdentifier)
func attr(_ e: AXUIElement, _ a: String) -> AnyObject? { var v: AnyObject?; return AXUIElementCopyAttributeValue(e, a as CFString, &v) == .success ? v : nil }
let windows = ((attr(root, kAXWindowsAttribute) as? [AXUIElement]) ?? []).filter { (attr($0, kAXTitleAttribute) as? String ?? "").hasPrefix(args[2]) }
guard windows.count == 1 else { print("refused: \(windows.count) windows match \"\(args[2])\""); exit(2) }
func texts(_ e: AXUIElement) -> [String] {
    [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute].compactMap { attr(e, $0) as? String }
}
func find(_ e: AXUIElement, _ test: (AXUIElement) -> Bool) -> AXUIElement? {
    if test(e) { return e }
    for child in (attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? [] { if let hit = find(child, test) { return hit } }
    return nil
}
let wanted = args[4]
switch args[3] {
case "select-row":
    guard let row = find(windows[0], { e in
        (attr(e, kAXRoleAttribute) as? String) == "AXRow" && find(e, { $0 != e && texts($0).contains(wanted) && (attr($0, kAXRoleAttribute) as? String) == "AXStaticText" }) != nil
    }) else { print("no row \"\(wanted)\""); exit(3) }
    let result = AXUIElementSetAttributeValue(row, kAXSelectedAttribute as CFString, kCFBooleanTrue)
    print(result == .success ? "selected \(wanted)" : "failed: \(result.rawValue)")
case "press":
    guard let hit = find(windows[0], { e in texts(e).contains(wanted) && ["AXButton", "AXCheckBox", "AXRadioButton", "AXMenuButton"].contains(attr(e, kAXRoleAttribute) as? String ?? "") }) else { print("no control \"\(wanted)\""); exit(3) }
    let result = AXUIElementPerformAction(hit, kAXPressAction as CFString)
    print(result == .success ? "pressed \(wanted)" : "failed: \(result.rawValue)")
default: print("unknown action")
}
