import AppKit

/// The speech bubble lives in its own transparent panel, attached to the companion window (it moves with her) and
/// placed above her head, or beside her when there isn't room above, so it never covers her.
final class BubbleWindow: NSPanel {
    let bubble = BubbleView(frame: .zero)
    /// Keyboard focus only while the bubble has an input box.
    var allowKey = false
    override var canBecomeKey: Bool { allowKey }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 10, height: 10), styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        ignoresMouseEvents = true
        let content = NSView(frame: .zero)
        content.addSubview(bubble)
        contentView = content
    }

    /// Takes clicks and keys only while the bubble has buttons or an input box.
    func setInteractive(_ on: Bool) {
        ignoresMouseEvents = !on
        allowKey = on
    }
}
