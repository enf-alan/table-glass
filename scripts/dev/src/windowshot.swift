// Takes a picture of one app's window and nothing else on the screen.
//
//   shot <out.png> <appName> [--backdrop]
//
// With --backdrop a striped test window is placed directly behind the app's
// window and included in the picture, to show how see-through the window is.
// Other apps' windows are never captured, whatever is in front or behind.
import AppKit
import ScreenCaptureKit

final class StripeView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let colors: [NSColor] = [.systemRed, .systemYellow, .systemGreen, .systemTeal, .systemBlue, .systemPurple, .white, .black]
        let stripe = bounds.width / CGFloat(colors.count * 2)
        for i in 0..<(colors.count * 2) {
            colors[i % colors.count].setFill()
            NSRect(x: CGFloat(i) * stripe, y: 0, width: stripe, height: bounds.height).fill()
        }
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.boldSystemFont(ofSize: 40), .foregroundColor: NSColor.black, .backgroundColor: NSColor.white,
        ]
        var y: CGFloat = 16
        while y < bounds.height {
            ("SHARP TEXT BEHIND THE WINDOW 0123456789" as NSString).draw(at: NSPoint(x: 16, y: y), withAttributes: attrs)
            y += 100
        }
    }
}

struct Failure: Error, CustomStringConvertible { let description: String }

@MainActor
func findWindow(of appName: String) async throws -> SCWindow {
    // Wait until the window exists and has stopped changing size (it animates open).
    var last: CGRect = .null
    for _ in 0..<40 {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        let candidates = content.windows.filter {
            $0.owningApplication?.applicationName == appName && $0.windowLayer == 0 && $0.frame.width > 100
        }
        if let w = candidates.max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }) {
            if w.frame == last { return w }
            last = w.frame
        }
        try await Task.sleep(for: .milliseconds(250))
    }
    throw Failure(description: "no window of \(appName) found on screen")
}

@MainActor
func run() async throws {
    let args = Array(CommandLine.arguments.dropFirst())
    guard args.count >= 2 else { throw Failure(description: "usage: shot <out.png> <appName> [--backdrop]") }
    let out = URL(fileURLWithPath: args[0])
    let appName = args[1]
    let wantsBackdrop = args.contains("--backdrop")

    let target = try await findWindow(of: appName)
    var included: [SCWindow] = [target]

    var backdrop: NSWindow?
    if wantsBackdrop {
        let screenHeight = NSScreen.screens[0].frame.height
        let f = target.frame
        let frame = NSRect(x: f.minX, y: screenHeight - f.minY - f.height, width: f.width, height: f.height)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = StripeView(frame: NSRect(origin: .zero, size: frame.size))
        window.ignoresMouseEvents = true
        window.hasShadow = false
        window.order(.below, relativeTo: Int(target.windowID))
        backdrop = window
        try await Task.sleep(for: .milliseconds(700))
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        guard let b = content.windows.first(where: { $0.windowID == CGWindowID(window.windowNumber) }) else {
            throw Failure(description: "the backdrop window did not appear")
        }
        included.append(b)
    }

    let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
    guard let display = content.displays.first(where: { $0.frame.intersects(target.frame) }) else {
        throw Failure(description: "the window is not on any display")
    }
    let filter = SCContentFilter(display: display, including: included)
    let config = SCStreamConfiguration()
    let rect = target.frame.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
    let scale = CGFloat(filter.pointPixelScale)
    config.sourceRect = rect
    config.width = Int(rect.width * scale)
    config.height = Int(rect.height * scale)
    config.showsCursor = false
    config.ignoreShadowsDisplay = true
    let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    backdrop?.orderOut(nil)

    guard let dest = CGImageDestinationCreateWithURL(out as CFURL, "public.png" as CFString, 1, nil) else {
        throw Failure(description: "cannot write \(out.path)")
    }
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else { throw Failure(description: "cannot write \(out.path)") }
    print("\(out.lastPathComponent): \(image.width)x\(image.height) px, window \(Int(target.frame.width))x\(Int(target.frame.height))")
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
Task { @MainActor in
    do {
        try await run()
        exit(0)
    } catch {
        FileHandle.standardError.write("shot: \(error)\n".data(using: .utf8)!)
        exit(1)
    }
}
app.run()
