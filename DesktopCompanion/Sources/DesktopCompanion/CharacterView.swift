import AppKit
import MetalKit

/// Transparent Metal view that renders a character (Spine or Live2D) and lets the user drag/poke it.
final class CharacterView: MTKView, MTKViewDelegate, CharacterHost {
    let renderer: CharacterRenderer
    let director: CompanionRig
    var onPoke: (() -> Void)?
    var onDragStart: (() -> Void)?
    private var lastTime = CACurrentMediaTime()
    private var downPoint: NSPoint = .zero
    private var dragOffset: NSPoint = .zero
    private var dragged = false

    init(kit: CharacterKit, size: NSSize) {
        let r = kit.renderer
        renderer = r
        director = kit.rig
        super.init(frame: NSRect(origin: .zero, size: size), device: r.device)
        delegate = self
        colorPixelFormat = .bgra8Unorm
        clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        framebufferOnly = true
        preferredFramesPerSecond = 60
        (layer as? CAMetalLayer)?.isOpaque = false
        r.preloadTextures()
        for _ in 0..<30 { r.update(1.0 / 30) }       // settle physics, then frame the camera on the idle pose
        r.frameCamera(viewSize: size)
        director.attach(renderer: r, host: self)
    }

    required init(coder: NSCoder) { fatalError() }

    override var isOpaque: Bool { false }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        let now = CACurrentMediaTime()
        let dt = Float(min(now - lastTime, 0.1))
        lastTime = now
        renderer.viewSize = bounds.size
        director.tick(dt)
        renderer.update(dt)
        guard let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
              let cb = renderer.queue.makeCommandBuffer() else { return }
        renderer.encode(into: cb, pass: pass, viewSize: bounds.size)
        cb.present(drawable)
        cb.commit()
    }

    func screenPoint(model: CGPoint) -> CGPoint {
        let p = renderer.framing.viewPoint(model: model, viewSize: bounds.size)
        guard let w = window else { return p }
        return w.convertPoint(toScreen: convert(p, to: nil))
    }

    func isOnCharacter(_ viewPoint: NSPoint) -> Bool {
        renderer.hitTest(viewPoint: viewPoint, viewSize: bounds.size)
    }

    // MARK: Drag / poke

    override func mouseDown(with event: NSEvent) {
        downPoint = NSEvent.mouseLocation
        dragOffset = event.locationInWindow
        dragged = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let window else { return }
        let p = NSEvent.mouseLocation
        if !dragged, hypot(p.x - downPoint.x, p.y - downPoint.y) > 4 { dragged = true; onDragStart?() }
        if dragged { window.setFrameOrigin(NSPoint(x: p.x - dragOffset.x, y: p.y - dragOffset.y)) }
    }

    override func mouseUp(with event: NSEvent) {
        if dragged { (window as? CompanionWindow)?.clampToScreen(animated: true) } else { onPoke?() }
    }
}
