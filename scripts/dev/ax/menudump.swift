import ApplicationServices
import AppKit

// menudump <process name>: every item of the app's menu bar, one per line: path <tab> shortcut <tab> enabled
let name = CommandLine.arguments[1]
guard let app = NSWorkspace.shared.runningApplications.first(where: { $0.localizedName == name }) else { print("not running: \(name)"); exit(1) }
let root = AXUIElementCreateApplication(app.processIdentifier)
func attr(_ e: AXUIElement, _ a: String) -> AnyObject? { var v: AnyObject?; return AXUIElementCopyAttributeValue(e, a as CFString, &v) == .success ? v : nil }
func kids(_ e: AXUIElement) -> [AXUIElement] { (attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? [] }
let glyphs: [Int: String] = [2: "⇥", 3: "⇤", 4: "⌤", 9: "␣", 10: "⌦", 11: "↩", 23: "⌫", 27: "⎋", 28: "⌧", 100: "←", 101: "→", 104: "↑", 106: "↓", 98: "⇞", 107: "⇟", 111: "F1", 112: "F2", 113: "F3", 114: "F4", 115: "F5", 116: "F6", 117: "F7", 118: "F8", 119: "F9", 120: "F10", 121: "F11", 122: "F12"]
let keys: [Int: String] = [36: "↩", 48: "⇥", 49: "␣", 51: "⌫", 53: "⎋", 117: "⌦", 123: "←", 124: "→", 125: "↓", 126: "↑", 122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12", 115: "↖", 119: "↘", 116: "⇞", 121: "⇟"]
func shortcut(_ e: AXUIElement) -> String {
    let char = attr(e, kAXMenuItemCmdCharAttribute) as? String ?? ""
    let glyph = (attr(e, kAXMenuItemCmdGlyphAttribute) as? Int) ?? 0
    let vkey = attr(e, kAXMenuItemCmdVirtualKeyAttribute) as? Int
    let mods = (attr(e, kAXMenuItemCmdModifiersAttribute) as? Int) ?? 0
    var key = char
    if key.isEmpty, glyph != 0 { key = glyphs[glyph] ?? "glyph\(glyph)" }
    if key.isEmpty, let vkey { key = keys[vkey] ?? "key\(vkey)" }
    if key.isEmpty { return "" }
    var out = ""
    if mods & 4 != 0 { out += "⌃" }
    if mods & 2 != 0 { out += "⌥" }
    if mods & 1 != 0 { out += "⇧" }
    if mods & 8 == 0 { out += "⌘" }
    return out + key.uppercased()
}
func walk(_ e: AXUIElement, _ path: String) {
    for item in kids(e) {
        let title = attr(item, kAXTitleAttribute) as? String ?? ""
        let role = attr(item, kAXRoleAttribute) as? String ?? ""
        if role == "AXMenu" { walk(item, path); continue }
        let here = title.isEmpty ? "---" : title
        let full = path.isEmpty ? here : path + " > " + here
        if path.isEmpty && title == "Apple" { continue }
        let enabled = (attr(item, kAXEnabledAttribute) as? Bool) ?? true
        let mark = attr(item, kAXMenuItemMarkCharAttribute) as? String ?? ""
        print("\(full)\t\(shortcut(item))\t\(title.isEmpty ? "" : enabled ? "on" : "off")\(mark.isEmpty ? "" : "\t" + mark)")
        walk(item, full)
    }
}
if let bar = attr(root, kAXMenuBarAttribute) { walk(bar as! AXUIElement, "") }
