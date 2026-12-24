// Draws the TableGlass icon: a glass table with one lit row on a deep gradient.
//   swift scripts/icon/make-icon.swift <out.png>      (1024 x 1024)
// scripts/icon/make-icon.sh turns the picture into app/Resources/AppIcon.icns.
import AppKit

let size: CGFloat = 1024
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon.png"

let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8, samplesPerPixel: 4,
    hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext
let space = CGColorSpaceCreateDeviceRGB()

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

func gradient(_ stops: [(CGFloat, CGColor)]) -> CGGradient {
    CGGradient(colorsSpace: space, colors: stops.map(\.1) as CFArray, locations: stops.map(\.0))!
}

func rounded(_ rect: CGRect, _ radius: CGFloat) -> CGPath {
    CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

// The body: the rounded square macOS icons have, with a soft shadow under it.
let body = CGRect(x: 100, y: 100, width: 824, height: 824)
let bodyPath = rounded(body, 186)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: color(0x000000, 0.35))
ctx.addPath(bodyPath)
ctx.setFillColor(color(0x101635))
ctx.fillPath()
ctx.restoreGState()

ctx.saveGState()
ctx.addPath(bodyPath)
ctx.clip()
// Deep gradient, top left to bottom right.
ctx.drawLinearGradient(
    gradient([(0, color(0x3B2A8F)), (0.45, color(0x1B2A6B)), (1, color(0x0A7C8C))]),
    start: CGPoint(x: body.minX, y: body.maxY), end: CGPoint(x: body.maxX, y: body.minY), options: []
)
// Two glows behind the glass.
ctx.drawRadialGradient(
    gradient([(0, color(0x8E6BFF, 0.75)), (1, color(0x8E6BFF, 0))]),
    startCenter: CGPoint(x: 330, y: 760), startRadius: 0, endCenter: CGPoint(x: 330, y: 760), endRadius: 420, options: []
)
ctx.drawRadialGradient(
    gradient([(0, color(0x27E0D0, 0.65)), (1, color(0x27E0D0, 0))]),
    startCenter: CGPoint(x: 760, y: 270), startRadius: 0, endCenter: CGPoint(x: 760, y: 270), endRadius: 430, options: []
)

// The glass pane that holds the table.
let pane = CGRect(x: 212, y: 232, width: 600, height: 560)
let panePath = rounded(pane, 76)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -18), blur: 44, color: color(0x050A24, 0.55))
ctx.addPath(panePath)
ctx.setFillColor(color(0xFFFFFF, 0.13))
ctx.fillPath()
ctx.restoreGState()
ctx.saveGState()
ctx.addPath(panePath)
ctx.clip()
ctx.drawLinearGradient(
    gradient([(0, color(0xFFFFFF, 0.30)), (0.5, color(0xFFFFFF, 0.07)), (1, color(0xFFFFFF, 0.14))]),
    start: CGPoint(x: pane.minX, y: pane.maxY), end: CGPoint(x: pane.maxX, y: pane.minY), options: []
)
ctx.restoreGState()

// The table: a header and four rows of three cells. The third row is lit.
let inset: CGFloat = 44, gap: CGFloat = 16
let grid = pane.insetBy(dx: inset, dy: inset)
let rows = 5
let rowHeight = (grid.height - gap * CGFloat(rows - 1)) / CGFloat(rows)
let widths: [CGFloat] = [0.24, 0.44, 0.32]
let lit = 2
for row in 0..<rows {
    let y = grid.maxY - CGFloat(row + 1) * rowHeight - CGFloat(row) * gap
    var x = grid.minX
    let usable = grid.width - gap * CGFloat(widths.count - 1)
    if row == lit {
        // The lit row is one bar of light with a glow.
        let bar = CGRect(x: grid.minX - 10, y: y - 6, width: grid.width + 20, height: rowHeight + 12)
        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: 46, color: color(0x5FF5E6, 0.95))
        ctx.addPath(rounded(bar, 30))
        ctx.setFillColor(color(0xBFFFF6, 0.95))
        ctx.fillPath()
        ctx.restoreGState()
        ctx.saveGState()
        ctx.addPath(rounded(bar, 30))
        ctx.clip()
        ctx.drawLinearGradient(
            gradient([(0, color(0xFFFFFF, 1)), (1, color(0x7DF3E6, 1))]),
            start: CGPoint(x: bar.minX, y: bar.maxY), end: CGPoint(x: bar.maxX, y: bar.minY), options: []
        )
        ctx.restoreGState()
    }
    for (column, part) in widths.enumerated() {
        let width = usable * part
        let cell = CGRect(x: x, y: y, width: width, height: rowHeight)
        x += width + gap
        if row == lit {
            // Marks of the cells on the bar of light.
            let mark = CGRect(x: cell.minX + 18, y: cell.midY - 9, width: cell.width * (column == 1 ? 0.62 : 0.5), height: 18)
            ctx.addPath(rounded(mark, 9))
            ctx.setFillColor(color(0x12407A, 0.55))
            ctx.fillPath()
            continue
        }
        ctx.addPath(rounded(cell, 20))
        ctx.setFillColor(color(0xFFFFFF, row == 0 ? 0.42 : 0.17))
        ctx.fillPath()
        ctx.addPath(rounded(cell.insetBy(dx: 1.5, dy: 1.5), 19))
        ctx.setStrokeColor(color(0xFFFFFF, row == 0 ? 0.55 : 0.22))
        ctx.setLineWidth(3)
        ctx.strokePath()
    }
}

// The pane's edge: bright at the top left, as glass catches light.
ctx.saveGState()
ctx.addPath(rounded(pane.insetBy(dx: 2.5, dy: 2.5), 74))
ctx.setLineWidth(5)
ctx.replacePathWithStrokedPath()
ctx.clip()
ctx.drawLinearGradient(
    gradient([(0, color(0xFFFFFF, 0.95)), (0.5, color(0xFFFFFF, 0.18)), (1, color(0xFFFFFF, 0.5))]),
    start: CGPoint(x: pane.minX, y: pane.maxY), end: CGPoint(x: pane.maxX, y: pane.minY), options: []
)
ctx.restoreGState()

// A sheen over the top of the body.
ctx.drawLinearGradient(
    gradient([(0, color(0xFFFFFF, 0.16)), (1, color(0xFFFFFF, 0))]),
    start: CGPoint(x: 512, y: body.maxY), end: CGPoint(x: 512, y: body.midY + 120), options: []
)
ctx.restoreGState()

// The body's own edge.
ctx.addPath(rounded(body.insetBy(dx: 2, dy: 2), 184))
ctx.setStrokeColor(color(0xFFFFFF, 0.22))
ctx.setLineWidth(4)
ctx.strokePath()

NSGraphicsContext.current = nil
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
