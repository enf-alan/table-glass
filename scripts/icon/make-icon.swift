// Draws the TableGlass icon: a glass table whose top is a data table with one lit cell.
//   swift scripts/icon/make-icon.swift <out.png> [small]      (1024 x 1024)
// "small" is the same table with fewer, stronger parts, for sizes up to 64 pixels.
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
shadow(down: 12, blur: 26, color(0, 0.32)) { fill(body, color(0x0B3B34)) }
fill(body, from: color(0x1E7A60), to: color(0x0B3B34), CGPoint(x: 512, y: 100), CGPoint(x: 512, y: 924))

ctx.saveGState()
ctx.addPath(body)
ctx.clip()
if small {
    ctx.translateBy(x: 512, y: 512)
    ctx.scaleBy(x: 1.13, y: 1.13)
    ctx.translateBy(x: -512, y: -508)
}

/// A place on the table's top, seen from a corner: `u` runs to the right, `v` to the left, both 0...1.
func place(_ u: CGFloat, _ v: CGFloat, down: CGFloat = 0) -> CGPoint {
    CGPoint(x: 512 + (u - v) * 320, y: 236 + (u + v) * 176 + down)
}

func tile(_ u: ClosedRange<CGFloat>, _ v: ClosedRange<CGFloat>, radius: CGFloat, down: CGFloat = 0) -> CGPath {
    let corners = [
        place(u.lowerBound, v.lowerBound, down: down), place(u.upperBound, v.lowerBound, down: down),
        place(u.upperBound, v.upperBound, down: down), place(u.lowerBound, v.upperBound, down: down),
    ]
    let path = CGMutablePath()
    path.move(to: CGPoint(x: (corners[0].x + corners[3].x) / 2, y: (corners[0].y + corners[3].y) / 2))
    for i in 0..<4 { path.addArc(tangent1End: corners[i], tangent2End: corners[(i + 1) % 4], radius: radius) }
    path.closeSubpath()
    return path
}

// The floor's shadow and the legs.
fill(CGPath(ellipseIn: CGRect(x: 212, y: 696, width: 600, height: 148), transform: nil), color(0x04211D, 0.4))
let legWidth: CGFloat = small ? 56 : 34
func leg(_ u: CGFloat, _ v: CGFloat, height: CGFloat, alpha: CGFloat) {
    let top = place(u, v)
    let path = rounded(CGRect(x: top.x - legWidth / 2, y: top.y, width: legWidth, height: height), legWidth * 0.45)
    fill(path, from: color(0xEFFFF8, alpha), to: color(0x9FE3CC, alpha), CGPoint(x: top.x - legWidth / 2, y: 0), CGPoint(x: top.x + legWidth / 2, y: 0))
}
let side: CGFloat = small ? 0.10 : 0.08
if !small { leg(0.09, 0.09, height: 250, alpha: 0.35) }
leg(1 - side, side, height: 236, alpha: 0.95)
leg(side, 1 - side, height: 236, alpha: 0.95)
leg(0.91, 0.91, height: 224, alpha: 1)

// The glass plate: its edge, then its top.
let thickness = small ? 44 : 34
for down in stride(from: thickness, through: 0, by: -1) {
    fill(tile(0...1, 0...1, radius: 26, down: CGFloat(down)), color(down > thickness - 7 ? 0x4DB894 : 0x7FE3C3))
}
let top = tile(0...1, 0...1, radius: 26)
fill(top, color(0x2E9C7D))
fill(top, from: color(0xFFFFFF, 0.85), to: color(0xA8F0D6, small ? 0.8 : 0.55), CGPoint(x: 260, y: 240), CGPoint(x: 760, y: 590))

// The data table on it: a header row, two more rows, and one lit cell.
let lines: [CGFloat] = [0.07, 0.355, 0.645, 0.93]
let gap: CGFloat = small ? 0.026 : 0.018
for u in 0..<3 {
    for v in 0..<3 {
        let cell = tile(lines[u] + gap...lines[u + 1] - gap, lines[v] + gap...lines[v + 1] - gap, radius: 13)
        if u == 1, v == 1 {
            shadow(down: 0, blur: small ? 0 : 40, color(0xFFC542, small ? 0 : 0.9)) { fill(cell, color(small ? 0xFF9F0A : 0xFFB31F)) }
        } else {
            fill(cell, color(0x12604D, v == 0 ? (small ? 0.85 : 0.62) : (small ? 0.5 : 0.26)))
        }
    }
}
stroke(top, color(0xFFFFFF, 0.8), 6)
ctx.restoreGState()

// The light on the body's edge.
ctx.saveGState()
ctx.addPath(body)
ctx.clip()
stroke(body, color(0xFFFFFF, 0.28), 5)
ctx.restoreGState()

try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
