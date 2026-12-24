import AppKit

/// The editor with its gutter: line numbers, and a triangle where lines can be folded.
final class EditorContainer: NSView {
    let scroll = NSScrollView()
    let gutter: EditorGutter?

    init(gutter shows: Bool) {
        gutter = shows ? EditorGutter() : nil
        super.init(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        addSubview(scroll)
        if let gutter { addSubview(gutter) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("EditorContainer is created in code") }

    override func layout() {
        super.layout()
        let width = gutter?.wantedWidth ?? 0
        gutter?.frame = NSRect(x: 0, y: 0, width: width, height: bounds.height)
        scroll.frame = NSRect(x: width, y: 0, width: max(0, bounds.width - width), height: bounds.height)
    }
}

final class EditorGutter: NSView {
    weak var view: EditorTextView?
    var numberColor = NSColor.secondaryLabelColor
    var fontSize = 13.0
    /// Where each line of the text starts.
    private(set) var lineStarts = [0]
    private(set) var regions: [EditorFolding.Region] = []

    override var isFlipped: Bool { true }

    static func width(lines: Int, fontSize: Double) -> CGFloat {
        let digit = ("0" as NSString).size(withAttributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: max(9, fontSize - 2), weight: .regular)]).width
        return ceil(CGFloat(max(2, String(lines).count)) * digit) + 24
    }

    var wantedWidth: CGFloat { Self.width(lines: lineStarts.count, fontSize: fontSize) }

    func update(text: NSString, regions: [EditorFolding.Region]) {
        var starts = [0]
        var from = 0
        while from < text.length {
            let found = text.range(of: "\n", options: [], range: NSRange(location: from, length: text.length - from))
            if found.location == NSNotFound { break }
            from = found.location + 1
            starts.append(from)
        }
        let old = wantedWidth
        lineStarts = starts
        self.regions = regions
        if wantedWidth != old { superview?.needsLayout = true }
        needsDisplay = true
    }

    /// The lines on the screen: number, where it starts in the text, and its place in the gutter.
    private func visibleLines() -> [(number: Int, start: Int, rect: NSRect)] {
        guard let view, let layout = view.layoutManager, let container = view.textContainer else { return [] }
        let offset = view.textContainerOrigin.y - (view.enclosingScrollView?.contentView.bounds.minY ?? 0)
        let length = (view.string as NSString).length
        let shown = layout.characterRange(forGlyphRange: layout.glyphRange(forBoundingRect: view.visibleRect, in: container), actualGlyphRange: nil)
        var result: [(Int, Int, NSRect)] = []
        var index = max(0, (lineStarts.firstIndex { $0 > shown.location } ?? lineStarts.count) - 1)
        while index < lineStarts.count, lineStarts[index] <= shown.location + shown.length {
            let start = lineStarts[index]
            let hidden = view.folded.contains { start > $0.location && start <= $0.location + $0.length }
            if !hidden {
                var rect: NSRect
                if start < length {
                    rect = layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: start), effectiveRange: nil)
                } else {
                    // The empty line at the end, or an empty text.
                    rect = layout.extraLineFragmentRect
                    if rect.height == 0 { rect.size.height = layout.defaultLineHeight(for: view.font ?? .monospacedSystemFont(ofSize: fontSize, weight: .regular)) }
                }
                result.append((index + 1, start, NSRect(x: 0, y: rect.minY + offset, width: bounds.width, height: rect.height)))
            }
            index += 1
        }
        return result
    }

    override func draw(_ dirtyRect: NSRect) {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        bounds.clip()
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: max(9, fontSize - 2), weight: .regular), .foregroundColor: numberColor,
        ]
        for line in visibleLines() {
            let text = String(line.number) as NSString
            let size = text.size(withAttributes: attributes)
            text.draw(at: NSPoint(x: bounds.width - 18 - size.width, y: line.rect.minY + (line.rect.height - size.height) / 2), withAttributes: attributes)
            guard let region = regions.first(where: { $0.line == line.start }) else { continue }
            let closed = view?.folded.contains(region.hidden) == true
            let path = NSBezierPath()
            let middle = NSPoint(x: bounds.width - 9, y: line.rect.midY)
            if closed {
                path.move(to: NSPoint(x: middle.x - 2, y: middle.y - 4))
                path.line(to: NSPoint(x: middle.x + 2, y: middle.y))
                path.line(to: NSPoint(x: middle.x - 2, y: middle.y + 4))
            } else {
                path.move(to: NSPoint(x: middle.x - 4, y: middle.y - 2))
                path.line(to: NSPoint(x: middle.x, y: middle.y + 2))
                path.line(to: NSPoint(x: middle.x + 4, y: middle.y - 2))
            }
            path.lineWidth = 1.4
            numberColor.setStroke()
            path.stroke()
        }
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let line = visibleLines().first(where: { $0.rect.minY <= point.y && point.y < $0.rect.maxY }) else { return }
        view?.toggleFold(atLine: line.number)
    }
}
