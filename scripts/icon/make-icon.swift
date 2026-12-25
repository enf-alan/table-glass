// Draws the TableGlass icon: a stained glass window that is a table, with a header row and three columns.
//   swift scripts/icon/make-icon.swift <out.png> [small]      (1024 x 1024)
// "small" is the same window, larger and with wider gaps, for sizes up to 64 pixels.
// scripts/icon/make-icon.sh turns the two pictures into app/Resources/AppIcon.icns.
import AppKit
import SwiftUI

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon.png"
let small = CommandLine.arguments.contains("small")

let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: 1024, pixelsHigh: 1024, bitsPerSample: 8, samplesPerPixel: 4,
    hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
)!
let ctx = NSGraphicsContext(bitmapImageRep: rep)!.cgContext
// y goes down from the top, as in the numbers below.
ctx.translateBy(x: 0, y: 1024)
ctx.scaleBy(x: 1, y: -1)

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

func rounded(_ rect: CGRect, _ radius: CGFloat) -> CGPath {
    RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: rect).cgPath
}

func fill(_ path: CGPath, _ fill: CGColor) {
    ctx.addPath(path)
    ctx.setFillColor(fill)
    ctx.fillPath()
}

func stroke(_ path: CGPath, _ stroke: CGColor, _ width: CGFloat) {
    ctx.addPath(path)
    ctx.setStrokeColor(stroke)
    ctx.setLineWidth(width)
    ctx.strokePath()
}

func fill(_ path: CGPath, from first: CGColor, to last: CGColor, _ start: CGPoint, _ end: CGPoint) {
    let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!, colors: [first, last] as CFArray, locations: [0, 1])!
    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()
    ctx.drawLinearGradient(gradient, start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    ctx.restoreGState()
}

func shadow(down: CGFloat, blur: CGFloat, _ shade: CGColor, _ draw: () -> Void) {
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -down), blur: blur, color: shade)
    draw()
    ctx.restoreGState()
}

// The body: the rounded square macOS icons have, with a soft shadow under it.
let body = rounded(CGRect(x: 100, y: 100, width: 824, height: 824), 186)
shadow(down: 12, blur: 26, color(0, 0.32)) { fill(body, color(0x101117)) }
fill(body, from: color(0x23252E), to: color(0x101117), CGPoint(x: 512, y: 100), CGPoint(x: 512, y: 924))

// The panes: the header row in gold, the others each in a colour of its own.
let panes: [[(UInt32, UInt32)]] = [
    [(0xFFD84D, 0xF7A823), (0xFFD84D, 0xF7A823), (0xFFD84D, 0xF7A823)],
    [(0x4FB4FF, 0x1B6FE0), (0xFF6B5C, 0xDE2F43), (0x5FE0B0, 0x159A78)],
    [(0xB48CFF, 0x6A3FD8), (0x54D6E8, 0x128DB4), (0xFF9D5C, 0xEE5F22)],
]
let widths: [CGFloat] = [0.27, 0.43, 0.30], heights: [CGFloat] = [0.24, 0.38, 0.38]
let gap: CGFloat = small ? 30 : 20
let window = CGRect(x: 512, y: 512, width: 0, height: 0).insetBy(dx: small ? -338 : -298, dy: small ? -338 : -298)
let frame = rounded(window, small ? 84 : 74)

ctx.saveGState()
ctx.addPath(body)
ctx.clip()
// The light that falls through it.
shadow(down: 0, blur: small ? 0 : 70, color(0xFF8A5C, small ? 0 : 0.35)) { fill(frame, color(0x15161C)) }
ctx.addPath(frame)
ctx.clip()
var y = window.minY
for (row, height) in heights.enumerated() {
    let h = (window.height - 2 * gap) * height
    var x = window.minX
    for (column, width) in widths.enumerated() {
        let w = (window.width - 2 * gap) * width
        let (light, deep) = panes[row][column]
        fill(rounded(CGRect(x: x, y: y, width: w, height: h), 16), from: color(light), to: color(deep), CGPoint(x: x, y: y), CGPoint(x: x + w * 0.6, y: y + h))
        x += w + gap
    }
    y += h + gap
}
// A reflection across the glass.
let shine = CGMutablePath()
shine.addLines(between: [CGPoint(x: window.minX, y: window.minY + 286), CGPoint(x: window.minX, y: window.minY), CGPoint(x: window.minX + 426, y: window.minY)])
shine.closeSubpath()
ctx.setBlendMode(.softLight)
fill(shine, color(0xFFFFFF, 0.55))
ctx.restoreGState()

// The light on the body's edge, which also sets the icon off from a dark Dock.
ctx.saveGState()
ctx.addPath(body)
ctx.clip()
stroke(body, color(0xFFFFFF, 0.28), small ? 14 : 5)
ctx.restoreGState()

try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
