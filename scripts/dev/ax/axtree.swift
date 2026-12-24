import ApplicationServices
import AppKit
// axtree <process> <window title prefix> [max depth]: the accessibility tree of one window, read only
let args = CommandLine.arguments
guard let app = NSWorkspace.shared.runningApplications.first(where: { $0.localizedName == args[1] }) else { print("not running"); exit(1) }
let root = AXUIElementCreateApplication(app.processIdentifier)
func attr(_ e: AXUIElement, _ a: String) -> AnyObject? { var v: AnyObject?; return AXUIElementCopyAttributeValue(e, a as CFString, &v) == .success ? v : nil }
let maxDepth = args.count > 3 ? Int(args[3]) ?? 12 : 12
var lines = 0
func walk(_ e: AXUIElement, _ depth: Int) {
    guard depth <= maxDepth, lines < 4000 else { return }
    let role = attr(e, kAXRoleAttribute) as? String ?? "?"
    var parts = [String(repeating: " ", count: depth) + role.replacingOccurrences(of: "AX", with: "")]
    for (label, key) in [("t", kAXTitleAttribute), ("d", kAXDescriptionAttribute), ("id", kAXIdentifierAttribute), ("help", kAXHelpAttribute)] {
        if let text = attr(e, key) as? String, !text.isEmpty { parts.append("\(label)=\"\(text.prefix(70))\"") }
    }
    if let value = attr(e, kAXValueAttribute) { let text = "\(value)"; if !text.isEmpty, text.count < 200 { parts.append("v=\"\(text.prefix(70))\"") } }
    if let on = attr(e, kAXEnabledAttribute) as? Bool, !on { parts.append("off") }
    // With AXFRAME=1 in the environment: where the control is on screen (x,y width x height).
    if ProcessInfo.processInfo.environment["AXFRAME"] != nil, let p = attr(e, kAXPositionAttribute), let z = attr(e, kAXSizeAttribute) {
        var point = CGPoint.zero, size = CGSize.zero
        AXValueGetValue(p as! AXValue, .cgPoint, &point); AXValueGetValue(z as! AXValue, .cgSize, &size)
        parts.append("@\(Int(point.x)),\(Int(point.y)) \(Int(size.width))x\(Int(size.height))")
    }
    print(parts.joined(separator: " ")); lines += 1
    var children = (attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? []
    if role == "AXTable" { if children.count > 14, ProcessInfo.processInfo.environment["AXALL"] == nil { print(String(repeating: " ", count: depth + 1) + "… \(children.count) children, first 14 shown"); children = Array(children.prefix(14)) } }
    for child in children { walk(child, depth + 1) }
}
for w in (attr(root, kAXWindowsAttribute) as? [AXUIElement]) ?? [] where (attr(w, kAXTitleAttribute) as? String ?? "").hasPrefix(args[2]) { walk(w, 0) }
