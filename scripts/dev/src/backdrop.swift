// Shows a striped test backdrop directly behind another window for a few seconds,
// so a screenshot of a see-through window shows a known pattern and nothing private.
// usage: backdrop <x> <y> <w> <h> <windowNumberToSitBelow> <seconds>   (x,y from the top-left)
import AppKit

final class StripeView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let colors: [NSColor] = [.systemRed, .systemYellow, .systemGreen, .systemTeal, .systemBlue, .systemPurple, .white, .black]
        let stripe = bounds.width / CGFloat(colors.count * 2)
        for i in 0..<(colors.count * 2) {
            colors[i % colors.count].setFill()
            NSRect(x: CGFloat(i) * stripe, y: 0, width: stripe, height: bounds.height).fill()
        }
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.boldSystemFont(ofSize: 44), .foregroundColor: NSColor.black, .backgroundColor: NSColor.white]
        var y: CGFloat = 20
        while y < bounds.height {
            ("SHARP TEXT BEHIND THE WINDOW 0123456789" as NSString).draw(at: NSPoint(x: 20, y: y), withAttributes: attrs)
            y += 110
        }
    }
}

let a = CommandLine.arguments
let x = Double(a[1])!, y = Double(a[2])!, w = Double(a[3])!, h = Double(a[4])!
let below = Int(a[5])!, seconds = Double(a[6])!
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let screenHeight = NSScreen.screens[0].frame.height
let frame = NSRect(x: x, y: screenHeight - y - h, width: w, height: h)
let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
window.contentView = StripeView(frame: NSRect(origin: .zero, size: frame.size))
window.ignoresMouseEvents = true
window.level = .floating
window.hasShadow = false
window.order(.below, relativeTo: below)
DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { app.terminate(nil) }
app.run()
