import AppKit
import SwiftUI

/// The borderless window behind the menu bar panel, the link card and the short messages.
/// It never activates the app, so the person keeps typing where they were.
final class FloatPanel: NSPanel {
    var takesKeys = false
    var onEscape: (() -> Void)?
    override var canBecomeKey: Bool { takesKeys }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { onEscape?() }

    /// `height` is the tallest the content may get; the window itself is cut to the content with `fit`.
    init<V: View>(width: CGFloat, height: CGFloat, level: NSWindow.Level, root: V, hover: ((Bool) -> Void)? = nil) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: width, height: 10),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isFloatingPanel = true
        self.level = level
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        hidesOnDeactivate = false
        isMovable = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        let box = FloatBox()
        box.onHover = hover
        let host = FirstClickHost(rootView: AnyView(root.frame(maxHeight: .infinity, alignment: .top)))
        host.sizingOptions = []
        host.frame = NSRect(x: 0, y: 0, width: width, height: height)
        box.addSubview(host)
        contentView = box
    }

    /// Lays the content out once so the first frame on screen already has the right size.
    func layoutNow() { contentView?.subviews.first?.layoutSubtreeIfNeeded() }

    /// Takes the view tree down; nothing is kept while the window is closed.
    func tearDown() {
        orderOut(nil)
        contentView = nil
    }
}

/// Top-left origin, so the content stays put while the window grows downwards.
private final class FloatBox: NSView {
    var onHover: ((Bool) -> Void)?
    override var isFlipped: Bool { true }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        guard onHover != nil else { return }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { onHover?(true) }
    override func mouseExited(with event: NSEvent) { onHover?(false) }
}

/// Buttons work on the first click although the window is not key.
private final class FirstClickHost: NSHostingView<AnyView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

extension View {
    /// Paper with a hairline edge: the surface of every floating window.
    func floatingPaper() -> some View {
        background(Ink.bg)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Ink.line, lineWidth: 1).allowsHitTesting(false))
    }
}

extension NSScreen {
    /// The screen the pointer is on.
    static var underMouse: NSScreen? {
        let p = NSEvent.mouseLocation
        return screens.first { NSMouseInRect(p, $0.frame, false) } ?? main ?? screens.first
    }
}
