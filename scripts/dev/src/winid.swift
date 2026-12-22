// Prints "<windowID> <x> <y> <width> <height>" for each normal on-screen window of the named app.
import CoreGraphics
import Foundation
let owner = CommandLine.arguments.dropFirst().first ?? "TableGlass"
let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
for w in list where (w[kCGWindowOwnerName as String] as? String) == owner {
    let b = w[kCGWindowBounds as String] as? [String: Any] ?? [:]
    let layer = (w[kCGWindowLayer as String] as? Int) ?? -1
    guard layer == 0 || layer == 3 else { continue }   // normal or floating
    func n(_ k: String) -> Int { Int((b[k] as? Double) ?? Double((b[k] as? Int) ?? 0)) }
    guard n("Width") > 100 else { continue }
    print("\(w[kCGWindowNumber as String] ?? 0) \(n("X")) \(n("Y")) \(n("Width")) \(n("Height"))")
}
