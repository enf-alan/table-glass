import SwiftUI

extension View {
    /// Names a control for UI tests (the accessibility identifier) and, in debug
    /// builds, for the debug driver, which needs to know where the control is.
    /// `text` is what the control shows, for the debug driver to read back.
    func uiID(_ id: String, text: String = "") -> some View {
        #if DEBUG
        return accessibilityIdentifier(id).background(UIMarker(id: id, text: text))
        #else
        return accessibilityIdentifier(id)
        #endif
    }
}

#if DEBUG
/// An invisible view behind a control that knows the control's place on screen.
struct UIMarker: NSViewRepresentable {
    let id: String
    var text = ""

    func makeNSView(context: Context) -> MarkerView {
        let view = MarkerView()
        view.markerID = id
        view.markerText = text
        MarkerView.all.add(view)
        return view
    }

    func updateNSView(_ view: MarkerView, context: Context) {
        view.markerID = id
        view.markerText = text
    }

    final class MarkerView: NSView {
        /// Every marker now alive. Weak, so a control that goes away drops out by itself.
        static let all = NSHashTable<MarkerView>.weakObjects()

        var markerID = ""
        var markerText = ""

        // Never takes a click meant for the control in front of it.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        /// The control's frame in screen coordinates; `nil` while it is not on screen:
        /// not in a visible window, or scrolled out of the list it is in.
        var screenFrame: NSRect? {
            guard let window, window.isVisible, bounds.width > 0, bounds.height > 0 else { return nil }
            let frame = convert(bounds, to: nil)
            let centre = NSPoint(x: frame.midX, y: frame.midY)
            var ancestor = superview
            while let view = ancestor {
                if view is NSClipView, !view.convert(view.bounds, to: nil).contains(centre) {
                    return nil
                }
                ancestor = view.superview
            }
            return window.convertToScreen(frame)
        }
    }
}
#endif
