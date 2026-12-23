import ApplicationServices
import AppKit
// axmove <process> <window title prefix> <x> <y>
// Moves the one window whose title starts with the prefix (to park a test window beyond the display, out of the way).
let args = CommandLine.arguments
guard args.count >= 5, let x = Double(args[3]), let y = Double(args[4]),
      let app = NSWorkspace.shared.runningApplications.first(where: { $0.localizedName == args[1] }) else { print("usage or not running"); exit(1) }
let root = AXUIElementCreateApplication(app.processIdentifier)
func attr(_ e: AXUIElement, _ a: String) -> AnyObject? { var v: AnyObject?; return AXUIElementCopyAttributeValue(e, a as CFString, &v) == .success ? v : nil }
let windows = ((attr(root, kAXWindowsAttribute) as? [AXUIElement]) ?? []).filter { (attr($0, kAXTitleAttribute) as? String ?? "").hasPrefix(args[2]) }
guard windows.count == 1 else { print("refused: \(windows.count) windows match \"\(args[2])\""); exit(2) }
var point = CGPoint(x: x, y: y)
let result = AXUIElementSetAttributeValue(windows[0], kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &point)!)
var now = CGPoint.zero
if let value = attr(windows[0], kAXPositionAttribute) { AXValueGetValue(value as! AXValue, .cgPoint, &now) }
print(result == .success ? "moved to \(Int(now.x)),\(Int(now.y))" : "not moved (\(result.rawValue))")
