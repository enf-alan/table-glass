import AppKit
import CGSPrivate

extension NSWindow {
    /// Lets the window's own background show through its content and title bar.
    func prepareForGlass() {
        styleMask.insert(.fullSizeContentView)
        titlebarAppearsTransparent = true
        isMovableByWindowBackground = true
    }

    /// Draws the window background in `tint` at the appearance's opacity, with
    /// the appearance's blur behind it.
    func apply(_ appearance: WindowAppearance, tint: NSColor) {
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        let resolved = appearance.resolved(reduceTransparency: reduce)

        isOpaque = resolved.isSolid
        backgroundColor = tint.withAlphaComponent(resolved.opacity)

        // The window number is 0 or less until the window server knows the window.
        if windowNumber > 0 {
            let radius: UInt64 = resolved.isSolid ? 0 : UInt64(resolved.blur.rounded())
            _ = CGSSetWindowBackgroundBlurRadius(CGSMainConnectionID(), UInt32(windowNumber), radius)
        }
        invalidateShadow()
    }
}
