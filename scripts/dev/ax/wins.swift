import ApplicationServices
import AppKit
// wins <process>: each window's title, main, focused, position and size
let name = CommandLine.arguments[1]
guard let app = NSWorkspace.shared.runningApplications.first(where: { $0.localizedName == name }) else { print("not running"); exit(1) }
let root = AXUIElementCreateApplication(app.processIdentifier)
func attr(_ e: AXUIElement, _ a: String) -> AnyObject? { var v: AnyObject?; return AXUIElementCopyAttributeValue(e, a as CFString, &v) == .success ? v : nil }
for w in (attr(root, kAXWindowsAttribute) as? [AXUIElement]) ?? [] {
    print("\(attr(w, kAXTitleAttribute) as? String ?? "")\tmain=\(attr(w, kAXMainAttribute) as? Bool ?? false)\tsubrole=\(attr(w, kAXSubroleAttribute) as? String ?? "")")
}
print("frontmost app: \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "")")
